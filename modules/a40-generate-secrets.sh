#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-a.sh" || exit 1
check() {
    local rc
    mi_a_preflight && mi_a_config_policy && mi_require_commands openssl || return 1
    mi_a_secrets_status; rc=$?
    case $rc in
        0) return 0;;
        10) mi_a_allow_initial_secret_creation;;
        *) return 1;;
    esac
}
verify() {
    mi_a_preflight && mi_a_config_policy || return 20
    mi_a_secrets_status
}
apply() {
    local name rc
    # Validate all existing secrets before creating any missing one.
    mi_a_secrets_status; rc=$?
    case $rc in
        0) return 0;;
        10) mi_a_allow_initial_secret_creation || return 1;;
        *) return 1;;
    esac
    mi_ensure_private_dir "$MI_INSTANCE_DIR" && mi_ensure_private_dir "$MI_SECRETS_DIR" || return 1
    for name in DB_PASSWORD MAUTIC_ADMIN_PASSWORD; do
        mi_secret_generate "$MI_SECRETS_DIR" "$name" 32 || return 1
    done
}
mi_module_main a40 "$@"
