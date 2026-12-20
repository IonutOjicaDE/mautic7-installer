#!/bin/bash
# Group F: final checks, narrowly scoped cleanup, fail-closed public activation.
source "$MI_LIB_DIR/group-e.sh" || return 1

mi_f_paths() {
    mi_e_paths || return 1
    mi_e_services
    MI_F_SUMMARY=$MI_STATE_DIR/f40-summary.txt
    MI_F_MAIL_INTENT=$MI_STATE_DIR/f40-email-intent
    MI_F_MAIL_RECEIPT=$MI_STATE_DIR/f40-email-receipt
    MI_F_MAIL_CERT=$MI_INSTANCE_DIR/recipient-cert.pem
    MI_F_MAIL_BRIDGE=$MI_LIB_DIR/group-f-email.php
    MI_F_MAIL_PAYLOAD=$MI_LIB_DIR/group-f-payload.py
    MI_F_LIVE_TEXT="schema=1 instance=$MI_INSTANCE live=yes"
}
mi_f_security_verify() {
    local rc
    [[ ${MI_CONFIG[TLS_MODE]} == production ]] || { mi_error 'Public release requires production TLS'; return 20; }
    mi_b_ssh_confirmed && mi_b_ufw_verify && mi_c_permissions_verify && \
       mi_d_queue_verify && mi_d_plugins_verify && mi_e_monitor_verify && \
       mi_e_unattended_verify || return 20
    mi_c_tls_verify || return 20
    if [[ ${MI_CONFIG[ENABLE_SES]} == yes ]]; then
        mi_d_ses_verify && mi_d_rate_verify || return 20
    fi
    if [[ ${MI_CONFIG[ENABLE_SNS]} == yes ]]; then
        mi_d_sns_verify || return 20
    fi
    mi_safe_path "$MI_C_CONTROL/live" || return 20
    mi_c_control_status || return 20
    # Public activation is F40's responsibility, not this check.
    return 0
}
mi_f_security_check() { mi_require_commands stat systemctl curl nginx openssl && mi_f_security_verify; }
mi_f_security_apply() { mi_f_security_verify; }

mi_f_latest_backup() {
    local dir=$MI_BACKUP_DIR sub latest= stamp
    mi_private_dir "$dir" || return 20
    shopt -s nullglob
    local -a candidates=("$dir"/*)
    shopt -u nullglob
    for sub in "${candidates[@]}"; do
        [[ -d $sub && ! -L $sub ]] || return 20
        stamp=${sub##*/}
        [[ $stamp =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]+$ ]] || return 20
        [[ -z $latest || $stamp > ${latest##*/} ]] && latest=$sub
    done
    [[ -n $latest ]] || return 10
    [[ $(stat -c '%u:%a' -- "$latest") == 0:700 ]] || return 20
    local file
    for file in SHA256SUMS database.sql application.tar.gz; do
        [[ -f $latest/$file && ! -L $latest/$file && $(stat -c '%u:%a:%h' -- "$latest/$file") == 0:600:1 ]] || return 20
    done
    (cd -- "$latest" && sha256sum -c --status SHA256SUMS && tar -tzf application.tar.gz >/dev/null) || return 20
}
mi_f_health_verify() {
    local rc
    mi_f_security_verify || return 20
    mi_c_install_verify && mi_c_login_probe && \
      /bin/bash "$MI_E_HEALTH_TOOL" "$MI_INSTANCE" >/dev/null && \
      mi_c_php "$MI_APP_DIR/bin/console" doctrine:migrations:up-to-date --env=prod --no-debug --no-interaction >/dev/null 2>&1 || return 20
    mi_f_latest_backup; rc=$?
    return "$rc"
}
mi_f_health_check() {
    mi_f_security_verify && mi_require_commands sha256sum tar mariadb-dump && mi_c_allow_missing mi_f_health_verify
}
mi_f_health_apply() {
    local rc
    mi_f_latest_backup; rc=$?
    case $rc in
        0) :;;
        10) /bin/bash "$MI_E_BACKUP_TOOL" "$MI_INSTANCE" >/dev/null || return 1;;
        *) return 1;;
    esac
    mi_f_health_verify
}

