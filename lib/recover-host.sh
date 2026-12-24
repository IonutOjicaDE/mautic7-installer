#!/bin/bash
# Host recovery runs inside the installation orchestrator and its locks.
MI_RECOVERY_INBOX=/root/mautic-restore

mi_recovery_read() {
    local record=$1 line
    [[ -e $record || -L $record ]] || return 10
    mi_private_file "$record" || return 1
    line=$(cat -- "$record") || return 1
    [[ $line =~ ^schema=1\ instance=([a-z][a-z0-9-]{0,31})\ backup=([0-9]{8}T[0-9]{6}Z-[0-9]+)\ digest=([0-9a-f]{64})\ phase=(prepare|import|ready|activate)$ ]] || return 1
    recovery_instance=${BASH_REMATCH[1]} recovery_name=${BASH_REMATCH[2]}
    recovery_digest=${BASH_REMATCH[3]} recovery_phase=${BASH_REMATCH[4]}
}

mi_recovery_write() {
    local record=$1 phase=$2
    printf 'schema=1 instance=%s backup=%s digest=%s phase=%s\n' \
        "$recovery_instance" "$recovery_name" "$recovery_digest" "$phase" |
        mi_atomic_write "$record" || return 1
    recovery_phase=$phase
}

mi_recovery_input() {
    python3 -B "$MI_LIB_DIR/recover-host.py" input "$MI_RECOVERY_INBOX/$recovery_name" "$recovery_instance" "$1"
}

mi_recovery_verify_source() {
    local dir=$MI_RECOVERY_INBOX/$recovery_name digest
    mi_private_dir "$MI_RECOVERY_INBOX" && mi_private_dir "$dir" || return 1
    python3 -B "$MI_LIB_DIR/recover-host.py" verify "$dir" "$recovery_instance" || return 1
    digest=$(sha256sum -- "$dir/SHA256SUMS") || return 1
    digest=${digest%% *}
    [[ -z $recovery_digest || $digest == "$recovery_digest" ]] ||
        { mi_error 'The selected backup has changed since confirmation'; return 1; }
    recovery_digest=$digest
}

mi_recovery_load_inputs() {
    local saved expected actual name
    local -a options registry required=(DB_PASSWORD MAUTIC_ADMIN_PASSWORD)
    saved=$(mi_recovery_input backup-install.conf) && mi_config_parse <<< "$saved" &&
        mi_config_validate "$recovery_instance" || return 1
    [[ -n ${MI_CONFIG[MAUTIC_ADMIN_EMAIL]:-} ]] ||
        { mi_error 'Backup is missing the managed administrator email setting'; return 1; }
    options=("--mautic-version=${MI_CONFIG[MAUTIC_VERSION]}")
    for name in "${required[@]}"; do mi_recovery_input "$name" >/dev/null || return 1; done
    expected=$(mi_recovery_input plugins) || return 1
    mi_safe_path "$BASE/config/plugins.json" || return 1
    registry=(python3 -B "$MI_LIB_DIR/group-d-plugin.py" registry "$BASE/config/plugins.json" "${options[@]}")
    actual=$("${registry[@]}" | sha256sum) || return 1
    [[ $expected == "schema=1 registry=${actual%% *}" ]] ||
        { mi_error 'Use an installer checkout with the plugin revisions recorded in the backup'; return 1; }
    recovery_pins=$("${registry[@]}") || return 1

    # SSH access is confirmed on this host. Initial credential delivery is for new installs.
    MI_CONFIG[SSH_KEY_ACCESS_CONFIRMED]=yes
    MI_CONFIG[SEND_PASSWORD_EMAIL]=no
}

