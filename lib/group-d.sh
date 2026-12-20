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
    mi_safe_path "$MI_D_REGISTRY" && [[ -f $MI_D_REGISTRY ]] || return 1
    mi_d_py registry "$MI_D_REGISTRY"
}
mi_d_state_key() { printf 'd20-%s' "$1"; }
mi_d_digest() { mi_d_py digest "$1"; }
mi_d_source_verify() {
    local id=$1 commit=$2 dest=$3 version=$4 stamp="$MI_STATE_DIR/d20-$id" rc expected digest
    mi_c_record_status "d20-$id" "schema=1 plugin=$id commit=$commit version=$version"; rc=$?
    case $rc in 10) [[ ! -e $dest && ! -L $dest ]] && return 10; return 20;; 0);; *) return 20;; esac
    [[ -d $dest && ! -L $dest ]] || return 20
    mi_safe_path "$dest" || return 20
    digest=$(mi_d_digest "$dest") || return 20
    mi_c_record_status "d20-$id-digest" "$digest" || return 20
    # Registered version must also agree with the plugin's own metadata.
    grep -Eq "'version'[[:space:]]*=>[[:space:]]*'$version'" "$dest/Config/config.php" || return 20
}
mi_d_plugins_verify() {
    local id repo commit directory version rc missing=0
    mi_c_permissions_verify || return 20
    while IFS='|' read -r id repo commit directory version; do
        mi_d_source_verify "$id" "$commit" "$MI_APP_DIR/plugins/$directory" "$version"
        rc=$?
        case "$rc" in 0);; 10) missing=1;; *) return 20;; esac
    done < <(mi_d_registry)  # Registry errors checked explicitly below.
    mi_d_registry >/dev/null || return 20
    (( missing == 0 )) && return 0
    return 10
}
mi_d_plugins_check() {
    mi_c_permissions_verify && mi_require_commands git python3 tar runuser && \
        mi_d_registry >/dev/null && mi_c_allow_missing mi_d_plugins_verify
}
mi_d_install_one() (
    local id=$1 repo=$2 commit=$3 directory=$4 version=$5 rc stage source dest
    dest=$MI_APP_DIR/plugins/$directory
    mi_d_source_verify "$id" "$commit" "$dest" "$version"; rc=$?
    [[ $rc == 10 ]] || return $([[ $rc == 0 ]] && echo 0 || echo 1)
    mi_safe_path "$MI_APP_DIR/plugins" && [[ -d $MI_APP_DIR/plugins ]] || return 1
    stage=$(mktemp -d -- "/var/tmp/.m7-plugin-$id.XXXXXXXX") || return 1
    trap 'rm -rf -- "$stage"' EXIT
    mkdir -m 755 -- "$stage/checkout" "$stage/code" || return 1
    # A fresh repository with an explicit HTTPS remote avoids executable git hooks.
    git -c protocol.file.allow=never -c protocol.ext.allow=never init -q "$stage/checkout" || return 1
    git -C "$stage/checkout" remote add origin "https://github.com/$repo.git" || return 1
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -C "$stage/checkout" -c protocol.file.allow=never fetch --quiet --depth=1 origin "$commit" || return 1
    [[ $(git -C "$stage/checkout" rev-parse FETCH_HEAD) == "$commit" ]] || return 1
    (set -o pipefail; git -C "$stage/checkout" archive FETCH_HEAD | mi_d_py extract "$stage/code") || return 1
    grep -Eq "'version'[[:space:]]*=>[[:space:]]*'$version'" "$stage/code/Config/config.php" || return 1
    mi_d_digest "$stage/code" >/dev/null || return 1
    # No replacement of pre-existing plugins; interruption requires manual recovery.
    [[ ! -e $dest && ! -L $dest ]] || return 1
    mv -nT -- "$stage/code" "$dest" && [[ ! -e $stage/code ]] || return 1
    local digest
    digest=$(mi_d_digest "$dest") || return 1
    mi_c_record "d20-$id" "schema=1 plugin=$id commit=$commit version=$version" && \
        mi_c_record "d20-$id-digest" "$digest"
)
mi_d_plugins_apply() {
    local id repo commit directory version
    while IFS='|' read -r id repo commit directory version; do
        mi_d_install_one "$id" "$repo" "$commit" "$directory" "$version" || return 1
    done < <(mi_d_registry)
    mi_d_registry >/dev/null || return 1
    # Plugin metadata must be visible to Mautic; no Composer update on production.
    mi_c_php "$MI_APP_DIR/bin/console" mautic:plugins:reload --env=prod --no-debug --no-interaction >/dev/null 2>&1 || return 1
    mi_c_php "$MI_APP_DIR/bin/console" cache:clear --env=prod --no-debug --no-interaction >/dev/null 2>&1
}
mi_d_change_json() {
    case "$1" in
        queue) python3 "$MI_D_PAYLOAD_TOOL" queue;;
        ses) printf '%s\n%s\n%s\n%s\n' \
            "$(mi_secret_get "$MI_SECRETS_DIR" SES_ACCESS_KEY_ID)" \
            "$(mi_secret_get "$MI_SECRETS_DIR" SES_SECRET_ACCESS_KEY)" \
            "${MI_CONFIG[SES_REGION]}" "${MI_CONFIG[SES_RATE_LIMIT]}" | python3 "$MI_D_PAYLOAD_TOOL" ses;;
        sns) mi_secret_get "$MI_SECRETS_DIR" SNS_TOPIC_ARN | python3 "$MI_D_PAYLOAD_TOOL" sns;;
        *) return 1;;
    esac
}
mi_d_changes_status() {
    local mode=$1 changes rc
    [[ -f $MI_D_CONFIG && ! -L $MI_D_CONFIG ]] || return 20
    changes=$(mi_d_change_json "$mode") || return 20
    mi_c_php "$MI_D_CONFIG_TOOL" inspect "$MI_D_CONFIG" <<< "$changes" >/dev/null 2>&1
    rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 20
    return "$rc"
}
mi_d_changes_apply() (
    local mode=$1 changes tmp status
    changes=$(mi_d_change_json "$mode") || return 1
    mi_d_changes_status "$mode"; status=$?
    [[ $status == 10 ]] || return $([[ $status == 0 ]] && echo 0 || echo 1)
    tmp=$(mktemp -- "$MI_APP_DIR/config/.mi-local.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    # Rendering executes the existing PHP configuration as the unprivileged user;
    # only root atomically replaces the protected config file.
    mi_c_php "$MI_D_CONFIG_TOOL" render "$MI_D_CONFIG" <<< "$changes" > "$tmp" || return 1
    "$MI_C_PHP" -l "$tmp" >/dev/null || return 1
    chown root:"$MI_C_GID" "$tmp" && chmod 640 "$tmp" || return 1
    [[ ! -L $MI_D_CONFIG && -f $MI_D_CONFIG ]] || return 1
    mv -fT -- "$tmp" "$MI_D_CONFIG" || return 1
    mi_c_php "$MI_APP_DIR/bin/console" cache:clear --env=prod --no-debug --no-interaction >/dev/null 2>&1
)
mi_d_queue_verify() {
    mi_d_plugins_verify || return 20
    mi_d_changes_status queue
}
mi_d_queue_check() { mi_c_permissions_verify && mi_d_plugins_verify && mi_c_allow_missing mi_d_queue_verify; }
mi_d_queue_apply() { mi_d_changes_apply queue; }
mi_d_ses_verify() {
    [[ ${MI_CONFIG[ENABLE_SES]} == yes ]] || return 20
    mi_d_plugins_verify || return 20
    mi_d_changes_status ses
}
mi_d_ses_check() {
    mi_d_queue_verify && mi_secret_get "$MI_SECRETS_DIR" SES_ACCESS_KEY_ID >/dev/null && \
        mi_secret_get "$MI_SECRETS_DIR" SES_SECRET_ACCESS_KEY >/dev/null && \
        mi_c_allow_missing mi_d_ses_verify
}
mi_d_ses_apply() { mi_d_changes_apply ses; }
mi_d_sns_verify() {
    [[ ${MI_CONFIG[ENABLE_SNS]} == yes ]] || return 20
    mi_d_ses_verify || return 20
    mi_d_changes_status sns
}
mi_d_sns_check() {
    mi_d_ses_verify && mi_secret_get "$MI_SECRETS_DIR" SNS_TOPIC_ARN >/dev/null && \
        mi_c_allow_missing mi_d_sns_verify
}
mi_d_sns_apply() { mi_d_changes_apply sns; }
mi_d_rate_verify() {
    local changes
    mi_d_ses_verify || return 20
    # The pinned SES plugin implements a shared file token bucket. A limit is
    # verified via the DSN; aggregate workers are configured in group E.
    [[ ${MI_CONFIG[SES_RATE_LIMIT]} =~ ^[1-9][0-9]?$ ]] && (( MI_CONFIG[SES_RATE_LIMIT] <= 14 )) || return 20
    [[ -f $MI_APP_DIR/plugins/AmazonSesBundle/Mailer/Transport/AmazonSesTransport.php ]] || return 20
    grep -q 'flock(' "$MI_APP_DIR/plugins/AmazonSesBundle/Mailer/Transport/AmazonSesTransport.php" || return 20
}
mi_d_rate_check() { mi_d_ses_verify && mi_c_allow_missing mi_d_rate_verify; }
mi_d_rate_apply() { mi_d_rate_verify; }
