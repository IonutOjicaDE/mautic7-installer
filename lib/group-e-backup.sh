#!/bin/bash
# Scheduled by a root-only systemd service. Never puts DB credentials on argv.
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/group-e-quiesce.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/group-e-archive.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/config.sh"
[[ $EUID == 0 ]] || exit 2
mode=backup
if [[ $# == 2 ]]; then
    case $1 in
        recover|under-host-lock) mode=$1; shift;;
    esac
fi
[[ $# == 1 && $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]] || exit 2
instance=$1
app=/var/www/mautic/$instance
out=$MI_BACKUP_HOST_PATH/$instance
secret=/etc/mautic-installer/instances/$instance/secrets/DB_PASSWORD
control=/var/www/mautic-control/$instance
signal=$control/backup-in-progress
if [[ $mode == recover && ! -e $signal && ! -L $signal ]]; then exit 0; fi
if [[ $mode == under-host-lock ]]; then
    [[ -n ${MI_LOCK_FD:-} && -n ${MI_BACKUP_HOST_FD:-} ]] && mi_lock_acquire ||
        { echo 'Inherited exclusive host locks required' >&2; exit 1; }
else
    mi_backup_host_lock_acquire -s || exit 1
fi
[[ ! -e $control/restore-in-progress && ! -L $control/restore-in-progress ]] || {
    [[ $mode == recover ]] || { echo 'Restore in progress; backup blocked' >&2; exit 1; }
}
prefix=mautic7-$instance

valid_signal() {
    [[ -f $signal && ! -L $signal && $(stat -c '%u:%a:%h' "$signal") == 0:644:1 ]] &&
        [[ $(cat "$signal") == "schema=1 instance=$instance" ]]
}

recover_backup() {
    [[ -e $signal || -L $signal ]] || return 0
    valid_signal || { echo 'Unsafe backup signal; manual recovery required' >&2; return 1; }
    local failed=0 worker
    for worker in hit email; do
        systemctl start "$prefix-$worker.service" &&
            systemctl is-active --quiet "$prefix-$worker.service" || failed=1
    done
    # Reopen the web gate and scheduling even if a worker failed to restart.
    rm -- "$signal" || return 1
    (( failed == 0 )) || { echo 'Worker restart failed; inspect systemd' >&2; return 1; }
}

if [[ $mode == recover ]]; then
    [[ -e $signal || -L $signal ]] || exit 0
    [[ -d $out && ! -L $out && $(stat -c '%u:%a' "$out") == 0:700 ]] || exit 1
    exec {backup_fd}>>"$out/.backup.lock"
    flock -n "$backup_fd" || { echo 'Backup still running; recovery deferred' >&2; exit 1; }
    recover_backup
    exit $?
fi
instance_dir=/etc/mautic-installer/instances/$instance
state=/var/lib/mautic-installer/$instance
snapshot=$instance_dir/backup-install.conf
policy=$instance_dir/backup-retention.conf
catalog=$MI_LIB_DIR/backup-catalog.py
mi_private_dir "$instance_dir" && mi_private_dir "$state" &&
    mi_private_file "$snapshot" && mi_private_file "$policy" &&
    mi_config_load "$snapshot" && mi_config_validate "$instance" &&
    python3 "$catalog" policy "$policy" || exit 1
[[ -d $app && -f $app/config/local.php && -d $out && ! -L $out ]] || exit 1
[[ $(stat -c '%u:%a' "$out") == 0:700 && $(stat -c '%u:%a' "$secret") == 0:600 ]] || exit 1
[[ -d $control && ! -L $control && $(stat -c '%u:%a' "$control") == 0:755 &&
   -f $control/ready && ! -L $control/ready && $(stat -c '%u:%a:%h' "$control/ready") == 0:644:1 ]] || exit 1
hash=$(printf '%s' "$instance" | sha256sum); db=m7${hash:0:24}
gid=$(id -g "$db") || exit 1
mi_request_lock_status "$control/request.lock" "$gid" || exit 1
[[ ! -e $signal && ! -L $signal ]] || { echo 'Backup signal already present; run recovery' >&2; exit 1; }
exec {backup_fd}>>"$out/.backup.lock"
flock -n "$backup_fd" || { echo 'Backup already running' >&2; exit 1; }
for worker in hit email; do
    systemctl is-active --quiet "$prefix-$worker.service" || { echo "Worker inactive: $worker" >&2; exit 1; }
done
tmp=
owned=0
cleanup() {
    local rc=$?
    trap - EXIT
    if [[ -n $tmp ]]; then rm -rf -- "$tmp" || rc=1; fi
    if [[ $owned == 1 ]]; then
        if [[ -n ${request_fd:-} ]]; then exec {request_fd}<&-; fi
        recover_backup || rc=1
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
(umask 022; set -C; printf 'schema=1 instance=%s\n' "$instance" > "$signal") || exit 1
owned=1
echo 'Backup: blocking web and scheduled jobs'
# Wait for requests that started before the signal. New requests check the signal
# after acquiring their shared lock and cannot enter the application.
exec {request_fd}<"$control/request.lock"
flock -x -w 120 "$request_fd" || { echo 'Web requests did not finish' >&2; exit 1; }
deadline=$((SECONDS + 1800))
mi_e_wait_jobs "$prefix" "$deadline" || exit 1
queue=$app/var/queue
[[ ! -L $app/var && ! -L $queue ]] || exit 1
mi_e_drain_queues "$prefix" "$queue" "$deadline" || exit 1
echo 'Backup: application quiesced'
pass=$(cat "$secret")
[[ $pass =~ ^[a-f0-9]{64}$ ]] || exit 1
tmp=$(mktemp -d -- "$out/.backup.XXXXXXXX")
# Hexadecimal generated passwords need no escaping in the MySQL option file.
printf '[client]\nuser=%s\npassword=%s\nhost=localhost\n' "$db" "$pass" > "$tmp/client.cnf"
unset pass
chmod 600 "$tmp/client.cnf"
mi_e_dump_database "$tmp/client.cnf" "$db" "$tmp/database.sql.gz"
rm -- "$tmp/client.cnf"
[[ -s $tmp/database.sql.gz ]] || exit 1
# Include app configuration, runtime media and installed plugin files.
mi_e_archive_application "$app" "$tmp/application.tar.gz"
tar --list --gzip --file="$tmp/application.tar.gz" >/dev/null
[[ -s $tmp/application.tar.gz ]] || exit 1
# Capture only instance-managed configuration and private installer data.
paths=("$instance_dir" "$state"
    "/etc/nginx/mautic-installer/$instance-routes.conf"
    "/etc/nginx/conf.d/mautic-installer-$instance.conf"
    "/etc/php/${MI_CONFIG[PHP_VERSION]}/fpm/pool.d/mautic-installer-$instance.conf"
    "/etc/logrotate.d/mautic7-$instance"
    "/etc/systemd/system/$prefix-backup-recovery.service")
for job in email hit segments campaigns-update campaigns-trigger backup health; do
    paths+=("/etc/systemd/system/$prefix-$job.service")
    if [[ $job != email && $job != hit ]]; then paths+=("/etc/systemd/system/$prefix-$job.timer"); fi
done
if [[ ${MI_CONFIG[TLS_MODE]} != disabled ]]; then
    paths+=("/etc/nginx/conf.d/mautic-installer-$instance-tls.conf"
        "/etc/letsencrypt/live/mautic-$instance"
        "/etc/letsencrypt/archive/mautic-$instance"
        "/etc/letsencrypt/renewal/mautic-$instance.conf"
        "/etc/letsencrypt/renewal-hooks/deploy/mautic-installer-nginx-reload")
fi
: > "$tmp/paths"
for path in "${paths[@]}"; do
    mi_safe_path "$path" && [[ -e $path ]] || { echo "Missing or unsafe managed path: $path" >&2; exit 1; }
    printf '%s\0' "${path#/}" >> "$tmp/paths"
done
tar --create --gzip --file="$tmp/installer.tar.gz" --exclude="${state#/}/backup-alerts" \
    -C / --null --files-from="$tmp/paths"
tar --list --gzip --file="$tmp/installer.tar.gz" >/dev/null
# All source data is captured. Resume service before checksum and retention I/O.
exec {request_fd}<&-
unset request_fd
recover_backup || exit 1
owned=0
sql_bytes=$(gzip -dc -- "$tmp/database.sql.gz" | wc -c) || exit 1
(( sql_bytes > 0 )) || exit 1
mkdir -m 700 "$tmp/backup"
name=$(date -u +%Y%m%dT%H%M%SZ)-$$
mv "$tmp/database.sql.gz" "$tmp/application.tar.gz" "$tmp/installer.tar.gz" "$tmp/backup/"
python3 "$catalog" seal "$tmp/backup" "$instance" "$name"
python3 "$catalog" verify "$tmp/backup" "$instance" "$name"
[[ ! -e $out/$name ]] || exit 1
mv -T "$tmp/backup" "$out/$name"
printf 'Backup completed: %s\n' "$name"
python3 "$catalog" prune "$out" "$instance" "$policy"