mi_recovery_inventory() {
    local numbered=$1 listing= rc=0 index candidate
    backups=()
    printf 'Backup directory: %s\n' "$MI_RECOVERY_INBOX"
    mi_safe_path "$MI_RECOVERY_INBOX" || { mi_error 'Unsafe backup directory'; return 1; }
    if [[ -e $MI_RECOVERY_INBOX ]]; then
        mi_private_dir "$MI_RECOVERY_INBOX" || { mi_error 'Backup directory must be root-owned with mode 0700'; return 1; }
        # A new host needs Python for discovery only when a backup set is present.
        for candidate in "$MI_RECOVERY_INBOX"/*; do
            [[ ${candidate##*/} =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]+$ ]] || continue
            mi_require_commands python3 || return 1
            listing=$(python3 -B "$MI_LIB_DIR/recover-host.py" list "$MI_RECOVERY_INBOX") || rc=$?
            [[ $rc == 0 || $rc == 3 ]] || return 1
            break
        done
    fi
    if [[ -z $listing ]]; then
        printf 'No valid backups found in %s.\n' "$MI_RECOVERY_INBOX"
        return 0
    fi
    mapfile -t backups <<< "$listing"
    printf 'Available backups (instance, UTC timestamp and set ID):\n'
    for index in "${!backups[@]}"; do
        if [[ $numbered == yes ]]; then
            printf '  %d) %s\n' "$((index + 1))" "${backups[$index]}"
        else
            printf '  - %s\n' "${backups[$index]}"
        fi
    done
}

mi_recovery_check_destination() (
    local path db found=0
    local MI_INSTANCE=$recovery_instance
    if path=$(mi_install_existing_mautic); then
        mi_error "Existing Mautic path: $path"
        found=1
    fi
    if command -v mariadb >/dev/null 2>&1; then
        source "$MI_LIB_DIR/group-c.sh" && mi_c_paths || return 1
        db=$(printf "SELECT SCHEMA_NAME FROM information_schema.SCHEMATA WHERE BINARY SCHEMA_NAME = '%s';\n" "$MI_C_DB" |
            mi_c_sql_root) || { mi_error "Cannot check for Mautic database: $MI_C_DB"; return 1; }
        if [[ -n $db ]]; then
            mi_error "Existing Mautic database: $db"
            found=1
        fi
    fi
    (( found == 0 ))
)

