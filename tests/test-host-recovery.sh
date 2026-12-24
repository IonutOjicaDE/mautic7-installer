#!/bin/bash
# Run as root on Linux. Only disposable paths and simulated installation modules are used.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
T=$(mktemp -d /root/mautic-host-recovery.XXXXXXXX)
cleanup() {
    local rc=$?
    if (( rc != 0 )) && [[ -f $T/output ]]; then cat "$T/output" >&2; fi
    rm -rf -- "$T"
}
trap cleanup EXIT
export T
umask 077
mkdir -p "$T/project/modules" "$T/inbox"
cp -r "$BASE/lib" "$BASE/config" "$BASE/install.sh" "$T/project/"
sed -i "s|/var/lib/mautic-installer|$T/state|g; s|/etc/mautic-installer/instances|$T/etc|g" \
    "$T/project/install.sh" "$T/project/lib/module.sh"
sed -i "s|/var/log/mautic-installer|$T/log|g" "$T/project/install.sh" "$T/project/lib/module.sh"
sed -i "s|/var/www/mautic-control|$T/control|g; s|/var/www/mautic|$T/app|g; s|/var/www|$T/www|g; s|/opt/mautic|$T/opt|g" \
    "$T/project/lib/state.sh"
sed -i "s|/run/mautic-installer/install.lock|$T/lock/install.lock|g; s|/var/backups/mautic|$T/backups|g" \
    "$T/project/lib/common.sh"
sed -i "s|/root/mautic-restore|$T/inbox|g" "$T/project/lib/recover-host.sh"
cat >> "$T/project/lib/recover-host.sh" <<'STUB'
mi_recovery_restore() {
    printf 'import\n' >> "$T/events"
    [[ ! -e $T/fail-import ]] || return 1
    printf 'restored\n' >> "$T/events"
}
STUB
cat > "$T/project/modules/manifest.conf" <<'MANIFEST'
a10|a10-check.sh|always|-
c70|c70-initialize.sh|always|a10
c80|c80-permissions.sh|always|c70
e10|e10-workers.sh|always|c80
f40|f40-public.sh|always|e10
MANIFEST
for part in a10-check c70-initialize c80-permissions e10-workers f40-public; do
    cat > "$T/project/modules/$part.sh" <<'MODULE'
