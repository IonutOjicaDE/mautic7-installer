#!/bin/bash
# Restore into a provisioned target. Run interactively as root.
set +x
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/restore-target.sh"
mi_require_root && mi_require_commands python3 mariadb gzip tar flock openssl runuser systemctl curl findmnt mountpoint || exit 1
[[ -t 0 ]] || { echo 'Interactive confirmation required' >&2; exit 2; }
source_id='' target='' backup='' directory=''
while (( $# )); do
    [[ $# -ge 2 ]] || exit 2
    case $1 in
        --instance) [[ -z $source_id ]] || exit 2; source_id=$2;;
        --target) [[ -z $target ]] || exit 2; target=$2;;
        --backup) [[ -z $backup ]] || exit 2; backup=$2;;
        --directory) [[ -z $directory ]] || exit 2; directory=$2;;
        *) exit 2;;
    esac
    shift 2
done
mi_valid_instance "$source_id" && mi_valid_instance "$target" || exit 2
directory=${directory:-/var/backups/mautic/$source_id}
inspect=(python3 -B "$MI_LIB_DIR/restore-inspect.py" --instance "$source_id" --directory "$directory")
[[ -z $backup ]] || inspect+=(--backup "$backup")
backup=$("${inspect[@]}" --select-only)
mi_lock_acquire && mi_restore_target "$target" || { echo 'Target must be a managed, provisioned instance' >&2; exit 1; }
control=$MI_C_CONTROL
signal=$control/restore-in-progress
receipt=$MI_STATE_DIR/restore-result
[[ ! -e $signal && ! -L $signal && ! -e $MI_C_CONTROL/backup-in-progress && ! -L $MI_C_CONTROL/backup-in-progress ]] || exit 1
[[ ! -e $receipt && ! -L $receipt ]] || { echo 'Review previous restore-result before starting another restore' >&2; exit 1; }
echo "Source: $source_id / $backup; target: $target"
echo "Replacement affects $MI_APP_DIR and database $MI_C_DB."
echo 'A safety backup uses the normal backup service and may drain pending messages.'
read -r -p 'Create a safety backup first? [y/N] ' answer
case $answer in
    y|Y) systemctl start "$MI_E_PREFIX-backup.service"; safety=yes;;
    n|N|'') safety=no;;
    *) echo 'Cancelled'; exit 2;;
esac
if [[ $safety == yes ]]; then phrase="REPLACE $target"; else phrase="REPLACE $target WITHOUT BACKUP"; fi
read -r -p "Type '$phrase' to proceed: " answer
[[ $answer == "$phrase" ]] || { echo 'Cancelled'; exit 2; }

# Lock both catalogs against concurrent backup retention and replacement.
exec {target_fd}>>"$MI_BACKUP_DIR/.backup.lock"
flock -n "$target_fd" || { echo 'Target backup is running' >&2; exit 1; }
if [[ $directory != "$MI_BACKUP_DIR" ]]; then
    exec {source_fd}>>"$directory/.backup.lock"
    flock -n "$source_fd" || { echo 'Source backup is running' >&2; exit 1; }
