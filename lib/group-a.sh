#!/bin/bash
# Shared read-only checks for group A; no provisioning on import.
# Caller: the module dispatcher, which has already loaded/validated MI_CONFIG.

mi_a_preflight() {
    local os_id= os_version= key value arch init mem free path route4 route6 sockets
    local state recv send local_addr peer owners port expected rest found
    mi_require_root && mi_require_commands apt-get dpkg systemctl ip ss awk df cat || return 1
    [[ -r /etc/os-release ]] || { mi_error 'Cannot read OS release'; return 1; }
    while IFS='=' read -r key value; do
        # Do not execute OS release data. Debian uses simple quoted/unquoted values.
        value=${value#\"}; value=${value%\"}
        case $key in ID) os_id=$value;; VERSION_ID) os_version=$value;; esac
    done < /etc/os-release
    [[ $os_id == debian && $os_version == 13 ]] || { mi_error 'Debian 13 required'; return 1; }
    arch=$(dpkg --print-architecture) || return 1
    [[ $arch == amd64 || $arch == arm64 ]] || { mi_error 'Unsupported CPU architecture'; return 1; }
    init=$(cat /proc/1/comm) || return 1
    [[ $init == systemd ]] && systemctl show --property=SystemState --value >/dev/null || { mi_error 'Running systemd required'; return 1; }
    mem=$(awk '$1 == "MemTotal:" {print $2; exit}' /proc/meminfo) || return 1
    [[ $mem =~ ^[0-9]+$ ]] && (( mem >= 1843200 )) || { mi_error 'At least 1800 MiB usable physical RAM required'; return 1; }
    # Check relevant existing filesystem ancestors; a separate /var/www mount is not missed.
    for path in / /etc /var /var/www /var/lib /var/log /var/backups; do
        [[ -d $path ]] || continue
        free=$(LC_ALL=C df -Pk -- "$path" | awk 'NR == 2 {print $4}') || return 1
        [[ $free =~ ^[0-9]+$ ]] || { mi_error "Cannot determine free space: $path"; return 1; }
        if [[ $path == /var || $path == /var/www || $path == /var/lib || $path == /var/backups ]]; then
            (( free >= 10485760 )) || { mi_error "At least 10 GiB free required: $path"; return 1; }
        else
            (( free >= 2097152 )) || { mi_error "At least 2 GiB free required: $path"; return 1; }
        fi
    done
    route4=$(ip -4 route show default) && route6=$(ip -6 route show default) || { mi_error 'Cannot inspect default routes'; return 1; }
    [[ -n $route4 || -n $route6 ]] || { mi_error 'No IPv4 or IPv6 default route'; return 1; }
    sockets=$(ss -H -ltnp) || { mi_error 'Cannot inspect listening TCP ports'; return 1; }
    while read -r state recv send local_addr peer owners; do
        [[ -n $state ]] || continue
        port=${local_addr##*:}
        case $port in 80|443) expected=nginx;; 3306) expected=mariadbd;; *) continue;; esac
        # A known service may be present after provisioning or on a shared host.
        # Reject unknown/missing ownership, even if another owner is expected.
        rest=$owners; found=no
        while [[ $rest =~ \(\"([^\"]+)\", ]]; do
            [[ ${BASH_REMATCH[1]} == "$expected" ]] || { mi_error "Conflicting TCP listener on port $port"; return 1; }
            found=yes; rest=${rest#*"${BASH_REMATCH[0]}"}
        done
        [[ $found == yes ]] || { mi_error "Unidentified TCP listener on port $port"; return 1; }
    done <<< "$sockets"
    return 0
}

# The config is parsed independently by every dispatcher; never persist another copy.
mi_a_config_ready() {
    local path
    mi_private_file "$MI_CONFIG_FILE" && mi_valid_instance "$MI_INSTANCE" || return 1
    [[ ${MI_CONFIG[INSTANCE_ID]:-} == "$MI_INSTANCE" ]] || return 1
    for path in "$MI_INSTANCE_DIR" "$MI_SECRETS_DIR" "$MI_STATE_DIR" "$MI_LOG_DIR"; do
        mi_safe_path "$path" || { mi_error 'Unsafe installer directory path'; return 1; }
        if [[ -e $path ]]; then mi_private_dir "$path" || { mi_error 'Existing installer directory is not private'; return 1; }; fi
    done
    return 0
}

mi_a_dns_name() {
    local host=$1 label
    local -a labels=()
    [[ ${#host} -le 253 && $host =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || return 1
    IFS=. read -r -a labels <<< "$host"
    for label in "${labels[@]}"; do
        [[ ${#label} -le 63 && $label =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
    done
}

mi_a_config_policy() {
    local url host path recipient localpart
    mi_config_validate "$MI_INSTANCE" && mi_a_config_ready || return 1
    url=${MI_CONFIG[ARTIFACT_URL]#https://}; host=${url%%/*}; path=/${url#*/}
    mi_a_dns_name "$host" || { mi_error 'Invalid artifact hostname'; return 1; }
    [[ $path != / && $path != *//* && $path != */ && $path/ != */./* && $path/ != */../* ]] || { mi_error 'Invalid artifact path'; return 1; }
    [[ ! ${MI_CONFIG[ARTIFACT_SHA256]} =~ ^0{64}$ ]] || { mi_error 'Placeholder artifact checksum rejected'; return 1; }
    case ${MI_CONFIG[SSH_PORT]} in 80|443|3306) mi_error 'SSH port conflicts with a reserved service port'; return 1;; esac
    [[ ${MI_CONFIG[BACKUP_TARGET]-local} == local ]] || { mi_error 'Unsupported or empty BACKUP_TARGET'; return 1; }
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then
        recipient=${MI_CONFIG[EMAIL_RECIPIENT]}; localpart=${recipient%@*}
        mi_a_dns_name "${recipient#*@}" && [[ ${#recipient} -le 254 && ${#localpart} -le 64 && $localpart != .* && $localpart != *. && $localpart != *..* ]] || { mi_error 'Invalid credential email recipient'; return 1; }
    fi
    # Artifact authenticity, DNS reachability, SMTP credentials and plugin compatibility
    # are verified in their respective later modules, not inferred from syntax.
    return 0
}

# Only these locally generated credentials belong to group A. No SSH/DB-root
# passwords, SES credentials, or Mautic-generated internal keys are fabricated.
mi_a_secrets_status() {
    local name value missing=no
    mi_a_config_ready || return 20
    for name in DB_PASSWORD MAUTIC_ADMIN_PASSWORD; do
        if [[ ! -e $MI_SECRETS_DIR/$name && ! -L $MI_SECRETS_DIR/$name ]]; then missing=yes; continue; fi
        value=$(mi_secret_get "$MI_SECRETS_DIR" "$name") || { mi_error "Unsafe or unreadable secret: $name"; return 20; }
        [[ $value =~ ^[a-f0-9]{64}$ ]] || { mi_error "Secret does not match generated format: $name"; return 20; }
    done
    [[ $missing == no ]] || return 10
    return 0
}

# Missing credentials can be generated during a first or interrupted initial run.
# Once the module (or a dependent deployment stage) has been verified, recover
# from the protected backup instead of silently creating different credentials.
mi_a_allow_initial_secret_creation() {
    local id rc
    for id in a40 c30 c40 c70; do
        mi_state_status "$MI_STATE_DIR" "$id"; rc=$?
        [[ $rc == 10 ]] || { mi_error 'Existing or invalid installation state: restore missing credentials'; return 1; }
    done
    [[ ! -e $MI_APP_DIR && ! -L $MI_APP_DIR ]] || { mi_error 'Existing application path: restore missing credentials'; return 1; }
    return 0
}
