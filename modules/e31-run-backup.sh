#!/bin/bash
set -euo pipefail
umask 077

runtime=/run/mautic-backup
gate="$runtime/active"
destination=/var/backups/mautic
app=/var/www/mautic
fpm=php8.5-fpm.service

die() { printf 'Backup failed: %s\n' "$*" >&2; exit 1; }

if [[ "${1:-}" == recover ]]; then
  [[ -f "$gate" ]] || exit 0
  restart_failed=0
  while IFS= read -r worker; do
    [[ "$worker" == mautic-worker@email.service || "$worker" == mautic-worker@hit.service ]] ||
      die 'Invalid worker name in the recovery state.'
    systemctl start "$worker" || restart_failed=1
  done < "$gate"
  systemctl start "$fpm" && systemctl is-active --quiet "$fpm" ||
    die 'PHP-FPM could not be restarted. The HTTP maintenance gate is still active.'
  rm -f -- "$gate"
  (( restart_failed == 0 )) || die 'Web access reopened, but a worker could not restart.'
  printf 'Mautic web access and scheduled jobs reopened.\n'
  exit 0
fi
[[ "${1:-}" == backup ]] || die 'Expected backup or recover.'
systemctl is-active --quiet "$fpm" || die 'PHP-FPM is inactive.'
[[ ! -e "$gate" ]] || die 'A previous maintenance gate is still active.'
read -r version < /etc/mautic-installer/backup-version
[[ "$version" =~ ^7\.[0-9]+\.[0-9]+$ ]] || die 'Invalid installed version.'

cd "$app"
# Only the stock synchronous and managed MariaDB transports can be checked here.
timeout --kill-after=5s 15s runuser -u www-data -- /usr/bin/php8.5 -r '
    require "config/local.php";
    if (!is_array($parameters ?? null)
        || ($parameters["db_name"] ?? null) !== "mautic"
        || !in_array($parameters["db_host"] ?? "localhost", ["localhost", "127.0.0.1"], true)) {
        exit(1);
    }
    foreach (["email", "hit", "failed"] as $type) {
        $dsn = $parameters["messenger_dsn_" . $type] ?? null;
        if (!in_array($dsn, [null, "", "sync://", "doctrine://default?queue_name=" . $type], true)) {
            exit(1);
        }
    }
' || die 'Cannot verify the configured database or Messenger transports.'

install -d -m 0755 "$runtime"
workers=()
for worker in mautic-worker@email.service mautic-worker@hit.service; do
  if systemctl is-active --quiet "$worker" || systemctl is-enabled --quiet "$worker"; then
    workers+=("$worker")
  fi
done
(
  set -o noclobber
  : > "$gate"
)
if (( ${#workers[@]} )); then printf '%s\n' "${workers[@]}" >> "$gate"; fi
systemctl stop "$fpm"
if systemctl is-active --quiet "$fpm"; then die 'PHP-FPM is still active.'; fi

exec 9</var/lib/mautic-locks/jobs.lock
flock --wait 1200 9 || die 'Timed out waiting for the scheduled jobs to finish.'

# Confirm the running application does not register additional receivers.
timeout --kill-after=5s 30s runuser -u www-data -- /usr/bin/php8.5 -d memory_limit=512M \
  bin/console messenger:stats --format=json --env=prod --no-debug --no-interaction |
  /usr/bin/php8.5 -r '
    $stats = json_decode(stream_get_contents(STDIN), true, flags: JSON_THROW_ON_ERROR);
    if (!is_array($stats["transports"] ?? null)) {
        exit(1);
    }
    $known = ["email", "hit", "failed"];
    if (array_diff(array_keys($stats["transports"]), $known)
        || array_diff($stats["uncountable_transports"] ?? [], $known)
        || ($stats["transports"]["failed"]["count"] ?? 0) > 0) {
        exit(1);
    }
  ' || die 'Cannot verify the active Messenger receivers or the failed queue contains messages.'

read_queue_counts() {
  local queue_table
  queue_table=$(timeout --kill-after=5s 15s mariadb --batch --skip-column-names mautic -e \
    "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'messenger_messages'") ||
    return 1
  if [[ "$queue_table" == 0 ]]; then
    printf '0\t0\n'
  else
    timeout --kill-after=5s 15s mariadb --batch --skip-column-names mautic -e \
      "SELECT COUNT(*), COUNT(CASE WHEN queue_name IS NULL OR BINARY queue_name NOT IN ('email','hit') THEN 1 END) FROM messenger_messages"
  fi
}

deadline=$((SECONDS + 300))
while :; do
  counts=$(read_queue_counts) || die 'Could not query the Messenger queues.'
  read -r outstanding blocked <<< "$counts"
  [[ "$outstanding" =~ ^[0-9]+$ && "$blocked" =~ ^[0-9]+$ ]] ||
    die 'Invalid Messenger queue counts.'
  (( blocked == 0 )) || die 'Resolve the failed or unmanaged Messenger messages before backing up.'
  (( outstanding > 0 )) || break
  (( SECONDS < deadline )) || die "$outstanding Messenger messages remain after the drain timeout."
  printf 'Waiting for %s Messenger messages to finish.\n' "$outstanding"
  sleep 5
done
systemctl stop mautic-worker@email.service mautic-worker@hit.service
for worker in mautic-worker@email.service mautic-worker@hit.service; do
  if systemctl is-active --quiet "$worker"; then die "$worker is still active."; fi
done
counts=$(read_queue_counts) || die 'Could not recheck the Messenger queues.'
[[ "$counts" == $'0\t0' ]] || die 'Messenger queues changed while stopping the workers.'

while IFS= read -r -d '' link; do
  target=$(realpath -m -- "$link")
  [[ $(readlink -- "$link") != /* && "$target" == "$app/"* ]] ||
    die 'An application symlink would not be portable to a new server.'
done < <(find "$app" -type l -print0)

stage=$(mktemp -d "$destination/.partial.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
printf 'mautic7-backup-v1\n%s\n' "$version" > "$stage/manifest"
mariadb-dump --single-transaction --quick --skip-lock-tables --no-tablespaces \
  --routines --events mautic > "$stage/database.sql"
[[ -s "$stage/database.sql" ]] || die 'The database dump is empty.'
tar -czf "$stage/backup.tar.gz" --hard-dereference \
  --exclude=mautic/var/cache --exclude=mautic/var/logs \
  -C "$stage" manifest database.sql -C /var/www mautic
tar -tvzf "$stage/backup.tar.gz" --numeric-owner --quoting-style=escape |
  awk 'substr($0,1,1) !~ /^[-dl]$/ { invalid=1 } END { exit invalid }' ||
  die 'The archive could not be verified or contains unsupported file types.'
archive="$destination/mautic-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
ln -- "$stage/backup.tar.gz" "$archive"
printf 'Backup published: %s\n' "$archive"
find "$destination" -maxdepth 1 -type f -name 'mautic-????????T??????Z.tar.gz' -mmin +11520 -delete
