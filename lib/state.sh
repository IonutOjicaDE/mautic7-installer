#!/bin/bash
[[ ${MI_STATE_LOADED:-} == 1 ]] && return 0
MI_STATE_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
# Markers are evidence of a past verification, never a substitute for live checks.
mi_state_init() { mi_ensure_private_dir "$1"; }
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
