#!/bin/bash
# Host-wide PHP update review and explicitly approved installation.
set +x
set -euo pipefail
umask 077
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$BASE/lib/module.sh"
source "$BASE/lib/group-c.sh"
source "$BASE/lib/php-update-policy.sh"
mi_require_root
state=/var/lib/mautic-installer/_host/php-updates
mode=${1:---check}
case $mode in
    --check|--monitor|--verify) [[ $# -le 1 ]] || exit 2;;
    --approve) [[ $# == 2 && $2 =~ ^[a-f0-9]{64}$ ]] || { echo 'Usage: php-update.sh --approve SHA256' >&2; exit 2; };;
    --configure-sender|--verify-sender) [[ $# == 2 ]] && mi_valid_instance "$2" || exit 2;;
    *) echo 'Usage: php-update.sh --check | --monitor | --approve SHA256 | --verify' >&2; exit 2;;
esac
if [[ $mode == --verify-sender ]]; then
    [[ -e $state ]] || exit 10
    mi_private_dir "$state" || exit 20
else
    mi_require_commands apt-get apt-cache dpkg dpkg-query sha256sum flock systemctl runuser curl python3
    mi_lock_acquire
    trap 'mi_lock_release' EXIT
    mi_ensure_private_dir "$state"
fi

load_sender() {
    local instance=$1
    mi_valid_instance "$instance" || return 1
    mi_config_load "/etc/mautic-installer/instances/$instance/backup-install.conf" || return 1
    [[ ${MI_CONFIG[SEND_PHP_UPDATE_EMAIL]:-no} == yes && ${MI_CONFIG[ENABLE_SES]:-no} == yes ]] || return 1
    [[ ${MI_CONFIG[EMAIL_RECIPIENT]:-} =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ &&
       ${MI_CONFIG[MAUTIC_ADMIN_EMAIL]:-} =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ &&
       ${MI_CONFIG[SES_REGION]:-} =~ ^[a-z]{2}(-[a-z0-9]+)+-[0-9]+$ &&
       ${MI_CONFIG[PHP_VERSION]:-} =~ ^8\.[45]$ ]]
}
sender_id() {
    mi_private_file "$state/sender" && cat -- "$state/sender"
}
if [[ $mode == --configure-sender || $mode == --verify-sender ]]; then
    requested=$2
    load_sender "$requested" || { echo 'PHP update email requires an instance backup snapshot with SES and recipient configured' >&2; exit 1; }
    recipient=${MI_CONFIG[EMAIL_RECIPIENT]}
    if [[ -e $state/sender || -L $state/sender ]]; then
        existing=$(sender_id) && load_sender "$existing" || exit 1
        [[ ${MI_CONFIG[EMAIL_RECIPIENT]} == "$recipient" ]] || { echo 'Conflicting PHP update recipients on this VPS; review host sender configuration' >&2; exit 1; }
    elif [[ $mode == --configure-sender ]]; then
        printf '%s\n' "$requested" | mi_atomic_write "$state/sender"
    else
        exit 10
    fi
    exit 0
fi

verify_update() {
    local fingerprint=$1 item actual version snapshot instance digest account MI_INSTANCE MI_APP_DIR
    local -A changed_versions=()
    mi_b_dpkg_clean || return 1
    mi_private_file "$state/approved-packages" || return 1
    actual=$(sha256sum "$state/approved-packages"); actual=${actual%% *}
    [[ $actual == "$fingerprint" ]] || return 1
    while IFS= read -r item; do
        [[ $item =~ ^php8\.[45]-[a-z0-9-]+=[0-9][A-Za-z0-9.+:~_-]*$ ]] || return 1
        version=${item%%-*}; changed_versions[${version#php}]=1
        actual=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "${item%%=*}") || return 1
        [[ $actual == "installed ${item#*=}" ]] || { echo 'Installed version mismatch' >&2; return 1; }
    done < "$state/approved-packages"
    for version in "${!versions[@]}"; do
        "/usr/bin/php$version" -r 'foreach (["pdo_mysql","mbstring","xml","curl","gd","zip","intl","bcmath","imap"] as $e) { if (!extension_loaded($e)) exit(1); }' || return 1
        "/usr/sbin/php-fpm$version" -t || return 1
        if [[ ${changed_versions[$version]:-} == 1 ]]; then
            systemctl restart "php$version-fpm.service" && systemctl is-active --quiet "php$version-fpm.service" || return 1
        fi
    done
    for snapshot in /etc/mautic-installer/instances/*/backup-install.conf; do
        [[ -e $snapshot ]] || continue
        instance=${snapshot%/backup-install.conf}; instance=${instance##*/}
        mi_valid_instance "$instance" && mi_private_file "$snapshot" && mi_config_load "$snapshot" || return 1
        version=${MI_CONFIG[PHP_VERSION]}
        MI_INSTANCE=$instance; MI_APP_DIR=/var/www/mautic/$instance
        mi_c_paths && mi_c_login_probe && /bin/bash "$BASE/lib/group-e-health.sh" "$instance" >/dev/null || return 1
        digest=$(printf '%s' "$instance" | sha256sum); account=m7${digest:0:24}
        runuser -u "$account" -- "/usr/bin/php$version" "/var/www/mautic/$instance/bin/console" list --env=prod --no-debug --no-interaction >/dev/null || return 1
    done
    printf 'verified %s\n' "$fingerprint" | mi_atomic_write "$state/last-approval"
}

# Only versions explicitly managed by installed Mautic instances are eligible.
declare -A versions=()
for snapshot in /etc/mautic-installer/instances/*/backup-install.conf; do
    [[ -e $snapshot ]] || continue
    mi_private_file "$snapshot" || exit 1
    version=$(sed -n 's/^PHP_VERSION=\(8\.[45]\)$/\1/p' "$snapshot")
    [[ $version =~ ^8\.[45]$ ]] || { echo 'Invalid PHP version in instance snapshot' >&2; exit 1; }
    versions[$version]=1
done
(( ${#versions[@]} )) || { echo 'No managed PHP versions found'; exit 0; }
if [[ $mode == --verify ]]; then
    mi_private_file "$state/last-approval" || exit 1
    read -r status fingerprint < "$state/last-approval"
    [[ $status == approved && $fingerprint =~ ^[a-f0-9]{64}$ ]] || exit 1
    verify_update "$fingerprint"
    exit $?
fi
if [[ ( $mode == --monitor || $mode == --approve ) && -e $state/last-approval ]]; then
    mi_private_file "$state/last-approval" || exit 1
    read -r status fingerprint < "$state/last-approval"
    [[ $status == verified && $fingerprint =~ ^[a-f0-9]{64}$ ]] || { echo 'Previous PHP update needs manual recovery; run --verify' >&2; exit 1; }
fi
mi_b_dpkg_clean
for version in "${!versions[@]}"; do
    MI_CONFIG[PHP_VERSION]=$version
    mi_b_sury_no_foreign_source && mi_b_sury_verify || { echo 'Managed Sury source or keyring failed verification' >&2; exit 1; }
done
apt_security=(-o Acquire::AllowInsecureRepositories=false -o Acquire::AllowDowngradeToInsecureRepositories=false -o APT::Get::AllowUnauthenticated=false)
apt-get "${apt_security[@]}" -o APT::Update::Error-Mode=any update >/dev/null
plan=$(mktemp -- "$state/.plan.XXXXXXXX")
trap 'rm -f -- "$plan"; mi_lock_release' EXIT
for version in "${!versions[@]}"; do
    MI_CONFIG[PHP_VERSION]=$version
    mi_b_php_list
    packages=("${MI_B_PHP_PACKAGES[@]}" "php$version-imap")
    for package in "${packages[@]}"; do
        installed=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$package" 2>/dev/null) || continue
        [[ $installed == 'installed '* ]] || continue
        installed=${installed#installed }
        mi_b_sury_candidate "$package" || exit 1
        candidate=$(LC_ALL=C apt-cache policy "$package" | awk '/^[[:space:]]*Candidate:/ {print $2; exit}')
        [[ $candidate =~ ^[0-9][A-Za-z0-9.+:~_-]*$ ]] || exit 1
        if dpkg --compare-versions "$candidate" gt "$installed"; then
            printf '%s=%s\n' "$package" "$candidate" >> "$plan"
        fi
    done
done
LC_ALL=C sort -u -o "$plan" "$plan"
if [[ ! -s $plan ]]; then
    echo 'No managed PHP updates available'
    [[ $mode != --approve ]] || exit 1
    exit 0
fi
fingerprint=$(sha256sum "$plan"); fingerprint=${fingerprint%% *}
cat -- "$plan"
printf 'Approval SHA256: %s\n' "$fingerprint"
if [[ $mode == --check ]]; then
    printf 'Approve with: sudo bash %q --approve %s\n' "$BASE/php-update.sh" "$fingerprint"
    exit 0
fi

if [[ $mode == --monitor ]]; then
    [[ -e $state/sender || -L $state/sender ]] || exit 0
    sender=$(sender_id) && load_sender "$sender" || exit 1
    intent=$state/notified-$fingerprint
    if [[ -e $intent || -L $intent ]]; then
        mi_private_file "$intent" || exit 1
        [[ $(cat -- "$intent") == accepted ]] || { echo 'Notification outcome ambiguous; review SES logs' >&2; exit 1; }
        echo 'Notification already attempted for this package set'
        exit 0
    fi
    digest=$(printf '%s' "$sender" | sha256sum); account=m7${digest:0:24}
    access=$(mi_secret_get "/etc/mautic-installer/instances/$sender/secrets" SES_ACCESS_KEY_ID)
    secret=$(mi_secret_get "/etc/mautic-installer/instances/$sender/secrets" SES_SECRET_ACCESS_KEY)
    # Persist intent before sending to avoid duplicates after an ambiguous SES response.
    printf 'intent\n' | mi_atomic_write "$intent"
    if ! {
        printf '%s\n' "$access" "$secret" "${MI_CONFIG[SES_REGION]}" "${MI_CONFIG[MAUTIC_ADMIN_EMAIL]}" "${MI_CONFIG[EMAIL_RECIPIENT]}"
        cat -- "$plan"
        printf 'Approval SHA256: %s\nApprove over SSH: sudo bash %q --approve %s\n' "$fingerprint" "$BASE/php-update.sh" "$fingerprint"
    } | python3 -B "$BASE/lib/php-update-payload.py" |
        runuser -u "$account" -- "/usr/bin/php${MI_CONFIG[PHP_VERSION]}" "$BASE/lib/php-update-mail.php" "/var/www/mautic/$sender" >/dev/null; then
        echo 'Notification outcome ambiguous; review SES logs before retrying' >&2
        exit 1
    fi
    printf 'accepted\n' | mi_atomic_write "$intent"
    exit 0
fi

[[ $mode == --approve && $2 == "$fingerprint" ]] || { echo 'Package set changed; review and approve again' >&2; exit 1; }
mapfile -t exact < "$plan"
# Reject dependency changes outside the approved package set.
simulation=$(LC_ALL=C apt-get "${apt_security[@]}" -s --no-remove --no-install-recommends --only-upgrade install "${exact[@]}") || exit 1
mi_php_validate_simulation "$simulation" "${exact[@]}" || exit 1
mi_b_dpkg_clean
cat -- "$plan" | mi_atomic_write "$state/approved-packages"
printf 'approved %s\n' "$fingerprint" | mi_atomic_write "$state/last-approval"
DEBIAN_FRONTEND=noninteractive apt-get "${apt_security[@]}" -y --no-remove --no-install-recommends --only-upgrade install "${exact[@]}"
verify_update "$fingerprint"
echo 'PHP update applied and verified'
