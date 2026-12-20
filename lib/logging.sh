#!/bin/bash
[[ ${MI_LOGGING_LOADED:-} == 1 ]] && return 0
MI_LOGGING_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
# Log only deliberately selected messages, never raw command output or arguments.
declare -a MI_REDACTIONS=()
MI_LOG_FILE=
mi_log_register_secret() {
    [[ -n $1 ]] || return 1
    MI_REDACTIONS+=("$1")
}
mi_log_init() {
    local file=$1 dir
    dir=$(dirname -- "$file") || return 1
    mi_ensure_private_dir "$dir" && mi_safe_path "$file" || return 1
    if [[ ! -e $file ]]; then (umask 077; set -o noclobber; : > "$file") || return 1; fi
    mi_private_file "$file" || return 1
    MI_LOG_FILE=$file
}
mi_log() {
    local level=$1 message=$2 secret line
    [[ $level =~ ^(INFO|WARN|ERROR)$ ]] || return 1
    for secret in "${MI_REDACTIONS[@]}"; do message=${message//"$secret"/[REDACTED]}; done
    message=${message//$'\n'/\\n}; message=${message//$'\r'/\\r}
    # Strip remaining terminal control characters (except tab).
    message=$(printf '%s' "$message" | LC_ALL=C tr -d '\000-\010\013-\037\177') || return 1
    line="$(date -u +'%Y-%m-%dT%H:%M:%SZ') [$level] $message"
    printf '%s\n' "$line" >&2
    if [[ -n $MI_LOG_FILE ]]; then
        mi_private_file "$MI_LOG_FILE" || return 1
        printf '%s\n' "$line" >> "$MI_LOG_FILE" || return 1
    fi
}
