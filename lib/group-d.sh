#!/bin/bash
# Group D: pinned plugin artifacts, explicit filesystem Messenger and SES/SNS settings.
source "$MI_LIB_DIR/group-c.sh" || return 1

mi_d_paths() {
    mi_c_paths || return 1
    MI_D_REGISTRY="$(cd -- "$MI_LIB_DIR/.." && pwd -P)/config/plugins.json"
    MI_D_PLUGIN_TOOL="$MI_LIB_DIR/group-d-plugin.py"
    MI_D_CONFIG_TOOL="$MI_LIB_DIR/group-d-config.php"
    MI_D_PAYLOAD_TOOL="$MI_LIB_DIR/group-d-payload.py"
    MI_D_CONFIG="$MI_APP_DIR/config/local.php"
}
mi_d_py() { python3 "$MI_D_PLUGIN_TOOL" "$@"; }
mi_d_registry() {
    local -a options=()
    if [[ -z ${MI_INSTALL_RECOVERY_RUN:-} ]] &&
        { mi_ses_inputs_present "$MI_SECRETS_DIR" || mi_sns_input_present "$MI_SECRETS_DIR"; }; then
        options+=(--require-ses)
    fi
    [[ -z ${MI_CONFIG[MAUTIC_VERSION]:-} ]] || options+=("--mautic-version=${MI_CONFIG[MAUTIC_VERSION]}")
    mi_safe_path "$MI_D_REGISTRY" && [[ -f $MI_D_REGISTRY ]] || return 1
    mi_d_py registry "$MI_D_REGISTRY" "${options[@]}"
}
mi_d_state_key() { printf 'd20-%s' "$1"; }
mi_d_digest() { mi_d_py digest "$1"; }
mi_d_metadata() {
    local version_pattern=${2//./[.]}
    [[ -f $1/Config/config.php && ! -L $1/Config/config.php ]] &&
        grep -Eq "[\"']version[\"'][[:space:]]*=>[[:space:]]*[\"']$version_pattern[\"']" "$1/Config/config.php"
}
mi_d_plugins_ready_text() (
    set -o pipefail
    local digest
    digest=$(mi_d_registry | sha256sum) || return 1
    printf 'schema=1 registry=%s' "${digest%% *}"
)
mi_d_plugins_ready_status() {
    local expected=$1 file=$MI_STATE_DIR/d20-plugins-ready actual
    [[ -e $file || -L $file ]] || return 10
    mi_private_file "$file" || return 20
    actual=$(cat -- "$file") || return 20
    [[ $actual =~ ^schema=1\ registry=[a-f0-9]{64}$ ]] || return 20
    [[ $actual == "$expected" ]] && return 0
    return 10
}
mi_d_no_orphans() {
    local registry=$1 file id selected found
    for file in "$MI_STATE_DIR"/d20-*-digest; do
        [[ -e $file || -L $file ]] || continue
        id=${file##*/d20-}; id=${id%-digest}
        found=0
        while IFS='|' read -r selected _; do
            [[ $selected != "$id" ]] || found=1
        done <<< "$registry"
        if (( ! found )); then
            echo "Previously installed plugin $id is no longer selected; manual review required" >&2
            return 20
        fi
    done
}
mi_d_source_verify() {
    local id=$1 commit=$2 dest=$3 version=$4 rc digest digest_rc
    mi_c_record_status "d20-$id" "schema=1 plugin=$id commit=$commit version=$version"; rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 20
    if [[ ! -e $dest && ! -L $dest ]]; then
        if [[ -e $MI_STATE_DIR/d20-$id-digest || -L $MI_STATE_DIR/d20-$id-digest ]]; then
            mi_private_file "$MI_STATE_DIR/d20-$id-digest" || return 20
        fi
        return 10
    fi
    [[ -d $dest && ! -L $dest ]] || return 20
    mi_safe_path "$dest" || return 20
    # An interrupted publication is replaced from the validated pinned source.
    [[ $rc == 0 ]] || return 10
    if [[ ! -e $MI_STATE_DIR/d20-$id-digest && ! -L $MI_STATE_DIR/d20-$id-digest ]]; then return 10; fi
    digest=$(mi_d_digest "$dest") || return 20
    # Registered version must also agree with the plugin's own metadata.
    mi_d_metadata "$dest" "$version" || return 20
    mi_c_record_status "d20-$id-digest" "$digest"; digest_rc=$?
    [[ $digest_rc == 0 || $digest_rc == 10 ]] || return 20
    [[ $rc == 0 && $digest_rc == 0 ]] && return 0
    return 10
}
mi_d_compatibility() {
    local id=$1 manifest=$2/composer.json
    [[ -f $manifest && ! -L $manifest ]] || { mi_error "Plugin $id: missing composer.json"; return 1; }
    mi_c_php "$MI_LIB_DIR/group-d-compatibility.php" "$MI_APP_DIR" "$MI_C_COMPOSER" "$id" < "$manifest"
}
mi_d_plugins_verify() {
    local id repo commit directory version rc missing=0 registry
    mi_c_permissions_verify || return 20
    registry=$(mi_d_registry) || return 20
    mi_d_no_orphans "$registry" || return 20
    while IFS='|' read -r id repo commit directory version; do
        mi_d_source_verify "$id" "$commit" "$MI_APP_DIR/plugins/$directory" "$version"
        rc=$?
        case "$rc" in
            0) mi_d_compatibility "$id" "$MI_APP_DIR/plugins/$directory" || return 20;;
            10) missing=1;;
            *) return 20;;
        esac
    done <<< "$registry"
    (( missing == 0 )) || return 10
    local ready
    ready=$(mi_d_plugins_ready_text) || return 20
    mi_d_plugins_ready_status "$ready"
}
mi_d_plugins_check() {
    mi_c_permissions_verify && mi_require_commands git python3 tar runuser findmnt && \
        mi_d_registry >/dev/null && mi_c_allow_missing mi_d_plugins_verify
}
mi_d_install_one() (
    local id=$1 repo=$2 commit=$3 directory=$4 version=$5 rc stage dest digest actual mounts mount
    umask 022
    [[ $directory =~ ^[A-Z][A-Za-z0-9]{0,79}Bundle$ ]] || return 1
    dest=$MI_APP_DIR/plugins/$directory
    mi_d_source_verify "$id" "$commit" "$dest" "$version"; rc=$?
    if [[ $rc == 0 ]]; then
        mi_d_compatibility "$id" "$dest"
        return $?
    fi
    [[ $rc == 10 ]] || return 1
    mi_safe_path "$MI_APP_DIR/plugins" && [[ -d $MI_APP_DIR/plugins ]] || return 1
    stage=$(mktemp -d -- "$MI_APP_DIR/plugins/.mi-d20-$id.XXXXXXXX") || return 1
    trap 'rm -rf -- "$stage"' EXIT
    (umask 022; mkdir -- "$stage/checkout" "$stage/code") || return 1
    # A fresh repository with an explicit HTTPS remote avoids executable git hooks.
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
    git -c protocol.file.allow=never -c protocol.ext.allow=never init -q "$stage/checkout" || return 1
    git -C "$stage/checkout" remote add origin "https://github.com/$repo.git" || return 1
    git -C "$stage/checkout" -c protocol.file.allow=never -c protocol.ext.allow=never fetch --quiet --depth=1 origin "$commit" || return 1
    [[ $(git -C "$stage/checkout" rev-parse FETCH_HEAD) == "$commit" ]] || return 1
    (set -o pipefail; git -C "$stage/checkout" archive FETCH_HEAD | mi_d_py extract "$stage/code") || return 1
    mi_d_py bundle "$stage/code" "$version" || { echo "Plugin $id: invalid metadata; review with bash plugins.sh --sources" >&2; return 1; }
    mi_d_compatibility "$id" "$stage/code" || return 1
    digest=$(mi_d_digest "$stage/code") || return 1
    mi_c_record_status "d20-$id-digest" "$digest"; rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 1
    if [[ -e $dest || -L $dest ]]; then
        # Replace an incomplete publication only during the running installation.
        mi_safe_path "$dest" && [[ -d $dest && ! -L $dest ]] || return 1
        mi_install_session_status "${MI_STATE_DIR%/*}/_host" "$MI_INSTANCE" && \
            ! mi_install_live_exists "$MI_INSTANCE" || return 1
        mounts=$(findmnt -rn -o TARGET) || return 1
        while IFS= read -r mount; do
            [[ $mount != "$dest" && $mount != "$dest/"* ]] || return 1
        done <<< "$mounts"
        rm -rf -- "$dest" || return 1
    fi
    # Staging is on the destination filesystem. A stop after removal can resume.
    mv -nT -- "$stage/code" "$dest" && [[ ! -e $stage/code ]] || return 1
    actual=$(mi_d_digest "$dest") && [[ $actual == "$digest" ]] || return 1
    mi_c_record "d20-$id-digest" "$digest" && \
        mi_c_record "d20-$id" "schema=1 plugin=$id commit=$commit version=$version"
)
mi_d_plugins_apply() {
    local id repo commit directory version registry marker=$MI_STATE_DIR/d20-plugins-ready
    registry=$(mi_d_registry) && mi_d_no_orphans "$registry" || return 1
    # Invalidate the previous completion record before changing any plugins.
    if [[ -e $marker || -L $marker ]]; then
        mi_private_file "$marker" && rm -- "$marker" || return 1
    fi
    while IFS='|' read -r id repo commit directory version; do
        mi_d_install_one "$id" "$repo" "$commit" "$directory" "$version" || return 1
    done <<< "$registry"
    # Plugin metadata must be visible to Mautic; no Composer update on production.
    mi_c_php "$MI_APP_DIR/bin/console" mautic:plugins:reload --env=prod --no-debug --no-interaction >/dev/null 2>&1 || return 1
    mi_c_php "$MI_APP_DIR/bin/console" cache:clear --env=prod --no-debug --no-interaction >/dev/null 2>&1 || return 1
    local ready
    ready=$(mi_d_plugins_ready_text) && mi_c_record d20-plugins-ready "$ready"
}
mi_d_change_json() {
    local access secret
    case "$1" in
        queue) python3 "$MI_D_PAYLOAD_TOOL" queue;;
        ses)
            access=$(mi_secret_get "$MI_SECRETS_DIR" SES_ACCESS_KEY_ID) &&
                secret=$(mi_secret_get "$MI_SECRETS_DIR" SES_SECRET_ACCESS_KEY) || return 1
            printf '%s\n' "$access" "$secret" "${MI_CONFIG[SES_REGION]:-}" "${MI_CONFIG[SES_RATE_LIMIT]}" |
                python3 "$MI_D_PAYLOAD_TOOL" ses;;
        sns) mi_secret_get "$MI_SECRETS_DIR" SNS_TOPIC_ARN | python3 "$MI_D_PAYLOAD_TOOL" sns;;
        *) return 1;;
    esac
}
mi_d_cache_record_name() {
    case "$1" in
        queue) printf 'd10-cache-pending';;
        ses) printf 'd30-cache-pending';;
        sns) printf 'd40-cache-pending';;
        *) return 1;;
    esac
}
mi_d_file_status() {
    local rc
    [[ -f $MI_D_CONFIG && ! -L $MI_D_CONFIG ]] || return 20
    mi_c_php "$MI_D_CONFIG_TOOL" inspect "$MI_D_CONFIG" >/dev/null 2>&1
    rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 20
    return "$rc"
}
mi_d_changes_status() {
    local mode=$1 changes record pending rc
    record=$(mi_d_cache_record_name "$mode") && changes=$(mi_d_change_json "$mode") || return 20
    mi_c_record_status "$record" "schema=1 mode=$mode"; pending=$?
    [[ $pending == 0 || $pending == 10 ]] || return 20
    mi_d_file_status <<< "$changes"; rc=$?
    [[ $rc == 0 && $pending == 0 ]] && return 10
    return "$rc"
}
mi_d_changes_apply() (
    local mode=$1 changes record pending status tmp= original= published=0 restore
    record=$(mi_d_cache_record_name "$mode") && changes=$(mi_d_change_json "$mode") || return 1
    mi_c_record_status "$record" "schema=1 mode=$mode"; pending=$?
    [[ $pending == 0 || $pending == 10 ]] || return 1
    mi_d_file_status <<< "$changes"; status=$?
    [[ $status == 0 || $status == 10 ]] || return 1
    [[ $status != 0 || $pending != 10 ]] || return 0
    cleanup_config() {
        local rc=$?
        if (( published )); then
            if ! restore=$(mktemp -- "$MI_APP_DIR/config/.mi-local.XXXXXXXX") ||
                ! cat -- "$original" > "$restore" ||
                ! chown root:"$MI_C_GID" "$restore" || ! chmod 640 "$restore" ||
                ! mv -fT -- "$restore" "$MI_D_CONFIG"; then
                echo 'CRITICAL: could not restore previous Mautic configuration' >&2
                exit 1
            fi
        fi
        rm -f -- "$tmp" "${original:-}"
        exit "$rc"
    }
    trap cleanup_config EXIT
    if [[ $status == 10 ]]; then
        tmp=$(mktemp -- "$MI_APP_DIR/config/.mi-local.XXXXXXXX") || return 1
        # A stopped process can leave this root-private copy for f30 cleanup.
        original=$(mktemp -- "$MI_STATE_DIR/.tmp.XXXXXXXX") || return 1
        cat -- "$MI_D_CONFIG" > "$original" || return 1
        mi_c_php "$MI_D_CONFIG_TOOL" render "$MI_D_CONFIG" <<< "$changes" > "$tmp" || return 1
        "$MI_C_PHP" -l "$tmp" >/dev/null || return 1
        chown root:"$MI_C_GID" "$tmp" && chmod 640 "$tmp" || return 1
        mi_c_record "$record" "schema=1 mode=$mode" || return 1
        [[ ! -L $MI_D_CONFIG && -f $MI_D_CONFIG ]] || return 1
        mv -fT -- "$tmp" "$MI_D_CONFIG" || return 1
        published=1
    fi
    mi_c_php "$MI_APP_DIR/bin/console" cache:clear --env=prod --no-debug --no-interaction >/dev/null 2>&1 ||
        { mi_error "Could not refresh Mautic production cache for $mode"; return 1; }
    mi_c_php "$MI_D_CONFIG_TOOL" effective "$MI_APP_DIR" <<< "$changes" >/dev/null 2>&1 ||
        { mi_error "Effective Mautic configuration verification failed for $mode"; return 1; }
    published=0
    rm -- "$MI_STATE_DIR/$record"
)
mi_d_queue_verify() {
    mi_d_plugins_verify || return 20
    mi_d_changes_status queue
}
mi_d_queue_check() { mi_c_permissions_verify && mi_d_plugins_verify && mi_c_allow_missing mi_d_queue_verify; }
mi_d_queue_apply() { mi_d_changes_apply queue; }
mi_d_ses_verify() {
    mi_ses_inputs_present "$MI_SECRETS_DIR" || return 20
    mi_d_plugins_verify || return 20
    mi_d_changes_status ses
}
mi_d_ses_check() {
    mi_d_queue_verify && mi_ses_inputs_present "$MI_SECRETS_DIR" && \
        mi_c_allow_missing mi_d_ses_verify
}
mi_d_ses_apply() { mi_d_changes_apply ses; }
mi_d_sns_verify() {
    mi_sns_input_present "$MI_SECRETS_DIR" && mi_d_plugins_verify || return 20
    mi_d_changes_status sns
}
mi_d_sns_check() {
    mi_d_plugins_verify && mi_sns_input_present "$MI_SECRETS_DIR" && \
        mi_c_allow_missing mi_d_sns_verify
}
mi_d_sns_apply() { mi_d_changes_apply sns; }
mi_d_rate_verify() {
    mi_d_ses_verify || return 20
    # The pinned SES plugin implements a shared file token bucket. A limit is
    # verified via the DSN; aggregate workers are configured in group E.
    [[ -f $MI_APP_DIR/plugins/AmazonSesBundle/Mailer/Transport/AmazonSesTransport.php ]] || return 20
    grep -q 'flock(' "$MI_APP_DIR/plugins/AmazonSesBundle/Mailer/Transport/AmazonSesTransport.php" || return 20
}
mi_d_rate_check() { mi_d_ses_verify && mi_c_allow_missing mi_d_rate_verify; }
mi_d_rate_apply() { mi_d_rate_verify; }
