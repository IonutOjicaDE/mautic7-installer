#!/bin/bash
[[ ${MI_MODULE_LOADED:-} == 1 ]] && return 0
MI_MODULE_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
source "$MI_LIB_DIR/logging.sh" || return 1
source "$MI_LIB_DIR/config.sh" || return 1
source "$MI_LIB_DIR/state.sh" || return 1
source "$MI_LIB_DIR/secrets.sh" || return 1
# Modules define check, apply, verify and call mi_module_main ID "$@".
# Explicitly propagate every mandatory command failure: hooks are called in
# conditionals, so Bash errexit cannot be relied upon.
mi_module_main() (
    set +x
    set +e
    set -u -o pipefail
    local id=$1 action config= instance= rc
    shift
    action=${1:-}; [[ $# -gt 0 ]] && shift
    mi_valid_module "$id" && [[ $action =~ ^(check|apply|verify)$ ]] || { mi_error 'Usage: module {check|apply|verify} --config FILE --instance ID'; return 2; }
    while (( $# )); do
        case $1 in
            --config) [[ $# -ge 2 && -z $config ]] || return 2; config=$2; shift 2;;
            --instance) [[ $# -ge 2 && -z $instance ]] || return 2; instance=$2; shift 2;;
            *) return 2;;
        esac
    done
    [[ -n $config && -n $instance ]] || return 2
    mi_require_root && mi_valid_instance "$instance" || return 2
    declare -F check apply verify >/dev/null || return 2
    # Read-only actions do not create persistent files or take a creating lock.
    # The orchestrator holds the host lock across its full mutating run.
    MI_INSTANCE=$instance
    MI_CONFIG_FILE=$config
    MI_INSTANCE_DIR=/etc/mautic-installer/instances/$instance
    MI_SECRETS_DIR=$MI_INSTANCE_DIR/secrets
    MI_STATE_DIR=/var/lib/mautic-installer/$instance
    MI_LOG_DIR=/var/log/mautic-installer/$instance
    MI_APP_DIR=/var/www/mautic/$instance
    MI_BACKUP_DIR=/var/backups/mautic/$instance
    mi_config_load "$config" && mi_config_validate "$instance" || return 2
    if [[ $action == apply ]]; then
        local recovery_record=${MI_STATE_DIR%/*}/_host/recovery-session inherited_lock=${MI_LOCK_FD:-}
        mi_lock_acquire || return 20
        if [[ -e $recovery_record || -L $recovery_record ]]; then
            [[ ${MI_INSTALL_RECOVERY_RUN:-} == "$instance" && -n $inherited_lock ]] ||
                { mi_error 'Host recovery in progress; use the installer to resume'; return 20; }
        fi
        # Re-read after locking in case a cooperating writer changed the config.
        mi_config_load "$config" && mi_config_validate "$instance" || return 2
        mi_install_session_status "${MI_STATE_DIR%/*}/_host" "$instance" "$config" && \
            ! mi_install_live_exists "$instance" || { mi_error 'No running installation for this instance'; return 20; }
    fi
    case $action in
        check) check; return $?;;
        verify) if verify; then return 0; else rc=$?; [[ $rc == 10 ]] && return 10; return 20; fi;;
    esac
    if ! check; then mi_log ERROR "$id: prerequisite check failed"; return 20; fi
    mi_state_init "$MI_STATE_DIR" && mi_log_init "$MI_LOG_DIR/install.log" || return 20
    if verify; then
        mi_state_mark_verified "$MI_STATE_DIR" "$id" || return 20
        mi_log INFO "$id: already satisfied" || return 20
        return 0
    else
        rc=$?
        if [[ $rc != 10 ]]; then mi_log ERROR "$id: verification error"; return 20; fi
    fi
    mi_state_invalidate "$MI_STATE_DIR" "$id" || return 20
    mi_log INFO "$id: applying" || return 20
    if ! apply; then mi_log ERROR "$id: apply failed"; return 20; fi
    # f40 verifies preparation in apply and publishes only after this marker.
    if [[ $id == f40 ]] && declare -F publish >/dev/null; then
        mi_state_mark_verified "$MI_STATE_DIR" "$id" || return 20
        mi_log INFO "$id: activation checks verified" || return 20
        publish || return 20
        mi_install_session_write "${MI_STATE_DIR%/*}/_host" "$instance" complete || return 20
        return 0
    fi
    if ! verify; then mi_log ERROR "$id: postcondition failed"; return 20; fi
    mi_state_mark_verified "$MI_STATE_DIR" "$id" || return 20
    mi_log INFO "$id: verified"
)
