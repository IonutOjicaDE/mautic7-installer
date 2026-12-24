#!/bin/bash
[[ ${MI_SECRETS_LOADED:-} == 1 ]] && return 0
MI_SECRETS_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
mi_valid_secret_name() { [[ $1 =~ ^[A-Z][A-Z0-9_]{0,63}$ ]]; }
mi_ses_inputs_present() {
    mi_secret_get "$1" SES_ACCESS_KEY_ID >/dev/null && mi_secret_get "$1" SES_SECRET_ACCESS_KEY >/dev/null
}
mi_sns_input_present() { mi_secret_get "$1" SNS_TOPIC_ARN >/dev/null; }
# Secrets are single-line literal values. Never log the returned value.
mi_secret_get() {
    set +x
    local dir=$1 name=$2 file
    local -a lines=()
    mi_valid_secret_name "$name" && mi_private_dir "$dir" || return 1
    file=$dir/$name
    mi_private_file "$file" && cmp -s -- "$file" <(LC_ALL=C tr -d '\000' < "$file") && mapfile -t lines < "$file" || return 1
    [[ ${#lines[@]} == 1 && -n ${lines[0]} && ! ${lines[0]} =~ [[:cntrl:]] ]] || return 1
    printf '%s\n' "${lines[0]}"
}
# Read one secret from stdin. Atomic no-replace creation; existing values are preserved.
mi_secret_create() {
    set +x
    local dir=$1 name=$2 file tmp
    local -a lines=()
    mi_valid_secret_name "$name" && mi_ensure_private_dir "$dir" || return 1
    file=$dir/$name
    mi_safe_path "$file" || return 1
    if [[ -e $file ]]; then mi_secret_get "$dir" "$name" >/dev/null; return $?; fi
    tmp=$(mktemp -- "$dir/.secret.XXXXXXXX") || return 1
    if ! chmod 600 -- "$tmp" || ! cat > "$tmp" || ! cmp -s -- "$tmp" <(LC_ALL=C tr -d '\000' < "$tmp") || ! mapfile -t lines < "$tmp"; then
        rm -f -- "$tmp"; return 1
    fi
    if [[ ${#lines[@]} != 1 || -z ${lines[0]} || ${lines[0]} =~ [[:cntrl:]] || ${#lines[0]} -gt 4096 ]]; then
        rm -f -- "$tmp"; return 1
    fi
    if ! printf '%s\n' "${lines[0]}" > "$tmp"; then rm -f -- "$tmp"; return 1; fi
    # Link cannot overwrite an existing secret. Remove the staging link immediately.
    if ! ln -T -- "$tmp" "$file"; then rm -f -- "$tmp"; return 1; fi
    rm -- "$tmp" || return 1
    mi_secret_get "$dir" "$name" >/dev/null
}
mi_secret_generate() {
    set +x
    local dir=$1 name=$2 bytes=${3:-32} value
    mi_valid_secret_name "$name" && [[ $bytes =~ ^[0-9]{2,3}$ ]] && (( 10#$bytes >= 24 && 10#$bytes <= 128 )) || return 1
    mi_ensure_private_dir "$dir" && mi_safe_path "$dir/$name" || return 1
    if [[ -e $dir/$name ]]; then mi_secret_get "$dir" "$name" >/dev/null; return $?; fi
    value=$(openssl rand -hex "$((10#$bytes))") || return 1
    [[ ${#value} == $((2 * 10#$bytes)) && $value =~ ^[a-f0-9]+$ ]] || return 1
    mi_secret_create "$dir" "$name" <<< "$value"
}
