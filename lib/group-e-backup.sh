#!/bin/bash
# Scheduled by a root-only systemd service. Never puts DB credentials on argv.
set -euo pipefail
umask 077
[[ $# == 1 && $EUID == 0 && $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]] || exit 2
instance=$1
app=/var/www/mautic/$instance
out=/var/backups/mautic/$instance
secret=/etc/mautic-installer/instances/$instance/secrets/DB_PASSWORD
[[ -d $app && -f $app/config/local.php && -d $out && ! -L $out ]] || exit 1
[[ $(stat -c '%u:%a' "$out") == 0:700 && $(stat -c '%u:%a' "$secret") == 0:600 ]] || exit 1
hash=$(printf '%s' "$instance" | sha256sum); db=m7${hash:0:24}
pass=$(cat "$secret")
[[ $pass =~ ^[a-f0-9]{64}$ ]] || exit 1
tmp=$(mktemp -d -- "$out/.backup.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
# Hexadecimal generated passwords need no escaping in the MySQL option file.
printf '[client]\nuser=%s\npassword=%s\nhost=localhost\n' "$db" "$pass" > "$tmp/client.cnf"
unset pass
chmod 600 "$tmp/client.cnf"
mariadb-dump --defaults-extra-file="$tmp/client.cnf" --single-transaction --quick --routines --triggers "$db" > "$tmp/database.sql"
[[ -s $tmp/database.sql ]] || exit 1
# Include app configuration, runtime media and installed plugin files.
tar --create --gzip --file="$tmp/application.tar.gz" -C "$app" .
tar --list --gzip --file="$tmp/application.tar.gz" >/dev/null
[[ -s $tmp/application.tar.gz ]] || exit 1
sha256sum "$tmp/database.sql" "$tmp/application.tar.gz" | sed "s|$tmp/||g" > "$tmp/SHA256SUMS"
mkdir -m 700 "$tmp/backup"
mv "$tmp/database.sql" "$tmp/application.tar.gz" "$tmp/SHA256SUMS" "$tmp/backup/"
( cd "$tmp/backup" && sha256sum --check SHA256SUMS >/dev/null )
name=$(date -u +%Y%m%dT%H%M%SZ)-$$
[[ ! -e $out/$name ]] || exit 1
mv -T "$tmp/backup" "$out/$name"
printf 'Backup completed: %s\n' "$name"
