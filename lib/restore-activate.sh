#!/bin/bash
# Reopen a successfully restored instance after explicit approval.
set +x
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/restore-target.sh"
mi_require_root && mi_require_commands systemctl flock curl || exit 1
[[ $# == 2 && $1 == --target ]] && mi_valid_instance "$2" || exit 2
[[ -t 0 ]] || { echo 'Interactive confirmation required' >&2; exit 2; }
target=$2
mi_lock_acquire && mi_restore_target "$target" || exit 1
(( ${#MI_RESTORE_PATHS[@]} == 0 )) || { echo 'Restore gate configuration is incomplete' >&2; exit 1; }
signal=$MI_C_CONTROL/restore-in-progress
receipt=$MI_STATE_DIR/restore-result
mi_safe_path "$signal" && [[ -f $signal && ! -L $signal && $(stat -c '%u:%a:%h' "$signal") == 0:644:1 ]] &&
    cmp -s -- "$signal" <(printf 'schema=1 instance=%s\n' "$target") &&
    mi_private_file "$receipt" || { echo 'No valid completed restore to activate' >&2; exit 1; }
read -r schema target_field source_field backup_field status extra < "$receipt"
[[ $schema == schema=1 && $target_field == "target=$target" && $source_field == source=* &&
   $backup_field == backup=* && $status == status=restored && -z $extra ]] &&
    mi_valid_instance "${source_field#source=}" &&
    [[ ${backup_field#backup=} =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]+$ ]] &&
    cmp -s -- "$receipt" <(printf '%s %s %s %s %s\n' "$schema" "$target_field" "$source_field" "$backup_field" "$status") || exit 1
exec {backup_fd}>>"$MI_BACKUP_DIR/.backup.lock"
flock -n "$backup_fd" || { echo 'Backup is running' >&2; exit 1; }
mi_restore_validate || { echo 'Restore validation failed; gate remains closed' >&2; exit 1; }
echo 'Activation allows web access according to the existing gate and starts outbound workers.'
read -r -p "Type 'ACTIVATE $target' to proceed: " answer
[[ $answer == "ACTIVATE $target" ]] || { echo 'Cancelled'; exit 2; }
reclose() {
    local rc=$?
    trap - EXIT
    if (( rc != 0 )); then
        (umask 022; printf 'schema=1 instance=%s\n' "$target" > "$signal") ||
            echo 'CRITICAL: could not close restore gate' >&2
        systemctl stop "$MI_E_PREFIX-hit.service" "$MI_E_PREFIX-email.service" || :
    fi
    exit "$rc"
}
trap reclose EXIT
trap 'exit 1' HUP INT TERM
rm -- "$signal"
mi_c_login_probe || { echo 'Login probe failed' >&2; exit 1; }
systemctl start "$MI_E_PREFIX-hit.service" "$MI_E_PREFIX-email.service"
systemctl is-active --quiet "$MI_E_PREFIX-hit.service" &&
    systemctl is-active --quiet "$MI_E_PREFIX-email.service" || exit 1
printf 'schema=1 target=%s %s %s status=activated\n' "$target" "$source_field" "$backup_field" |
    mi_atomic_write "$MI_STATE_DIR/restore-last-result"
rm -- "$receipt"
echo 'Restored instance activated'