# Remove only abandoned atomic staging files in a private installer state dir.
# Never traverse directories or remove downloads, backups, logs, or queue files.
mi_f_cleanup_status() {
    local file
    mi_private_dir "$MI_STATE_DIR" || return 20
    shopt -s nullglob
    local -a files=("$MI_STATE_DIR"/.tmp.*)
    shopt -u nullglob
    for file in "${files[@]}"; do
        [[ ! -L $file && -f $file && $(stat -c '%u:%a:%h' -- "$file") == 0:600:1 ]] || return 20
    done
    (( ${#files[@]} == 0 )) && return 0
    return 10
}
mi_f_cleanup_check() { mi_f_health_verify && mi_c_allow_missing mi_f_cleanup_status; }
mi_f_cleanup_apply() {
    local rc file
    mi_f_cleanup_status; rc=$?
    case $rc in 0) return 0;; 10);; *) return 1;; esac
    shopt -s nullglob
    local -a files=("$MI_STATE_DIR"/.tmp.*)
    shopt -u nullglob
    for file in "${files[@]}"; do
        [[ ! -L $file && -f $file && $(stat -c '%u:%a:%h' -- "$file") == 0:600:1 ]] || return 1
        rm -- "$file" || return 1
    done
    mi_f_cleanup_status
}
mi_f_cleanup_verify() { mi_f_health_verify && mi_f_cleanup_status; }

