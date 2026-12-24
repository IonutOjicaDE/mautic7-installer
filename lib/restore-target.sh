#!/bin/bash
# Load an already provisioned target without executing its application as root.
source "$(dirname -- "${BASH_SOURCE[0]}")/module.sh" || return 1
source "$MI_LIB_DIR/group-e.sh" || return 1
source "$MI_LIB_DIR/group-e-quiesce.sh" || return 1

mi_restore_import_sql() (
    set -o pipefail
    local backup_dir=$1 config=$2 db=$3
    if [[ -f $backup_dir/database.sql.gz ]]; then
        gzip -dc -- "$backup_dir/database.sql.gz"
    else
        cat -- "$backup_dir/database.sql"
    fi | mariadb --defaults-file="$config" --binary-mode --local-infile=0 "$db" >/dev/null
)

# Accept only the current template or its exact pre-restore-gate predecessor.
mi_restore_template_status() {
    local path=$1 text=$2 old
    mi_safe_path "$path" && [[ -f $path && $(stat -c '%u:%a:%h' "$path") == 0:644:1 ]] || return 1
    cmp -s -- "$path" <(printf '%s\n' "$text") && return 0
    old=$(printf '%s\n' "$text" | grep -v -F 'restore-in-progress') || return 1
    cmp -s -- "$path" <(printf '%s\n' "$old") || return 1
    return 10
}

mi_restore_templates() {
    local job type path text rc
    MI_RESTORE_PATHS=() MI_RESTORE_TEXTS=()
    mi_c_web_texts && mi_c_control_status || return 1
    for path in "$MI_C_POOL" "$MI_C_ROUTES" "$MI_C_HTTP"; do
        case $path in "$MI_C_POOL") text=$MI_C_POOL_TEXT;; "$MI_C_ROUTES") text=$MI_C_ROUTE_TEXT;; *) text=$MI_C_HTTP_TEXT;; esac
        rc=0; mi_restore_template_status "$path" "$text" || rc=$?
        [[ $rc == 0 || $rc == 10 ]] || return 1
        if [[ $rc == 10 ]]; then
            MI_RESTORE_PATHS+=("$path"); MI_RESTORE_TEXTS+=("$text")
        fi
    done
    for job in email hit segments campaigns-update campaigns-trigger backup backup-recovery; do
        for type in service timer; do
            [[ $type != timer || ( $job != email && $job != hit && $job != backup-recovery ) ]] || continue
            path=$(mi_e_unit_file "$job" "$type") && text=$(mi_e_unit_text "$job" "$type") || return 1
            rc=0; mi_restore_template_status "$path" "$text" || rc=$?
            [[ $rc == 0 || $rc == 10 ]] || return 1
            if [[ $rc == 10 ]]; then
                MI_RESTORE_PATHS+=("$path"); MI_RESTORE_TEXTS+=("$text")
            fi
        done
    done
}

# Called only after replacement confirmation. Roll back exact files on failure.
mi_restore_upgrade_templates() (
    local dir i path tmp
    (( ${#MI_RESTORE_PATHS[@]} )) || exit 0
    dir=$(mktemp -d -- "$MI_STATE_DIR/.restore-config.XXXXXXXX") || exit 1
    rollback() {
        local rc=$? j
        trap - EXIT
        if (( rc != 0 )); then
            for ((j=0; j<${#MI_RESTORE_PATHS[@]}; j++)); do
                [[ ! -f $dir/$j ]] || install -o root -g root -m 644 -- "$dir/$j" "${MI_RESTORE_PATHS[j]}" || echo 'Config rollback failed' >&2
            done
            systemctl daemon-reload && systemctl reload "$MI_C_FPM_SERVICE" nginx.service || echo 'Service reload requires review' >&2
            echo "Original managed configuration retained in $dir" >&2
        else
            rm -rf -- "$dir"
        fi
        exit "$rc"
    }
    trap rollback EXIT
    for ((i=0; i<${#MI_RESTORE_PATHS[@]}; i++)); do
        path=${MI_RESTORE_PATHS[i]}
        cp -- "$path" "$dir/$i" || exit 1
        tmp=$(mktemp -- "$(dirname -- "$path")/.restore.XXXXXXXX") || exit 1
        printf '%s\n' "${MI_RESTORE_TEXTS[i]}" > "$tmp" && chmod 644 "$tmp" && mv -fT -- "$tmp" "$path" || { rm -f -- "$tmp"; exit 1; }
    done
    nginx -t && "$MI_C_FPM" -t && systemctl daemon-reload &&
        systemctl reload "$MI_C_FPM_SERVICE" nginx.service || exit 1
)

mi_restore_target() {
    MI_INSTANCE=$1
    mi_valid_instance "$MI_INSTANCE" || return 1
    MI_INSTANCE_DIR=/etc/mautic-installer/instances/$MI_INSTANCE
    # Used by the sourced group-C credential helpers.
    # shellcheck disable=SC2034
    MI_SECRETS_DIR=$MI_INSTANCE_DIR/secrets
    MI_STATE_DIR=/var/lib/mautic-installer/$MI_INSTANCE
    MI_APP_DIR=/var/www/mautic/$MI_INSTANCE
    MI_BACKUP_DIR=/var/backups/mautic/$MI_INSTANCE
    MI_CONFIG_FILE=$MI_INSTANCE_DIR/backup-install.conf
    mi_private_file "$MI_CONFIG_FILE" && mi_config_load "$MI_CONFIG_FILE" &&
        mi_config_validate "$MI_INSTANCE" && mi_e_paths && mi_e_services &&
        mi_c_identity_status && mi_c_db_verify || return 1
    [[ $MI_C_DB_EXISTS == 1 && $MI_C_DB_USER_EXISTS == 1 ]] || return 1
    mi_b_managed_status "$MI_C_CONTROL/ready" "$MI_C_READY_TEXT" &&
        mi_private_dir "$MI_C_CONTROL/probe" &&
        mi_request_lock_status "$MI_C_CONTROL/request.lock" "$MI_C_GID" &&
        mi_restore_templates || return 1
    mi_safe_path "$MI_APP_DIR" && mi_private_dir "$MI_BACKUP_DIR" || return 1
}

mi_restore_queues_empty() {
    local queue=$1 transport
    [[ ! -L $queue ]] || return 1
    for transport in hit email failed; do
        mi_e_queue_empty "$queue/$transport" || return 1
    done
}

mi_restore_validate() {
    mi_c_db_verify && mi_c_deploy_verify && mi_c_install_verify &&
        mi_c_archive permissions "$MI_APP_DIR" "$MI_C_UID" "$MI_C_GID" sealed &&
        mi_restore_queues_empty "$MI_APP_DIR/var/queue" || return 1
    local id _repo commit directory version changes
    mi_d_paths && changes=$(mi_d_change_json queue) || return 1
    mi_c_php "$MI_LIB_DIR/group-d-config.php" inspect "$MI_APP_DIR/config/local.php" \
        <<< "$changes" >/dev/null 2>&1 || return 1
    while IFS='|' read -r id _repo commit directory version; do
        mi_d_source_verify "$id" "$commit" "$MI_APP_DIR/plugins/$directory" "$version" || return 1
        mi_d_compatibility "$id" "$MI_APP_DIR/plugins/$directory" || return 1
    done < <(mi_d_registry)
    mi_d_registry >/dev/null || return 1
    mi_c_php "$MI_APP_DIR/bin/console" doctrine:migrations:up-to-date --env=prod --no-debug --no-interaction >/dev/null 2>&1
}
