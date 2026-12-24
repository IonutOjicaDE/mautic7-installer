#!/bin/bash
[[ ${MI_STATE_LOADED:-} == 1 ]] && return 0
MI_STATE_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
# Markers are evidence of a past verification, never a substitute for live checks.
mi_state_init() { mi_ensure_private_dir "$1"; }
# One host-wide installation may be running. A completed record is permanent.
# Read the instance, phase and optional private configuration path.
mi_install_session_read() {
    local file=$1/install-session value
    mi_safe_path "$file" || return 20
    [[ -e $file ]] || return 10
    mi_private_file "$file" || return 20
    value=$(cat -- "$file") || return 20
    if [[ $value =~ ^schema=1\ instance=([a-z][a-z0-9-]{0,31})\ phase=(running|complete)$ ]]; then
        printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    elif [[ $value =~ ^schema=2\ instance=([a-z][a-z0-9-]{0,31})\ phase=running\ config=(/[a-zA-Z0-9_./-]+)$ ]]; then
        printf '%s running %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
        return 20
    fi
}
# 0 = running for this instance, 10 = absent, 20 = completed or invalid.
mi_install_session_status() {
    local value instance phase config
    mi_valid_instance "$2" || return 20
    value=$(mi_install_session_read "$1") || return $?
    read -r instance phase config <<< "$value"
    [[ $instance == "$2" && $phase == running &&
        ( -z $config || -z ${3:-} || $config == "$3" ) ]] || return 20
}
mi_install_session_write() {
    local host_dir=$1 instance=$2 phase=$3 config=${4:-} value
    mi_valid_instance "$instance" && [[ $phase == running || $phase == complete ]] && \
        mi_ensure_private_dir "$host_dir" || return 1
    if [[ -n $config ]]; then
        [[ $phase == running ]] && mi_private_file "$config" || return 1
        value="schema=2 instance=$instance phase=running config=$config"
    else
        value="schema=1 instance=$instance phase=$phase"
    fi
    printf '%s\n' "$value" | mi_atomic_write "$host_dir/install-session"
}
# Refuse an unowned application tree, including a different managed instance.
mi_install_existing_mautic() {
    local path
    if [[ -L /var/www/mautic || ( -e /var/www/mautic && ! -d /var/www/mautic ) ]]; then
        printf '%s\n' /var/www/mautic
        return 0
    fi
    for path in /var/www/mautic/* /var/www/mautic/.[!.]* /var/www/mautic/..?*; do
        if [[ -e $path || -L $path ]]; then printf '%s\n' "$path"; return 0; fi
    done
    for path in /var/www /var/www/html /var/www/html/mautic /opt/mautic; do
        if [[ -f $path/bin/console && ( -f $path/app/release_metadata.json || -f $path/config/local.php ) ]]; then
            printf '%s\n' "$path"
            return 0
        fi
    done
    return 1
}
mi_install_live_exists() {
    local path=/var/www/mautic-control/$1/live
    [[ -e $path || -L $path ]]
}
mi_state_mark_verified() {
    local dir=$1 module=$2 stamp
    mi_valid_module "$module" && mi_private_dir "$dir" || return 1
    stamp=$(date -u +'%Y-%m-%dT%H:%M:%SZ') || return 1
    printf 'schema=1\nmodule=%s\nverified_at=%s\n' "$module" "$stamp" | mi_atomic_write "$dir/$module.verified"
}
# 0 = valid marker; 10 = absent; 20 = malformed/unsafe or unreadable.
mi_state_status() {
    local dir=$1 module=$2 file
    local -a lines=()
    mi_valid_module "$module" && mi_safe_path "$dir" || return 20
    [[ -e $dir ]] || return 10
    mi_private_dir "$dir" || return 20
    file=$dir/$module.verified
    mi_safe_path "$file" || return 20
    [[ -e $file ]] || return 10
    mi_private_file "$file" && mapfile -t lines < "$file" || return 20
    [[ ${#lines[@]} == 3 && ${lines[0]} == schema=1 && ${lines[1]} == "module=$module" && ${lines[2]} =~ ^verified_at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 20
}
mi_state_invalidate() {
    local dir=$1 module=$2 file
    mi_valid_module "$module" && mi_private_dir "$dir" || return 1
    file=$dir/$module.verified
    mi_safe_path "$file" || return 1
    if [[ -e $file ]]; then mi_private_file "$file" && rm -- "$file" || return 1; fi
}