fi
python3 -B "$MI_LIB_DIR/restore-inspect.py" --instance "$source_id" --directory "$directory" --backup "$backup" --select-only >/dev/null
stage=$(mktemp -d -- "/var/www/mautic/.restore-$target.XXXXXXXX")
temp_db='' temp_user='' preserve=0
cleanup() {
    local rc=$? failed=0
    trap - EXIT
    if [[ -n $temp_user ]]; then
        printf "DROP USER '%s'@'localhost';\n" "$temp_user" | mi_c_sql_root >/dev/null || failed=1
    fi
    if [[ -n $temp_db ]]; then
        printf 'DROP DATABASE `%s`;\n' "$temp_db" | mi_c_sql_root >/dev/null || failed=1
    fi
    rm -f -- "$stage/temp.cnf" "$stage/target.cnf" "$stage/rendered.php" || failed=1
    if [[ $preserve == 0 ]]; then
        rm -rf --one-file-system -- "$stage" || failed=1
    else
        echo "Restore staging retained: $stage" >&2
    fi
    (( failed == 0 )) || rc=1
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -m 755 -- "$stage/app"
(umask 022; python3 -B "$MI_LIB_DIR/restore-extract.py" "$directory/$backup/application.tar.gz" "$stage/app")
php_version=$(mi_c_php_actual)
mi_c_archive verify "$stage/app" "$MI_STATE_DIR/c40-manifest.json" "${MI_CONFIG[MAUTIC_VERSION]}" "$php_version" ||
    { echo 'Backup must match the target release and PHP platform' >&2; exit 1; }
while IFS='|' read -r id _repo commit plugin version; do
    mi_d_source_verify "$id" "$commit" "$stage/app/plugins/$plugin" "$version" || exit 1
done < <(mi_d_registry)
mi_d_registry >/dev/null
[[ -f $stage/app/config/local.php && ! -L $stage/app/config/local.php ]] || exit 1

# Test the SQL import in a disposable, separately scoped schema first.
suffix=$(openssl rand -hex 12)
[[ $suffix =~ ^[a-f0-9]{24}$ ]] || exit 1
scratch=m7r$suffix
scratch_pass=$(openssl rand -hex 32)
[[ $scratch_pass =~ ^[a-f0-9]{64}$ ]] || exit 1
printf 'CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\n' "$scratch" | mi_c_sql_root >/dev/null
temp_db=$scratch
printf "CREATE USER '%s'@'localhost' IDENTIFIED BY '%s';\n" "$scratch" "$scratch_pass" | mi_c_sql_root >/dev/null 2>&1 ||
    { echo 'Temporary database account creation failed' >&2; exit 1; }
temp_user=$scratch
printf 'GRANT ALL PRIVILEGES ON `%s`.* TO `%s`@`localhost`;\n' "$scratch" "$scratch" | mi_c_sql_root >/dev/null
printf '[client]\nuser=%s\npassword=%s\nhost=localhost\n' "$scratch" "$scratch_pass" > "$stage/temp.cnf"
unset scratch_pass
import_sql() {
    local config=$1 db=$2
    if [[ -f $directory/$backup/database.sql.gz ]]; then
        gzip -dc -- "$directory/$backup/database.sql.gz"
    else
        cat -- "$directory/$backup/database.sql"
    fi | mariadb --defaults-file="$config" --binary-mode --local-infile=0 "$db" >/dev/null
}
import_sql "$stage/temp.cnf" "$scratch" || { echo 'Trial SQL import failed; target unchanged' >&2; exit 1; }
admin_count=$(printf "SELECT COUNT(*) FROM users u JOIN roles r ON r.id=u.role_id WHERE u.username='%s' AND r.is_admin=1;\n" "${MI_CONFIG[MAUTIC_ADMIN_USERNAME]}" |
    mariadb --defaults-file="$stage/temp.cnf" --batch --skip-column-names "$scratch")
[[ $admin_count == 1 ]] || { echo 'Target admin username must exist in the backup' >&2; exit 1; }
mountpoint -q -- "$MI_APP_DIR" && { echo 'Target is a mount point' >&2; exit 1; }
mounts=$(findmnt -rn -o TARGET) || exit 1
while IFS= read -r mount; do
    [[ $mount != "$MI_APP_DIR/"* ]] || { echo 'Target contains a mount point' >&2; exit 1; }
done <<< "$mounts"

# From this point an interrupted restore must remain closed for manual review.
mi_restore_upgrade_templates || { echo 'Managed configuration upgrade failed' >&2; exit 1; }
mi_restore_target "$target" || exit 1
systemctl daemon-reload
preserve=1
(umask 022; set -C; printf 'schema=1 instance=%s\n' "$target" > "$signal") || exit 1
echo 'Restore gate closed'
gate_status=$(curl --noproxy '*' --silent --show-error --insecure --connect-timeout 5 --max-time 30 \
    --resolve "${MI_CONFIG[DOMAIN]}:$MI_C_PORT:127.0.0.1" --output /dev/null --write-out '%{http_code}' "$MI_C_URL/s/login")
[[ $gate_status == 503 ]] || { echo 'Loaded web configuration does not enforce restore gate' >&2; exit 1; }
exec {request_fd}<"$control/ready"
flock -x -w 120 "$request_fd" || exit 1
mi_e_wait_jobs "$MI_E_PREFIX" "$((SECONDS + 1800))" || exit 1
for worker in hit email; do
    systemctl stop "$MI_E_PREFIX-$worker.service"
    [[ $(systemctl show -p ActiveState --value "$MI_E_PREFIX-$worker.service") == inactive ]] || exit 1
done

db_pass=$(mi_c_db_secret)
printf '[client]\nuser=%s\npassword=%s\nhost=localhost\n' "$MI_C_USER" "$db_pass" > "$stage/target.cnf"
chgrp "$MI_C_GID" -- "$stage"
chmod 710 -- "$stage"
chgrp "$MI_C_GID" "$stage/app/config" "$stage/app/config/local.php"
chmod 750 -- "$stage/app/config"
chmod 640 -- "$stage/app/config/local.php"
printf '{"db":"%s","password":"%s","url":"%s"}\n' "$MI_C_DB" "$db_pass" "$MI_C_URL" |
    mi_c_php "$MI_LIB_DIR/restore-config.php" "$stage/app/config/local.php" > "$stage/rendered.php"
unset db_pass
install -o root -g "$MI_C_GID" -m 640 -- "$stage/rendered.php" "$stage/app/config/local.php"
rm -- "$stage/rendered.php"
mi_c_archive prepare "$stage/app" "$MI_C_UID" "$MI_C_GID"
mi_c_archive seal "$stage/app" "$MI_C_UID" "$MI_C_GID"
mi_c_archive permissions "$stage/app" "$MI_C_UID" "$MI_C_GID" sealed

# No automatic rollback is possible after DROP when the user declined a backup.
printf 'DROP DATABASE `%s`;\nCREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\n' \
    "$MI_C_DB" "$MI_C_DB" | mi_c_sql_root >/dev/null
import_sql "$stage/target.cnf" "$MI_C_DB" || { echo 'Target SQL import failed; restore gate remains closed' >&2; exit 1; }
if [[ -e $MI_APP_DIR ]]; then
    mv -T -- "$MI_APP_DIR" "$stage/previous"
fi
mv -nT -- "$stage/app" "$MI_APP_DIR"
[[ ! -e $stage/app ]] || exit 1
mi_restore_validate || { echo 'Restore validation failed; gate remains closed' >&2; exit 1; }
printf 'schema=1 target=%s source=%s backup=%s status=restored\n' "$target" "$source_id" "$backup" |
    mi_atomic_write "$receipt"
if [[ -d $stage/previous && ! -L $stage/previous ]]; then
    rm -rf --one-file-system -- "$stage/previous"
fi
preserve=0
echo "Restore completed. Instance remains paused. Run: bash restore.sh --activate --target $target"
