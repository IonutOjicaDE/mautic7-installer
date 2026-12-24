#!/bin/bash
# Shared primitives. Sourcing this file does not change shell options or the host.
[[ ${MI_COMMON_LOADED:-} == 1 ]] && return 0
MI_COMMON_LOADED=1
MI_LIB_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || return 1

mi_error() { printf 'ERROR: %s\n' "$1" >&2; return 1; }
mi_require_root() { [[ $EUID == 0 ]] || mi_error 'Root privileges required'; }
mi_require_commands() {
    local cmd
    for cmd in "$@"; do command -v "$cmd" >/dev/null || { mi_error "Missing command: $cmd"; return 1; }; done
}
mi_valid_instance() { [[ $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]]; }
mi_valid_module() { [[ $1 =~ ^[a-f][0-9]{2}$ ]]; }

# Only canonical absolute paths under root-controlled, non-writable ancestors.
mi_safe_path() {
    local path=$1 cursor=/ part metadata uid mode
    local -a parts=()
    [[ $path == /* && $path != / && $path != */ && $path != *//* ]] || return 1
    [[ $path =~ ^/[a-zA-Z0-9_./-]+$ ]] || return 1
    IFS=/ read -r -a parts <<< "${path#/}"
    for part in "${parts[@]}"; do
        [[ $part != . && $part != .. && -n $part ]] || return 1
        cursor=${cursor%/}/$part
        [[ ! -L $cursor ]] || return 1
        if [[ -e $cursor ]]; then
            metadata=$(stat -c '%u %a' -- "$cursor") || return 1
            read -r uid mode <<< "$metadata"
            [[ $uid == 0 && $mode =~ ^[0-7]{3,4}$ ]] || return 1
            (( (8#$mode & 0022) == 0 )) || return 1
            if [[ $cursor != "$path" ]]; then [[ -d $cursor ]] || return 1; fi
        fi
    done
}
mi_private_dir() {
    mi_safe_path "$1" && [[ -d $1 && $(stat -c '%a' -- "$1") == 700 ]]
}
mi_private_file() {
    mi_safe_path "$1" && [[ -f $1 && $(stat -c '%a:%h' -- "$1") == 600:1 ]] && mi_private_dir "$(dirname -- "$1")"
}
mi_request_lock_status() {
    local path=$1 gid=$2
    [[ $gid =~ ^[0-9]+$ && $gid != 0 ]] && mi_safe_path "$path" || return 20
    [[ -e $path ]] || return 10
    [[ -f $path && $(stat -c '%u:%g:%a:%h' -- "$path") == "0:$gid:640:1" ]] || return 20
}
# Create missing directories privately; never chmod or adopt an unsafe existing path.
mi_ensure_private_dir() {
    local dir=$1
    mi_require_root && mi_safe_path "$dir" || return 1
    if [[ ! -e $dir ]]; then (umask 077; mkdir -p -- "$dir") || return 1; fi
    mi_private_dir "$dir" || mi_error "Unsafe private directory: $dir"
}
# Atomic replacement of a private file, from stdin. Caller holds the installation lock.
mi_atomic_write() {
    local target=$1 dir tmp
    dir=$(dirname -- "$target") || return 1
    mi_private_dir "$dir" && mi_safe_path "$target" || return 1
    if [[ -e $target ]]; then mi_private_file "$target" || return 1; fi
    tmp=$(mktemp -- "$dir/.tmp.XXXXXXXX") || return 1
    if ! chmod 600 -- "$tmp" || ! cat > "$tmp" || ! mv -fT -- "$tmp" "$target"; then
        rm -f -- "$tmp"; return 1
    fi
}
# Production lock is host-wide, not instance-wide. Parent may export its open FD.
MI_LOCK_PATH=/run/mautic-installer/install.lock
MI_BACKUP_HOST_PATH=/var/backups/mautic
# Lock the catalog parent itself. A scheduled backup can open it read-only
# through the systemd sandbox, even immediately after reboot.
mi_backup_host_lock_acquire() {
    local mode=$1 fd=${MI_BACKUP_HOST_FD:-}
    mi_require_root && mi_require_commands flock || return 1
    mi_safe_path "$MI_BACKUP_HOST_PATH" && [[ -d $MI_BACKUP_HOST_PATH ]] || return 1
    if [[ -n $fd ]]; then
        [[ $mode == -x && $fd =~ ^[0-9]+$ && $fd -ge 10 &&
           /proc/$BASHPID/fd/$fd -ef $MI_BACKUP_HOST_PATH ]] || return 1
        flock -n -x "$fd"
        return $?
    fi
    exec {fd}<"$MI_BACKUP_HOST_PATH" || return 1
    if ! flock -n "$mode" "$fd"; then
        exec {fd}<&-
        mi_error 'Host backup coordination lock is busy'
        return 1
    fi
    export MI_BACKUP_HOST_FD=$fd
}

mi_lock_acquire() {
    local fd=${MI_LOCK_FD:-} dir
    mi_require_root && mi_require_commands flock stat || return 1
    dir=$(dirname -- "$MI_LOCK_PATH") || return 1
    mi_ensure_private_dir "$dir" && mi_safe_path "$MI_LOCK_PATH" || return 1
    if [[ -n $fd ]]; then
        [[ $fd =~ ^[0-9]+$ && $fd -ge 10 ]] || return 1
        mi_private_file "$MI_LOCK_PATH" || return 1
        [[ /proc/$BASHPID/fd/$fd -ef $MI_LOCK_PATH ]] || return 1
        flock -n -x "$fd" || { mi_error 'Installation lock is busy'; return 1; }
    else
        if [[ ! -e $MI_LOCK_PATH ]]; then (umask 077; set -o noclobber; : > "$MI_LOCK_PATH") 2>/dev/null || :; fi
        mi_private_file "$MI_LOCK_PATH" || return 1
        exec {fd}<>"$MI_LOCK_PATH" || return 1
        if ! flock -n -x "$fd"; then exec {fd}>&-; mi_error 'Installation lock is busy'; return 1; fi
        export MI_LOCK_FD=$fd
    fi
    if ! { [[ -d $MI_BACKUP_HOST_PATH ]] || mi_ensure_private_dir "$MI_BACKUP_HOST_PATH"; } ||
        ! mi_backup_host_lock_acquire -x; then
        mi_lock_release
        return 1
    fi
}
# Close only this process's descriptor; do not unlock an inherited open description.
mi_lock_release() {
    local fd=${MI_LOCK_FD:-} backup_fd=${MI_BACKUP_HOST_FD:-}
    [[ $fd =~ ^[0-9]+$ && $fd -ge 10 ]] || return 1
    if [[ $backup_fd =~ ^[0-9]+$ && $backup_fd -ge 10 &&
          /proc/$BASHPID/fd/$backup_fd -ef $MI_BACKUP_HOST_PATH ]]; then
        exec {backup_fd}<&-
    fi
    exec {fd}>&-
    unset MI_LOCK_FD MI_BACKUP_HOST_FD
}