mi_recovery_choose() {
    local answer
    if (( ${#backups[@]} == 0 )); then
        printf 'Continue with a new installation? [y/N] '
        IFS= read -r answer && [[ $answer == y || $answer == Y ]]
        return $?
    fi
    printf 'Select a backup number, enter N for a new installation, or press Enter to stop: '
    IFS= read -r answer || return 1
    [[ $answer != [nN] ]] || return 0
    [[ $answer =~ ^[1-9][0-9]{0,8}$ ]] &&
        (( answer <= ${#backups[@]} )) || return 1
    read -r recovery_instance recovery_name <<< "${backups[answer-1]}"
    [[ -z $instance || $instance == "$recovery_instance" ]] ||
        { mi_error 'The selected backup belongs to a different instance'; return 1; }
    mi_recovery_verify_source && mi_recovery_load_inputs && mi_recovery_check_destination || return 1
    printf 'Restore %s (%s) from %s\n' "$recovery_instance" "${MI_CONFIG[DOMAIN]}" "$recovery_name"
    printf 'Mautic %s, PHP %s, SSH port %s, TLS %s\n' \
        "${MI_CONFIG[MAUTIC_VERSION]}" "${MI_CONFIG[PHP_VERSION]}" "${MI_CONFIG[SSH_PORT]}" "${MI_CONFIG[TLS_MODE]}"
    while IFS='|' read -r plugin _ commit _ version; do
        printf '  %s %s (%s)\n' "$plugin" "$version" "$commit"
    done <<< "$recovery_pins"
    printf 'Check key-authenticated SSH and console recovery on this server before continuing.\n'
    printf "Type 'RESTORE %s %s' to confirm: " "$recovery_instance" "$recovery_name"
    IFS= read -r answer && [[ $answer == "RESTORE $recovery_instance $recovery_name" ]]
}

mi_recovery_copy_input() {
    local name=$1 dest=$2 value rc=0
    if [[ ${3:-} == optional ]]; then
        value=$(python3 -B "$MI_LIB_DIR/recover-host.py" optional-input \
            "$MI_RECOVERY_INBOX/$recovery_name" "$recovery_instance" "$name") || rc=$?
        [[ $rc != 10 ]] || return 0
        [[ $rc == 0 ]] || return 1
    else
        value=$(mi_recovery_input "$name") || return 1
    fi
    if [[ -e $dest || -L $dest ]]; then
        mi_private_file "$dest" && cmp -s -- "$dest" <(printf '%s\n' "$value")
    else
        printf '%s\n' "$value" | mi_atomic_write "$dest"
    fi
}

mi_recovery_prepare() {
    local instance_dir=${config%/*} key name
    local -a required=(DB_PASSWORD MAUTIC_ADMIN_PASSWORD)
    mi_recovery_load_inputs && mi_ensure_private_dir "$instance_dir" &&
        mi_ensure_private_dir "$instance_dir/secrets" || return 1
    local text existing
    text=$(for key in "${!MI_CONFIG[@]}"; do printf '%s=%s\n' "$key" "${MI_CONFIG[$key]}"; done | LC_ALL=C sort) || return 1
    if [[ -e $config || -L $config ]]; then
        # Older recovery configs may still contain the retired mail flags.
        existing=$(mi_config_load "$config" && {
            for key in "${!MI_CONFIG[@]}"; do printf '%s=%s\n' "$key" "${MI_CONFIG[$key]}"; done | LC_ALL=C sort
        }) && [[ $existing == "$text" ]] || return 1
    else
        printf '%s\n' "$text" | mi_atomic_write "$config" || return 1
    fi
    for name in "${required[@]}"; do
        mi_recovery_copy_input "$name" "$instance_dir/secrets/$name" || return 1
    done
    for name in SES_ACCESS_KEY_ID SES_SECRET_ACCESS_KEY SNS_TOPIC_ARN SMTP_USERNAME SMTP_PASSWORD; do
        mi_recovery_copy_input "$name" "$instance_dir/secrets/$name" optional || return 1
    done
    mi_recovery_copy_input backup-retention.conf "$instance_dir/backup-retention.conf" &&
        python3 -B "$MI_LIB_DIR/backup-catalog.py" policy "$instance_dir/backup-retention.conf"
}

mi_recovery_remove_stage() {
    local root=$1
    rm -rf --one-file-system -- "$root/work" &&
        rm -f -- "$root/owner" && rmdir -- "$root"
}

mi_recovery_restore() (
    set -e -o pipefail
    umask 077
    source "$MI_LIB_DIR/restore-target.sh"
    mi_require_commands mountpoint findmnt curl mariadb gzip flock systemctl
    [[ $recovery_phase == import ]]
    MI_INSTANCE=$instance
    MI_INSTANCE_DIR=${config%/*}
    MI_SECRETS_DIR=$MI_INSTANCE_DIR/secrets
    MI_STATE_DIR=$state
    MI_APP_DIR=/var/www/mautic/$instance
    # Read by mi_e_paths from group E.
    # shellcheck disable=SC2034
    MI_BACKUP_DIR=$MI_BACKUP_HOST_PATH/$instance
    mi_private_dir "$MI_SECRETS_DIR"
    mi_e_paths && mi_c_identity_status && mi_c_web_files &&
        mi_request_lock_status "$MI_C_CONTROL/request.lock" "$MI_C_GID" &&
        mi_c_record_status c30.database "$MI_C_DB_TEXT" && mi_c_db_inventory || exit 1
    [[ $MI_C_DB_USER_EXISTS == 1 ]]
    mi_c_db_auth db-auth-only && mi_c_db_grants || exit 1

    local dir=$MI_RECOVERY_INBOX/$recovery_name gate=$MI_C_CONTROL/restore-in-progress
    local stage_root=${MI_APP_DIR%/*}/.recovery-$instance stage
    local owner="schema=1 instance=$instance backup=$recovery_name digest=$recovery_digest"
    local request_fd mount mounts php pass id commit plugin version leftover
    [[ ! -e $MI_C_CONTROL/live && ! -L $MI_C_CONTROL/live ]]
    [[ ! -e $MI_C_CONTROL/backup-in-progress && ! -L $MI_C_CONTROL/backup-in-progress ]]
    mi_safe_path "$MI_APP_DIR"
    mi_safe_path "$stage_root"
    if mountpoint -q -- "$MI_APP_DIR" || mountpoint -q -- "$stage_root"; then exit 1; fi
    mounts=$(findmnt -rn -o TARGET)
    while IFS= read -r mount; do
        [[ $mount != "$MI_APP_DIR/"* && $mount != "$stage_root/"* ]] || exit 1
    done <<< "$mounts"

    if [[ -e $stage_root ]]; then
        mi_private_dir "$stage_root"
        leftover=$(find "$stage_root" -mindepth 1 -maxdepth 1 -print -quit)
        if [[ -n $leftover ]]; then mi_b_managed_status "$stage_root/owner" "$owner" || exit 1; fi
        mi_recovery_remove_stage "$stage_root"
    fi
    mkdir -m 700 -- "$stage_root"
    trap 'mi_recovery_remove_stage "$stage_root"' EXIT
    trap 'exit 1' HUP INT TERM
    mi_b_write_managed "$stage_root/owner" "$owner" || exit 1
    stage=$stage_root/work
    mkdir -m 700 -- "$stage"
    mkdir -m 755 -- "$stage/app"
    (umask 022; python3 -B "$MI_LIB_DIR/restore-extract.py" "$dir/application.tar.gz" "$stage/app")
    php=$(mi_c_php_actual)
    mi_c_archive verify "$stage/app" "$MI_STATE_DIR/c40-manifest.json" "${MI_CONFIG[MAUTIC_VERSION]}" "$php"
    while IFS='|' read -r id _ commit plugin version; do
        mi_d_source_verify "$id" "$commit" "$stage/app/plugins/$plugin" "$version" || exit 1
    done <<< "$recovery_pins"
    mi_c_archive prepare "$stage/app" "$MI_C_UID" "$MI_C_GID"
    mi_c_archive seal "$stage/app" "$MI_C_UID" "$MI_C_GID"
    mi_c_archive permissions "$stage/app" "$MI_C_UID" "$MI_C_GID" sealed
    if [[ -f $dir/database.sql.gz ]]; then gzip -t -- "$dir/database.sql.gz"; fi
    pass=$(mi_c_db_secret)
    printf '[client]\nuser=%s\npassword=%s\nhost=localhost\n' "$MI_C_USER" "$pass" > "$stage/client.cnf"
    unset pass

    mi_b_write_managed "$gate" "schema=1 instance=$instance" || exit 1
    local status
    status=$(curl --noproxy '*' --silent --show-error --connect-timeout 5 --max-time 30 \
        --unix-socket "$MI_C_CONTROL/probe/http.sock" --output /dev/null --write-out '%{http_code}' \
        "http://${MI_CONFIG[DOMAIN]}/s/login")
    [[ $status == 503 ]] || { mi_error 'Loaded web configuration does not enforce the restore gate'; exit 1; }
    exec {request_fd}<"$MI_C_CONTROL/request.lock"
    flock -x -w 120 "$request_fd"
    # This database belongs to the new, unpublished target. Reset on a retry
    # so a partial SQL import can never become the basis of the next attempt.
    printf 'DROP DATABASE IF EXISTS `%s`;\nCREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\n' \
        "$MI_C_DB" "$MI_C_DB" | mi_c_sql_root >/dev/null
    mi_restore_import_sql "$dir" "$stage/client.cnf" "$MI_C_DB" ||
        { mi_error 'SQL import failed; the recovery gate remains closed'; exit 1; }
    if [[ -e $MI_APP_DIR ]]; then mv -T -- "$MI_APP_DIR" "$stage/previous"; fi
    mv -nT -- "$stage/app" "$MI_APP_DIR"
    [[ ! -e $stage/app ]]
    mi_c_record c70.intent "$MI_C_INSTALL_TEXT" || exit 1
    mi_c_install_bridge verify >/dev/null 2>&1 ||
        { mi_error 'Restored schema, configuration or administrator verification failed'; exit 1; }
    mi_c_record c70.complete "$MI_C_INSTALL_TEXT" || exit 1
    mi_restore_validate || { mi_error 'Restored application verification failed; the recovery gate remains closed'; exit 1; }
    # Reload so PHP cannot retain cached code from the previous application tree.
    systemctl reload "$MI_C_FPM_SERVICE"
    exec {request_fd}<&-
    # c80 enables and checks the private probe on a new target.
    rm -- "$gate"
    if [[ -e $MI_C_CONTROL/ready ]] && ! mi_c_login_probe; then
        mi_b_write_managed "$gate" "schema=1 instance=$instance" || exit 1
        mi_error 'Private login probe failed; recovery remains paused'
        exit 1
    fi
)

mi_recovery_activate() {
    local answer
    printf 'The restored instance is private. Confirm the DNS cutover and stop the old instance if it still exists.\n'
    printf "Type 'ACTIVATE %s' to start the workers and proceed to public activation: " "$instance"
    IFS= read -r answer && [[ $answer == "ACTIVATE $instance" ]]
}