mi_f_mail_policy() {
    [[ ${MI_CONFIG[ENABLE_SES]} == yes ]] || { mi_error 'Credential email requires ENABLE_SES=yes'; return 1; }
    mi_require_commands openssl python3 base64 || return 1
    mi_private_file "$MI_F_MAIL_CERT" || { mi_error 'A root-owned 0600 recipient S/MIME certificate is required'; return 1; }
    openssl x509 -in "$MI_F_MAIL_CERT" -noout >/dev/null 2>&1 || return 1
    # Require explicit email identity in the recipient certificate, exact case-insensitive match.
    local recipient=${MI_CONFIG[EMAIL_RECIPIENT],,} names
    names=$(openssl x509 -in "$MI_F_MAIL_CERT" -noout -email 2>/dev/null) || return 1
    grep -Fxiq -- "$recipient" <<< "$names" || { mi_error 'Recipient certificate email mismatch'; return 1; }
    openssl x509 -in "$MI_F_MAIL_CERT" -checkend 604800 -noout >/dev/null 2>&1 || { mi_error 'Recipient certificate expires in less than seven days'; return 1; }
    [[ -f $MI_F_MAIL_BRIDGE && -f $MI_F_MAIL_PAYLOAD ]] || return 1
    mi_secret_get "$MI_SECRETS_DIR" SES_ACCESS_KEY_ID >/dev/null && \
      mi_secret_get "$MI_SECRETS_DIR" SES_SECRET_ACCESS_KEY >/dev/null && \
      mi_secret_get "$MI_SECRETS_DIR" DB_PASSWORD >/dev/null && \
      mi_secret_get "$MI_SECRETS_DIR" MAUTIC_ADMIN_PASSWORD >/dev/null || return 1
    [[ -n ${MI_CONFIG[MAUTIC_ADMIN_EMAIL]:-} ]] || return 1
}
mi_f_email_expected() {
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then
        local fingerprint
        fingerprint=$(openssl x509 -in "$MI_F_MAIL_CERT" -noout -fingerprint -sha256 2>/dev/null) || return 1
        printf 'schema=1 email=yes recipient=%s cert=%s' "${MI_CONFIG[EMAIL_RECIPIENT]}" "$fingerprint"
    else
        printf 'schema=1 email=no'
    fi
}
mi_f_email_status() {
    local expected rc
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then mi_f_mail_policy || return 20; fi
    expected=$(mi_f_email_expected) || return 20
    mi_c_record_status f40-email-intent "$expected"; rc=$?
    case $rc in
        10) [[ ! -e $MI_F_MAIL_RECEIPT ]] && return 10; return 20;;
        0) ;;
        *) return 20;;
    esac
    mi_c_record_status f40-email-receipt "$expected"; rc=$?
    # Intent without receipt is intentionally not retried; email delivery is ambiguous.
    [[ $rc == 0 ]] || { mi_error 'Email result ambiguous; manual reconciliation required'; return 20; }
}
mi_f_email_send() (
    set +x
    umask 077
    local temp access secret dbpass adminpass encoded
    temp=$(mktemp -- "$MI_STATE_DIR/.f40-cms.XXXXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    dbpass=$(mi_secret_get "$MI_SECRETS_DIR" DB_PASSWORD) || return 1
    adminpass=$(mi_secret_get "$MI_SECRETS_DIR" MAUTIC_ADMIN_PASSWORD) || return 1
    # Encrypt before storing. The private key NEVER resides on the VPS.
    printf 'Mautic URL: %s\nMautic username: %s\nMautic password: %s\nDatabase: %s\nDatabase user: %s\nDatabase password: %s\n' \
      "$MI_C_URL" "${MI_CONFIG[MAUTIC_ADMIN_USERNAME]}" "$adminpass" "$MI_C_DB" "$MI_C_USER" "$dbpass" | \
      openssl cms -encrypt -binary -aes-256-cbc -outform DER -out "$temp" "$MI_F_MAIL_CERT" || return 1
    unset dbpass adminpass
    access=$(mi_secret_get "$MI_SECRETS_DIR" SES_ACCESS_KEY_ID) || return 1
    secret=$(mi_secret_get "$MI_SECRETS_DIR" SES_SECRET_ACCESS_KEY) || return 1
    encoded=$(base64 -w0 -- "$temp") || return 1
    # Exact five-line protocol; Python serializes JSON without interpolation/eval.
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' \
        "$access" "$secret" "${MI_CONFIG[SES_REGION]}" \
        "${MI_CONFIG[MAUTIC_ADMIN_EMAIL]}" "${MI_CONFIG[EMAIL_RECIPIENT]}" \
        "$MI_INSTANCE" "$encoded" | \
        python3 "$MI_F_MAIL_PAYLOAD" | mi_c_php "$MI_F_MAIL_BRIDGE" "$MI_APP_DIR" >/dev/null
)
mi_f_email_apply() {
    local rc expected
    mi_f_email_status; rc=$?
    case $rc in 0) return 0;; 10);; *) return 1;; esac
    expected=$(mi_f_email_expected) || return 1
    mi_c_record f40-email-intent "$expected" || return 1
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then
        mi_f_email_send || { mi_error 'Credential delivery failed or outcome is ambiguous; no automatic retry'; return 1; }
    fi
    mi_c_record f40-email-receipt "$expected"
}
mi_f_summary_text() {
    cat <<EOF
Mautic 7 installation summary
Instance: $MI_INSTANCE
URL: $MI_C_URL
Version: ${MI_CONFIG[MAUTIC_VERSION]}
PHP: ${MI_CONFIG[PHP_VERSION]}
Email queue: filesystem
SES: ${MI_CONFIG[ENABLE_SES]} (rate ${MI_CONFIG[SES_RATE_LIMIT]}/s)
SNS: ${MI_CONFIG[ENABLE_SNS]}
Credential email: ${MI_CONFIG[SEND_PASSWORD_EMAIL]} (encrypted S/MIME when enabled)
Workers: email, hit (systemd)
Timers: segments, campaigns-update, campaigns-trigger, backup, health
Backups: $MI_BACKUP_DIR
Application: $MI_APP_DIR
No credentials or AWS secrets are included in this report.
EOF
}
mi_f_summary_verify() {
    local text rc
    mi_f_cleanup_verify || return 20
    mi_f_email_status; rc=$?
    [[ $rc == 0 ]] || return "$rc"
    text=$(mi_f_summary_text) || return 20
    mi_c_record_status f40-summary.txt "$text"; rc=$?
    [[ $rc == 0 ]] || return "$rc"
    mi_b_managed_status "$MI_C_CONTROL/live" "$MI_F_LIVE_TEXT"
}
mi_f_summary_check() {
    mi_f_cleanup_verify || return 1
    if [[ ${MI_CONFIG[SEND_PASSWORD_EMAIL]} == yes ]]; then mi_f_mail_policy || return 1; fi
    mi_c_allow_missing mi_f_summary_verify
}
mi_f_summary_apply() {
    local text
    mi_f_cleanup_verify || return 1
    mi_f_email_apply || return 1
    text=$(mi_f_summary_text) || return 1
    mi_c_record f40-summary.txt "$text" || return 1
    # Last irreversible step: enable public access only after all F checks.
    mi_b_write_managed "$MI_C_CONTROL/live" "$MI_F_LIVE_TEXT" || return 1
    mi_f_summary_verify
}
