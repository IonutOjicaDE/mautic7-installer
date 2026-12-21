#!/bin/bash
[[ ${MI_CONFIG_LOADED:-} == 1 ]] && return 0
MI_CONFIG_LOADED=1
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh" || return 1
declare -A MI_CONFIG=()
# Literal KEY=value; no quotes, expansions, inline comments or executable content.
mi_config_load() {
    local file=$1 line key value number=0
    mi_private_file "$file" || { mi_error 'Configuration must be a root-owned private file'; return 1; }
    # Bash read silently discards NUL bytes; reject them before parsing.
    cmp -s -- "$file" <(LC_ALL=C tr -d '\000' < "$file") || return 1
    MI_CONFIG=()
    while IFS= read -r line || [[ -n $line ]]; do
        number=$((number+1))
        [[ -z $line || $line =~ ^[[:blank:]]*# || $line =~ ^[[:blank:]]*$ ]] && continue
        if [[ ! $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ || $line =~ [[:cntrl:]] ]]; then mi_error "Invalid config syntax at line $number"; return 1; fi
        # Split at the first equals sign without evaluating the value.
        key=${line%%=*}; value=${line#*=}
        case $key in
            INSTANCE_ID|DOMAIN|TIMEZONE|PHP_VERSION|MAUTIC_VERSION|ARTIFACT_URL|ARTIFACT_SHA256|TLS_MODE|ENABLE_SES|ENABLE_SNS|ENABLE_ADMINER|SEND_PASSWORD_EMAIL|SEND_PHP_UPDATE_EMAIL|EMAIL_RECIPIENT|SES_REGION|SES_RATE_LIMIT|SSH_PORT|BACKUP_TARGET|SSH_KEY_ACCESS_CONFIRMED|SURY_KEYRING_SHA256|COMPOSER_VERSION|COMPOSER_SHA256|MAUTIC_ADMIN_USERNAME|MAUTIC_ADMIN_EMAIL|ACME_EMAIL|SMTP_HOST|SMTP_PORT|SMTP_SECURITY|SMTP_FROM) ;;
            *) mi_error "Unknown configuration key at line $number"; return 1;;
        esac
        [[ ! ${MI_CONFIG[$key]+present} ]] || { mi_error "Duplicate configuration key: $key"; return 1; }
        MI_CONFIG[$key]=$value
    done < "$file"
    : "${MI_CONFIG[PHP_VERSION]=8.5}" "${MI_CONFIG[TIMEZONE]=UTC}" "${MI_CONFIG[TLS_MODE]=production}"
    : "${MI_CONFIG[ENABLE_SES]=no}" "${MI_CONFIG[ENABLE_SNS]=no}" "${MI_CONFIG[ENABLE_ADMINER]=no}" "${MI_CONFIG[SEND_PASSWORD_EMAIL]=no}"
    : "${MI_CONFIG[SEND_PHP_UPDATE_EMAIL]=no}"
    : "${MI_CONFIG[SMTP_PORT]=587}" "${MI_CONFIG[SMTP_SECURITY]=starttls}"
    : "${MI_CONFIG[MAUTIC_ADMIN_USERNAME]=admin}"
    : "${MI_CONFIG[SES_RATE_LIMIT]=12}" "${MI_CONFIG[SSH_PORT]=22}" "${MI_CONFIG[SSH_KEY_ACCESS_CONFIRMED]=no}"
}
mi_config_validate() {
    local instance=$1 key label domain port rate tz
    mi_valid_instance "$instance" && [[ ${MI_CONFIG[INSTANCE_ID]:-} == "$instance" ]] || { mi_error 'Invalid or mismatched INSTANCE_ID'; return 1; }
    domain=${MI_CONFIG[DOMAIN]:-}
    [[ ${#domain} -le 253 && $domain =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || { mi_error 'Invalid DOMAIN'; return 1; }
    local -a labels=()
    IFS=. read -r -a labels <<< "$domain"
    for label in "${labels[@]}"; do [[ ${#label} -le 63 && $label =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || { mi_error 'Invalid DNS label'; return 1; }; done
    [[ ${MI_CONFIG[PHP_VERSION]} =~ ^8\.[45]$ ]] || { mi_error 'Invalid PHP_VERSION'; return 1; }
    [[ ${MI_CONFIG[MAUTIC_VERSION]:-} =~ ^7\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.-]+)?$ ]] || { mi_error 'Invalid MAUTIC_VERSION'; return 1; }
    [[ ${MI_CONFIG[ARTIFACT_URL]:-} =~ ^https://[a-zA-Z0-9.-]+/[a-zA-Z0-9._~+/-]+$ && ${MI_CONFIG[ARTIFACT_SHA256]:-} =~ ^[a-fA-F0-9]{64}$ ]] || { mi_error 'Invalid artifact URL or SHA-256'; return 1; }
    [[ ${MI_CONFIG[TLS_MODE]} =~ ^(production|staging|disabled)$ ]] || { mi_error 'Invalid TLS_MODE'; return 1; }
    for key in ENABLE_SES ENABLE_SNS ENABLE_ADMINER SEND_PASSWORD_EMAIL SEND_PHP_UPDATE_EMAIL SSH_KEY_ACCESS_CONFIRMED; do
        [[ ${MI_CONFIG[$key]} =~ ^(yes|no)$ ]] || { mi_error "Invalid boolean: $key"; return 1; }
    done
    [[ -z ${MI_CONFIG[SURY_KEYRING_SHA256]:-} || ${MI_CONFIG[SURY_KEYRING_SHA256]} =~ ^[a-fA-F0-9]{64}$ ]] || { mi_error 'Invalid SURY_KEYRING_SHA256'; return 1; }
    [[ ${MI_CONFIG[MAUTIC_ADMIN_USERNAME]} =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$ ]] || { mi_error 'Invalid MAUTIC_ADMIN_USERNAME'; return 1; }
    if [[ -n ${MI_CONFIG[COMPOSER_VERSION]:-} || -n ${MI_CONFIG[COMPOSER_SHA256]:-} ]]; then
        [[ ${MI_CONFIG[COMPOSER_VERSION]:-} =~ ^2\.[0-9]+\.[0-9]+$ && ${MI_CONFIG[COMPOSER_SHA256]:-} =~ ^[a-fA-F0-9]{64}$ && ! ${MI_CONFIG[COMPOSER_SHA256]} =~ ^0{64}$ ]] || { mi_error 'Invalid Composer version/checksum pair'; return 1; }
    fi
    for key in MAUTIC_ADMIN_EMAIL ACME_EMAIL; do
        [[ -z ${MI_CONFIG[$key]:-} || ( ${#MI_CONFIG[$key]} -le 254 && ${MI_CONFIG[$key]} =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ) ]] || { mi_error "Invalid $key"; return 1; }
    done
    tz=${MI_CONFIG[TIMEZONE]}
    [[ $tz =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ && -f /usr/share/zoneinfo/$tz ]] || { mi_error 'Invalid TIMEZONE'; return 1; }
    port=${MI_CONFIG[SSH_PORT]}; rate=${MI_CONFIG[SES_RATE_LIMIT]}
    [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || { mi_error 'Invalid SSH_PORT'; return 1; }
    [[ $rate =~ ^[1-9][0-9]?$ ]] && (( rate <= 14 )) || { mi_error 'Invalid SES_RATE_LIMIT'; return 1; }
    [[ ${MI_CONFIG[BACKUP_TARGET]:-local} == local ]] || { mi_error 'Only local BACKUP_TARGET is currently defined'; return 1; }
    if [[ ${MI_CONFIG[ENABLE_SES]} == yes ]]; then
        [[ ${MI_CONFIG[SES_REGION]:-} =~ ^[a-z]{2}(-[a-z0-9]+)+-[0-9]+$ ]] || { mi_error 'SES_REGION required'; return 1; }
    fi
    if [[ ${MI_CONFIG[ENABLE_SNS]} == yes && ${MI_CONFIG[ENABLE_SES]} != yes ]]; then mi_error 'SNS requires SES'; return 1; fi
    if [[ ${MI_CONFIG[SEND_PHP_UPDATE_EMAIL]} == yes ]]; then
        [[ ${MI_CONFIG[ENABLE_SES]} == yes && -n ${MI_CONFIG[MAUTIC_ADMIN_EMAIL]:-} ]] || { mi_error 'PHP update email requires SES and sender email'; return 1; }
    fi
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes || ${MI_CONFIG[SEND_PHP_UPDATE_EMAIL]} == yes ]]; then
        [[ ${MI_CONFIG[EMAIL_RECIPIENT]:-} =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]] || { mi_error 'Valid EMAIL_RECIPIENT required'; return 1; }
    fi
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then
        [[ ${MI_CONFIG[SMTP_HOST]:-} =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && ${#MI_CONFIG[SMTP_HOST]} -le 253 ]] || { mi_error 'Valid SMTP_HOST required'; return 1; }
        [[ ${MI_CONFIG[SMTP_PORT]} =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#${MI_CONFIG[SMTP_PORT]} <= 65535 )) || { mi_error 'Invalid SMTP_PORT'; return 1; }
        [[ ${MI_CONFIG[SMTP_SECURITY]} =~ ^(starttls|tls)$ ]] || { mi_error 'SMTP_SECURITY must be starttls or tls'; return 1; }
        [[ ${MI_CONFIG[SMTP_FROM]:-} =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ && ${#MI_CONFIG[SMTP_FROM]} -le 254 ]] || { mi_error 'Valid SMTP_FROM required'; return 1; }
    fi
}