#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
id=${0##*/}; id=${id%%-*}
check() { return 0; }
apply() { printf '%s\n' "$id" >> "$T/events" && touch "$T/$id"; }
verify() { [[ -e $T/$id ]] || return 10; }
mi_module_main "$id" "$@"
MODULE
done

backup=20261220T021500Z-1234
set_dir=$T/inbox/$backup
tree=$T/tree
archives=$tree/etc/mautic-installer/instances/demo
markers=$tree/var/lib/mautic-installer/demo
mkdir -p "$set_dir" "$archives/secrets" "$markers"
cat > "$archives/backup-install.conf" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=$(printf '%064d' 1)
TLS_MODE=production
MAUTIC_ADMIN_EMAIL=admin@example.com
CONF
printf 'DAILY=3\nWEEKLY=2\nMONTHLY=2\nHALF_YEARLY=1\n' > "$archives/backup-retention.conf"
printf '%064d\n' 1 > "$archives/secrets/DB_PASSWORD"
printf '%064d\n' 2 > "$archives/secrets/MAUTIC_ADMIN_PASSWORD"
printf 'custom archived topic\n' > "$archives/secrets/SNS_TOPIC_ARN"
cp "$archives/backup-install.conf" "$T/original-config"
digest=$(python3 -B "$BASE/lib/group-d-plugin.py" registry "$BASE/config/plugins.json" --mautic-version=7.2.4-security.1 | sha256sum)
printf 'schema=1 registry=%s\n' "${digest%% *}" > "$markers/d20-plugins-ready"
tar -czf "$set_dir/installer.tar.gz" -C "$tree" etc var
printf 'SELECT 1;\n' | gzip > "$set_dir/database.sql.gz"
cp "$set_dir/database.sql.gz" "$T/original-sql"
mkdir -p "$T/saved-app"/{config,bin,vendor,media/files}
touch "$T/saved-app/config/local.php" "$T/saved-app/bin/console" "$T/saved-app/vendor/autoload.php"
printf 'saved media\n' > "$T/saved-app/media/files/example.txt"
tar -czf "$set_dir/application.tar.gz" -C "$T/saved-app" .
catalog() { python3 -B "$BASE/lib/backup-catalog.py" seal "$set_dir" demo "$backup"; }
catalog

mkdir "$T/bin"
cat > "$T/bin/mariadb" <<'STUB'
#!/bin/bash
query=$(cat)
if [[ -f $T/existing-db ]]; then
    [[ $query == *"'$(cat "$T/existing-db")'"* ]] || exit 1
    cat "$T/existing-db"
fi
STUB
chmod +x "$T/bin/mariadb"
export PATH="$T/bin:$PATH"

run() { bash "$T/project/install.sh" "$@" > "$T/output" 2>&1; }
expect_stop() {
    local rc=0
    run "$@" || rc=$?
    if [[ $rc != 20 ]]; then cat "$T/output"; return 1; fi
}

mkdir -p "$T/app/demo"
expect_stop <<< 1
grep -Fq "Existing Mautic path: $T/app/demo" "$T/output"
db_digest=$(printf demo | sha256sum)
printf 'm7%s\n' "${db_digest:0:24}" > "$T/existing-db"
expect_stop <<< 1
grep -Fq "Existing Mautic path: $T/app/demo" "$T/output"
grep -Fq "Existing Mautic database: $(cat "$T/existing-db")" "$T/output"
rmdir "$T/app/demo"
expect_stop <<< 1
grep -Fq "Existing Mautic database: $(cat "$T/existing-db")" "$T/output"
rm "$T/existing-db"
expect_stop <<< 1
grep -Fq "Type 'RESTORE demo $backup'" "$T/output"
[[ ! -e $T/lock && ! -e $T/state && ! -e $T/etc ]]
printf 'broken' >> "$set_dir/database.sql.gz"
expect_stop <<< 1
grep -Fq 'No valid backups found' "$T/output"
cp "$T/original-sql" "$set_dir/database.sql.gz"
touch "$T/fail-import"
expect_stop <<< $'1\n'"RESTORE demo $backup"
grep -Fq 'phase=import' "$T/state/_host/recovery-session"
[[ $(cat "$T/events") == $'a10\nimport' && ! -e $T/e10 ]]
expect_stop <<< ''
grep -Fq 'Available backups' "$T/output"
grep -Fq "Recovery session: demo from $backup (phase: import)." "$T/output"
grep -Fq 'Restart the import from the same backup' "$T/output"
grep -Fq 'Stop (default)' "$T/output"
[[ $(cat "$T/events") == $'a10\nimport' ]]
expect_stop --instance demo --module e10
printf 'SELECT 2;\n' | gzip > "$set_dir/database.sql.gz"
catalog
expect_stop --resume
grep -Fq 'changed since confirmation' "$T/output"
cp "$T/original-sql" "$set_dir/database.sql.gz"
catalog
rm "$T/fail-import"
run <<< $'1\n' || { cat "$T/output"; exit 1; }
grep -Fq 'Activation deferred' "$T/output"
[[ $(cat "$T/events") == $'a10\nimport\nimport\nrestored\nc70\nc80' && ! -e $T/e10 && ! -e $T/f40 ]]
cmp -s "$archives/secrets/DB_PASSWORD" "$T/etc/demo/secrets/DB_PASSWORD"
cmp -s "$archives/secrets/SNS_TOPIC_ARN" "$T/etc/demo/secrets/SNS_TOPIC_ARN"
[[ ! -e $T/etc/demo/secrets/SES_ACCESS_KEY_ID ]]
run <<< $'1\nACTIVATE demo' || { cat "$T/output"; exit 1; }
grep -Fq "Recovery session: demo from $backup (phase: ready)." "$T/output"
grep -Fq 'Review activation of the restored instance' "$T/output"
[[ $(cat "$T/events") == $'a10\nimport\nimport\nrestored\nc70\nc80\ne10\nf40' ]]
expect_stop <<< 1
grep -Fq 'Installation session: demo (complete).' "$T/output"
expect_stop --resume

# Exercise the real staging and recovery-gate transaction with fake host services.
mkdir -p "$T/transaction/app/demo" "$T/transaction/control" "$T/transaction/lib"
touch "$T/transaction/control/request.lock" "$T/transaction/app/demo/bootstrap"
sed "s|/var/www/mautic/|$T/transaction/app/|g" "$BASE/lib/recover-host.sh" > "$T/transaction/recover-host.sh"
cp "$BASE/lib/restore-extract.py" "$T/transaction/lib/"
cat > "$T/transaction/lib/restore-target.sh" <<'STUB'
mi_require_commands() { return 0; }
mi_private_dir() { [[ -d $1 && ! -L $1 ]]; }
mi_safe_path() { [[ ! -L $1 ]]; }
mi_e_paths() {
    MI_C_CONTROL=$T/transaction/control MI_C_GID=1000 MI_C_UID=1000
    MI_C_DB=demo MI_C_USER=demo MI_C_DB_TEXT=fixture MI_C_FPM_SERVICE=test.service
}
mi_c_identity_status() { return 0; }
# A helper can reconcile a missing record by inspecting its return status.
mi_c_web_files() { local result; false; result=$?; [[ $result == 1 ]]; }
mi_request_lock_status() { [[ -f $1 ]]; }
mi_c_record_status() { return 0; }
mi_c_record() { return 0; }
mi_c_install_bridge() { [[ $1 == verify ]]; }
mi_c_db_inventory() { MI_C_DB_USER_EXISTS=1; }
mi_c_db_auth() { return 0; }
mi_c_db_grants() { return 0; }
mi_c_php_actual() { printf '8.5.0\n'; }
mi_c_archive() { [[ -d $2 ]]; }
mi_d_source_verify() { return 0; }
mi_c_db_secret() { printf '%064d\n' 1; }
mi_b_write_managed() {
    local result
    test -e "$1"; result=$?
    if [[ $result == 1 ]]; then printf '%s\n' "$2" > "$1"; else grep -Fxq "$2" "$1"; fi
}
mi_b_managed_status() { grep -Fxq "$2" "$1"; }
mi_c_sql_root() { [[ -f $MI_C_CONTROL/restore-in-progress ]] && cat > "$T/transaction/sql"; }
mi_restore_import_sql() { [[ -f $MI_C_CONTROL/restore-in-progress && ! -e $T/transaction/fail ]]; }
mi_restore_validate() { [[ -f $MI_APP_DIR/media/files/example.txt && -f $MI_C_CONTROL/restore-in-progress ]]; }
mi_c_login_probe() { [[ -f $MI_APP_DIR/media/files/example.txt && ! -e $MI_C_CONTROL/restore-in-progress ]]; }
mi_error() { printf '%s\n' "$*" >&2; return 1; }
mountpoint() { return 1; }
findmnt() { printf '/\n'; }
flock() { return 0; }
curl() { [[ -f $MI_C_CONTROL/restore-in-progress ]] && printf 503; }
systemctl() { [[ $1 == reload && -f $MI_C_CONTROL/restore-in-progress ]]; }
STUB
cat > "$T/run-transaction.sh" <<'RUN'
#!/bin/bash
set -uo pipefail
source "$T/transaction/recover-host.sh"
MI_LIB_DIR=$T/transaction/lib
MI_RECOVERY_INBOX=$T/inbox
MI_BACKUP_HOST_PATH=$T/backups
declare -A MI_CONFIG=([DOMAIN]=m.example.com [MAUTIC_VERSION]=7.2.4-security.1)
instance=demo state=$T/state/demo config=$T/etc/demo/recovery-install.conf
recovery_phase=import recovery_name=$1 recovery_digest=fixture recovery_pins='fixture|repo|commit|plugin|1'
mi_recovery_restore
RUN
touch "$T/transaction/fail"
if bash "$T/run-transaction.sh" "$backup" > "$T/output" 2>&1; then exit 1; fi
grep -Fq 'SQL import failed' "$T/output"
[[ -f $T/transaction/app/demo/bootstrap && -f $T/transaction/control/restore-in-progress ]]
rm "$T/transaction/fail"
bash "$T/run-transaction.sh" "$backup" > "$T/output" 2>&1
[[ ! -e $T/transaction/app/demo/bootstrap && ! -e $T/transaction/control/restore-in-progress ]]
cmp -s "$T/saved-app/media/files/example.txt" "$T/transaction/app/demo/media/files/example.txt"
printf 'Host recovery scenarios passed\n'
