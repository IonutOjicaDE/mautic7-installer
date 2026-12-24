#!/bin/bash
# Host-level helpers. All writes require the dispatcher's host lock.
source "$MI_LIB_DIR/group-a.sh" || return 1
MI_B_HOST_DIR=/var/lib/mautic-installer/_host
MI_B_SURY_SOURCE=/etc/apt/sources.list.d/mautic-installer-php.sources
MI_B_SURY_PIN=/etc/apt/preferences.d/mautic-installer-php
MI_B_SURY_KEY=/usr/share/keyrings/debsuryorg-archive-keyring.gpg
MI_B_FPM_INI_NAME=99-mautic-installer.ini
MI_B_MANUAL_UPDATES=/etc/apt/apt.conf.d/99mautic-installer-manual-updates

mi_b_preflight() { mi_a_preflight && mi_a_config_policy; }
mi_b_pkg() {
    local status
    status=$(dpkg-query -W -f='${db:Status-Status}' -- "$1" 2>/dev/null) || return 10
    [[ $status == installed ]] || return 10
}
mi_b_packages() {
    local p rc missing=no
    for p in "$@"; do
        mi_b_pkg "$p"; rc=$?
        case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    done
    [[ $missing == no ]] || return 10
}
mi_b_install() {
    mi_safe_path "$MI_LIB_DIR/apt-install-only.sh" && [[ -f $MI_LIB_DIR/apt-install-only.sh ]] || return 1
    DEBIAN_FRONTEND=noninteractive apt-get -y --no-remove --no-upgrade --no-install-recommends \
        -o "DPkg::Pre-Install-Pkgs::=/bin/bash $MI_LIB_DIR/apt-install-only.sh" \
        -o Dpkg::Options::=--force-confold install "$@" || return 1
}
mi_b_apt_update() {
    DEBIAN_FRONTEND=noninteractive apt-get -o APT::Update::Error-Mode=any update
}
mi_b_dpkg_clean() {
    local audit
    audit=$(dpkg --audit) || return 20
    [[ -z $audit ]] || { mi_error 'dpkg has incomplete transactions; repair manually'; return 20; }
}
mi_b_service() {
    local active enabled
    active=$(systemctl is-active "$1" 2>/dev/null) || {
        case $active in inactive|failed|activating|deactivating|unknown) return 10;; *) return 20;; esac
    }
    enabled=$(systemctl is-enabled "$1" 2>/dev/null) || {
        case $enabled in disabled|masked|static|indirect|generated|not-found|linked|linked-runtime) return 10;; *) return 20;; esac
    }
    [[ $active == active && $enabled == enabled ]] || return 10
}
mi_b_start() { systemctl enable --now "$1"; }
mi_b_no_reboot() {
    [[ ! -e /run/reboot-required ]] || mi_error 'Reboot required; reboot via console/SSH and resume before provisioning further'
}
mi_b_base_list() {
    MI_B_PACKAGES=(ca-certificates curl wget unzip tar gzip openssl gnupg iproute2 dnsutils \
        util-linux coreutils findutils grep sed awk procps lsof jq rsync logrotate tzdata git python3 \
        openssh-server ufw nftables)
    # awk is virtual on Debian; use an actual package for the package-state check.
    MI_B_PACKAGES=("${MI_B_PACKAGES[@]/awk/mawk}")
}
# Public configuration, root-owned and non-writable by group/others. Never adopt
# a foreign file at a managed path, even if a later service reload would succeed.
mi_b_managed_status() {
    local path=$1 expected=$2
    mi_safe_path "$path" || return 20
    [[ -e $path ]] || return 10
    [[ -f $path && $(stat -c '%h' -- "$path") == 1 ]] || return 20
    cmp -s -- "$path" <(printf '%s\n' "$expected") || {
        mi_error "Existing managed file differs: $path; review manually"; return 20;
    }
    return 0
}
mi_b_write_managed() {
    local path=$1 expected=$2 rc tmp dir
    mi_b_managed_status "$path" "$expected"; rc=$?
    case $rc in 0) return 0;; 10);; *) return 1;; esac
    dir=$(dirname -- "$path") || return 1
    [[ -d $dir ]] && mi_safe_path "$dir" || return 1
    tmp=$(mktemp -- "$dir/.mautic-installer.XXXXXXXX") || return 1
    if ! printf '%s\n' "$expected" > "$tmp" || ! chmod 644 "$tmp" || ! mv -nT -- "$tmp" "$path"; then
        rm -f -- "$tmp"; return 1
    fi
    rm -f -- "$tmp" || return 1
    mi_b_managed_status "$path" "$expected"
}
mi_b_manual_updates_text() {
    cat <<'EOF'
// Managed by mautic7-installer. Package updates are operator initiated.
APT::Periodic::Enable "0";
APT::Periodic::Update-Package-Lists "0";
APT::Periodic::Download-Upgradeable-Packages "0";
APT::Periodic::Unattended-Upgrade "0";
Unattended-Upgrade::Automatic-Reboot "false";
EOF
}
mi_b_manual_updates_verify() {
    local text settings rc
    text=$(mi_b_manual_updates_text) || return 20
    mi_b_managed_status "$MI_B_MANUAL_UPDATES" "$text"; rc=$?
    [[ $rc == 0 ]] || return "$rc"
    settings=$(apt-config shell PERIODIC APT::Periodic::Enable LISTS APT::Periodic::Update-Package-Lists \
        DOWNLOAD APT::Periodic::Download-Upgradeable-Packages UPGRADE APT::Periodic::Unattended-Upgrade) || return 20
    [[ $settings == $'PERIODIC=\'0\'\nLISTS=\'0\'\nDOWNLOAD=\'0\'\nUPGRADE=\'0\'' ]] ||
        { mi_error 'Effective APT configuration permits periodic package actions'; return 20; }
}
mi_b_manual_updates_apply() {
    local text
    text=$(mi_b_manual_updates_text) && mi_b_write_managed "$MI_B_MANUAL_UPDATES" "$text" &&
        mi_b_manual_updates_verify
}
mi_b_update_status() {
    local marker=$MI_B_HOST_DIR/system-update value
    mi_b_manual_updates_verify || return $?
    mi_b_dpkg_clean && mi_safe_path "$MI_B_HOST_DIR" || return 20
    if [[ -e $MI_B_HOST_DIR ]]; then mi_private_dir "$MI_B_HOST_DIR" || return 20; fi
    [[ -e $marker || -L $marker ]] || return 10
    mi_private_file "$marker" || return 20
    value=$(cat -- "$marker") || return 20
    [[ $value =~ ^completed=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 20
}
mi_b_update_apply() {
    local stamp
    mi_b_manual_updates_apply && mi_b_apt_update || return 1
    DEBIAN_FRONTEND=noninteractive apt-get -y --no-remove \
        -o Dpkg::Options::=--force-confold upgrade || return 1
    mi_b_dpkg_clean && mi_ensure_private_dir "$MI_B_HOST_DIR" || return 1
    stamp=$(date -u +%Y-%m-%dT%H:%M:%SZ) || return 1
    printf 'completed=%s\n' "$stamp" | mi_atomic_write "$MI_B_HOST_DIR/system-update" || return 1
    return 0
}
# Shared prerequisite for all subsequent package/service changes.
mi_b_ready() { mi_b_preflight && mi_b_update_status && mi_b_no_reboot; }
mi_b_base_ready() {
    mi_b_ready || return 1
    mi_b_base_list; mi_b_packages "${MI_B_PACKAGES[@]}" || return 1
}

# SSH is a safety gate. The installer cannot prove an independent remote login
# or rescue access. No automatic port/authentication changes or daemon reload.
mi_b_ssh_policy() {
    local cfg ports root password keyboard pubkey sockets addr owners rest found=no
    local f line include_count=0 main=/etc/ssh/sshd_config
    local -a files=("$main") extras=()
    mi_require_commands /usr/sbin/sshd ss awk grep || return 20
    mi_safe_path "$main" && [[ -f $main ]] || return 20
    shopt -s nullglob
    extras=(/etc/ssh/sshd_config.d/*.conf)
    shopt -u nullglob
    files+=("${extras[@]}")
    # Reject conditional or nonstandard includes; a global sshd -T probe cannot
    # establish effective policy for arbitrary Match contexts.
    for f in "${files[@]}"; do
        mi_safe_path "$f" && [[ -f $f ]] || return 20
        while IFS= read -r line || [[ -n $line ]]; do
            if [[ ${line,,} =~ ^[[:space:]]*match([[:space:]]|$) ]]; then
                mi_error 'SSH Match blocks require manual review'; return 20
            fi
            if [[ ${line,,} =~ ^[[:space:]]*include([[:space:]]|$) ]]; then
                if [[ $f != "$main" || ! $line =~ ^[[:space:]]*[Ii][Nn][Cc][Ll][Uu][Dd][Ee][[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf[[:space:]]*(#.*)?$ ]]; then
                    mi_error 'Nonstandard SSH Include requires manual review'; return 20
                fi
                include_count=$((include_count+1))
            fi
        done < "$f" || return 20
    done
    (( include_count <= 1 )) || return 20
    /usr/sbin/sshd -t || return 20
    cfg=$(/usr/sbin/sshd -T) || return 20
    ports=$(awk '$1=="port" {print $2}' <<< "$cfg") || return 20
    root=$(awk '$1=="permitrootlogin" {print $2}' <<< "$cfg") || return 20
    password=$(awk '$1=="passwordauthentication" {print $2}' <<< "$cfg") || return 20
    keyboard=$(awk '$1=="kbdinteractiveauthentication" {print $2}' <<< "$cfg") || return 20
    pubkey=$(awk '$1=="pubkeyauthentication" {print $2}' <<< "$cfg") || return 20
    [[ $ports == "${MI_CONFIG[SSH_PORT]}" && $password == no && $keyboard == no && $pubkey == yes ]] || return 10
    [[ $root == prohibit-password || $root == without-password || $root == no ]] || return 10
    mi_b_service ssh.service || return $?
    sockets=$(ss -H -ltnp) || return 20
    while read -r _ _ _ addr _ owners; do
        if [[ ${addr##*:} != "${MI_CONFIG[SSH_PORT]}" ]]; then
            [[ $owners != *'"sshd"'* ]] || { mi_error 'Unexpected additional SSH listener'; return 20; }
            continue
        fi
        rest=$owners
        local owner_seen=no
        while [[ $rest =~ \(\"([^\"]+)\", ]]; do
            [[ ${BASH_REMATCH[1]} == sshd ]] || return 20
            owner_seen=yes; rest=${rest#*"${BASH_REMATCH[0]}"}
        done
        [[ $owner_seen == yes ]] || return 20
        found=yes
    done <<< "$sockets"
    [[ $found == yes ]] || return 10
    return 0
}
mi_b_ssh_confirmed() {
    [[ ${MI_CONFIG[SSH_KEY_ACCESS_CONFIRMED]:-no} == yes ]] || {
        mi_error 'Confirm a second key-authenticated SSH login and console recovery; set SSH_KEY_ACCESS_CONFIRMED=yes'; return 1;
    }
    mi_b_ssh_policy || { mi_error 'SSH policy not verified; secure and reload SSH manually using console recovery before continuing'; return 1; }
}
# UFW supports a narrowly defined firewall on a fresh host. Never reset an
# existing ruleset or remove unknown rules. Verify both IP families.
mi_b_ufw_rules() {
    local rules line normalized expected port=${MI_CONFIG[SSH_PORT]}
    rules=$(LC_ALL=C ufw show added) || return 20
    normalized=$(printf '%s\n' "$rules" | sed -n '/^ufw /p' | LC_ALL=C sort) || return 20
    expected=$(printf 'ufw allow %s/tcp\nufw allow 80/tcp\nufw allow 443/tcp\n' "$port" | LC_ALL=C sort) || return 20
    [[ $normalized == "$expected" ]] && return 0
    # An interrupted initial run may leave a subset of the intended rules.
    while IFS= read -r line; do
        [[ -z $line || $line == "ufw allow $port/tcp" || $line == 'ufw allow 80/tcp' || $line == 'ufw allow 443/tcp' ]] || {
            mi_error 'Unmanaged UFW rule; review firewall manually'; return 20;
        }
    done <<< "$normalized"
    return 10
}
mi_b_ufw_verify() {
    local output p count rc
    mi_b_pkg ufw || return 10
    [[ -f /etc/default/ufw ]] || return 20
    grep -Eq '^IPV6=yes[[:space:]]*$' /etc/default/ufw || return 20
    mi_b_ufw_rules; rc=$?; [[ $rc == 0 ]] || return "$rc"
    output=$(LC_ALL=C ufw status verbose) || return 20
    grep -qx 'Status: active' <<< "$output" || return 10
    grep -Eq '^Default: deny \(incoming\), allow \(outgoing\), (disabled|deny) \(routed\)$' <<< "$output" || return 10
    for p in "${MI_CONFIG[SSH_PORT]}" 80 443; do
        grep -Eq "^${p}/tcp[[:space:]]+ALLOW IN[[:space:]]+Anywhere[[:space:]]*$" <<< "$output" || return 10
        grep -Eq "^${p}/tcp \(v6\)[[:space:]]+ALLOW IN[[:space:]]+Anywhere \(v6\)[[:space:]]*$" <<< "$output" || return 10
    done
    count=$(grep -Ec '^[^[:space:]].*[[:space:]]+(ALLOW|DENY|REJECT|LIMIT)( IN| OUT| FWD)?[[:space:]]+' <<< "$output") || return 20
    [[ $count == 6 ]] || return 20
    mi_b_service ufw.service
}
mi_b_firewall_clean() {
    local rules tool
    mi_require_commands nft iptables-save ip6tables-save || return 1
    rules=$(nft list ruleset) || return 1
    [[ -z $rules ]] || { mi_error 'Existing nftables rules; manual firewall review required'; return 1; }
    for tool in iptables-save ip6tables-save; do
        rules=$("$tool") || return 1
        # Accept only empty tables and default ACCEPT built-in chains.
        if grep -Eq '^(-A |:[^[:space:]]+ (DROP|REJECT|-)([[:space:]]|$))' <<< "$rules"; then
            mi_error 'Existing iptables rules or nondefault policy'; return 1
        fi
    done
}
mi_b_ufw_apply() {
    local rc output p
    mi_b_ssh_confirmed || return 1
    [[ -f /etc/default/ufw ]] && grep -Eq '^IPV6=yes[[:space:]]*$' /etc/default/ufw || return 1
    mi_b_ufw_rules; rc=$?; [[ $rc == 0 || $rc == 10 ]] || return 1
    output=$(LC_ALL=C ufw status verbose) || return 1
    # Do not change a live, nonconforming firewall; operator must reconcile it.
    grep -qx 'Status: inactive' <<< "$output" || { mi_error 'Active firewall differs; manual reconciliation required'; return 1; }
    mi_b_firewall_clean || return 1
    for p in "${MI_CONFIG[SSH_PORT]}" 80 443; do ufw allow "$p/tcp" || return 1; done
    ufw default deny incoming && ufw default allow outgoing && ufw default deny routed || return 1
    # Re-check immediately before enabling; no change to the SSH daemon.
    mi_b_ssh_confirmed && mi_b_ufw_rules || return 1
    ufw --force enable && systemctl enable ufw.service || return 1
}

mi_b_nginx_verify() {
    mi_b_pkg nginx || return 10
    nginx -t || return 20
    mi_b_service nginx.service || return $?
    # Only basic service availability here; C50 validates the actual vhost.
    curl --silent --show-error --max-time 5 --output /dev/null http://127.0.0.1/ || return 10
}
mi_b_db_local() {
    local row sockets addr owners host token
    row=$(mariadb --no-defaults --protocol=socket --user=root --batch --skip-column-names \
        -e 'SELECT @@GLOBAL.bind_address, @@GLOBAL.skip_networking, @@GLOBAL.port;') || return 20
    local bind skip port
    IFS=$'\t' read -r bind skip port <<< "$row"
    [[ $port == 3306 && $skip =~ ^[01]$ ]] || return 20
    if [[ $skip == 0 ]]; then
        local -a binds=()
        IFS=, read -r -a binds <<< "$bind"
        (( ${#binds[@]} > 0 )) || return 20
        for token in "${binds[@]}"; do
            [[ $token == 127.0.0.1 || $token == ::1 || $token == localhost ]] || { mi_error 'MariaDB is not local-only'; return 20; }
        done
    fi
    sockets=$(ss -H -ltnp) || return 20
    while read -r _ _ _ addr _ owners; do
        [[ ${addr##*:} == 3306 ]] || continue
        host=${addr%:*}
        [[ $host == 127.0.0.1 || $host == '[::1]' ]] && [[ $owners == *'"mariadbd"'* ]] || { mi_error 'Unexpected MariaDB TCP listener'; return 20; }
    done <<< "$sockets"
    return 0
}
mi_b_db_check() {
    local rc
    mi_b_base_ready || return 1
    # Do not take over a foreign SQL server or start a previously stopped DB
    # with an unknown bind address. An interrupted install can be reviewed and
    # started locally by the operator, then resumed.
    if mi_b_pkg mysql-server || mi_b_pkg mysql-community-server; then
        mi_error 'Existing MySQL server; MariaDB migration is outside this installer'; return 1
    fi
    if mi_b_pkg mariadb-server; then
        mi_b_service mariadb.service; rc=$?
        [[ $rc == 0 ]] && mi_b_db_local || { mi_error 'Existing MariaDB must be active, enabled and local-only; review manually'; return 1; }
    fi
    return 0
}
mi_b_db_verify() {
    mi_b_packages mariadb-server mariadb-client || return $?
    mi_b_service mariadb.service || return $?
    mi_b_db_local
}

mi_b_php_list() {
    local v=${MI_CONFIG[PHP_VERSION]}
    MI_B_PHP_PACKAGES=("php$v-cli" "php$v-fpm" "php$v-common" "php$v-mysql" \
        "php$v-mbstring" "php$v-xml" "php$v-curl" "php$v-gd" "php$v-zip" "php$v-intl" "php$v-bcmath")
    # OPcache is built in to PHP 8.5; only 8.4 needs a separate package.
    if [[ $v == 8.4 ]]; then MI_B_PHP_PACKAGES+=("php$v-opcache"); fi
    return 0
}
mi_b_sury_text() {
    MI_B_SOURCE_TEXT=$'Types: deb\nURIs: https://packages.sury.org/php/\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debsuryorg-archive-keyring.gpg'
    # Prefer the selected versioned PHP packages from Sury; keep unrelated
    # Debian packages preferred. Dependencies may still resolve from Sury.
    MI_B_PIN_TEXT=$(printf 'Package: php%s-*\nPin: origin "packages.sury.org"\nPin-Priority: 700\n\nPackage: *\nPin: origin "packages.sury.org"\nPin-Priority: 100' "${MI_CONFIG[PHP_VERSION]}")
}
mi_b_sury_verify() {
    local rc missing=no audit
    mi_b_sury_text
    mi_b_managed_status "$MI_B_SURY_SOURCE" "$MI_B_SOURCE_TEXT"; rc=$?
    case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    mi_b_managed_status "$MI_B_SURY_PIN" "$MI_B_PIN_TEXT"; rc=$?
    case $rc in 0);; 10) missing=yes;; *) return 20;; esac
    if mi_b_pkg debsuryorg-archive-keyring; then
        mi_safe_path "$MI_B_SURY_KEY" && [[ -s $MI_B_SURY_KEY ]] || return 20
        audit=$(dpkg -V debsuryorg-archive-keyring) || return 20
        [[ -z $audit ]] || return 20
    else
        [[ ! -e $MI_B_SURY_KEY && ! -L $MI_B_SURY_KEY ]] || return 20
        missing=yes
    fi
    [[ $missing == no ]] || return 10
}
mi_b_sury_no_foreign_source() {
    local f
    local -a paths=()
    shopt -s nullglob
    paths=(/etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)
    shopt -u nullglob
    for f in "${paths[@]}"; do
        [[ -e $f && $f != "$MI_B_SURY_SOURCE" ]] || continue
        if grep -Eiq 'packages\.sury\.org/php' "$f"; then mi_error "Existing unmanaged Sury source: $f"; return 1; fi
    done
}
mi_b_sury_setup() (
    local tmp rc hash=${MI_CONFIG[SURY_KEYRING_SHA256]:-}
    mi_b_sury_no_foreign_source || return 1
    mi_b_sury_verify; rc=$?; case $rc in 0) return 0;; 10);; *) return 1;; esac
    # Require explicit trust in the initial keyring download; do not execute a remote bootstrap script.
    if ! mi_b_pkg debsuryorg-archive-keyring; then
        [[ $hash =~ ^[a-fA-F0-9]{64}$ && ! $hash =~ ^0{64}$ ]] || { mi_error 'Set independently verified SURY_KEYRING_SHA256'; return 1; }
        tmp=$(mktemp -d /var/tmp/mautic-sury.XXXXXXXX) || return 1
        trap 'rm -rf -- "$tmp"' EXIT
        chmod 700 "$tmp" || return 1
        curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 \
            --output "$tmp/keyring.deb" https://packages.sury.org/debsuryorg-archive-keyring.deb || return 1
        printf '%s  %s\n' "${hash,,}" "$tmp/keyring.deb" | sha256sum --check --status || { mi_error 'Sury keyring checksum mismatch'; return 1; }
        [[ $(dpkg-deb -f "$tmp/keyring.deb" Package) == debsuryorg-archive-keyring ]] || return 1
        dpkg -i "$tmp/keyring.deb" || return 1
    fi
    mi_b_sury_text
    mi_b_write_managed "$MI_B_SURY_SOURCE" "$MI_B_SOURCE_TEXT" && mi_b_write_managed "$MI_B_SURY_PIN" "$MI_B_PIN_TEXT" || return 1
    mi_b_sury_verify
)
mi_b_php_verify() {
    local v=${MI_CONFIG[PHP_VERSION]} actual sapi modules ext
    mi_b_sury_no_foreign_source || return 20
    mi_b_sury_verify || return $?
    mi_b_php_list; mi_b_packages "${MI_B_PHP_PACKAGES[@]}" || return $?
    actual=$("/usr/bin/php$v" -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;') || return 20
    [[ $actual == "$v" ]] || return 20
    for sapi in "/usr/bin/php$v" "/usr/sbin/php-fpm$v"; do
        modules=$("$sapi" -m) || return 20
        for ext in PDO pdo_mysql mbstring xml dom curl gd zip intl bcmath iconv zlib 'Zend OPcache'; do
            grep -Fixq -- "$ext" <<< "$modules" || return 10
        done
    done
    "/usr/sbin/php-fpm$v" -t || return 20
    mi_b_service "php$v-fpm.service"
}
mi_b_php_check() {
    local hash=${MI_CONFIG[SURY_KEYRING_SHA256]:-} rc
    mi_b_base_ready && mi_b_sury_no_foreign_source || return 1
    mi_b_sury_verify; rc=$?
    [[ $rc == 0 || $rc == 10 ]] || return 1
    if ! mi_b_pkg debsuryorg-archive-keyring; then
        [[ $hash =~ ^[a-fA-F0-9]{64}$ && ! $hash =~ ^0{64}$ ]] || { mi_error 'Set independently verified SURY_KEYRING_SHA256'; return 1; }
    fi
    return 0
}
# Require the selected candidate to be listed by the configured signed Sury
# source. An installed-only candidate or an unexpected competing origin is not
# sufficient for a fresh provisioning transaction.
mi_b_sury_candidate() {
    local package=$1 policy
    policy=$(LC_ALL=C apt-cache policy "$package") || return 1
    if ! awk '
        $1=="Candidate:" {candidate=$2; next}
        $1=="***" && NF==3 && $3~/^-?[0-9]+$/ {selected=($2==candidate); next}
        NF==2 && $2~/^-?[0-9]+$/ {selected=($1==candidate); next}
        selected && $1~/^-?[0-9]+$/ {
            if ($2~/^https:\/\/packages[.]sury[.]org\/php\/?$/ && $3=="trixie/main") found=1
            else if ($2!="/var/lib/dpkg/status") foreign=1
        }
        END {exit !(candidate!="" && candidate!="(none)" && found && !foreign)}
    ' <<< "$policy"; then
        mi_error "No unambiguous signed Sury candidate for $package; review APT sources"; return 1
    fi
}
mi_b_php_apply() {
    local v=${MI_CONFIG[PHP_VERSION]} package
    mi_b_sury_setup || return 1
    # Refresh even after an interrupted repository setup.
    mi_b_apt_update || return 1
    mi_b_php_list
    for package in "${MI_B_PHP_PACKAGES[@]}"; do mi_b_sury_candidate "$package" || return 1; done
    mi_b_install "${MI_B_PHP_PACKAGES[@]}" && mi_b_start "php$v-fpm.service"
}
mi_b_imap_verify() {
    local v=${MI_CONFIG[PHP_VERSION]} info rc
    mi_b_php_verify || return 20
    mi_b_pkg "php$v-imap" || return 10
    "/usr/bin/php$v" -r 'exit(extension_loaded("imap") ? 0 : 1);'; rc=$?
    case $rc in 0);; 1) return 10;; *) return 20;; esac
    info=$("/usr/sbin/php-fpm$v" -m) || return 20
    grep -Fixq imap <<< "$info" || return 10
    mi_b_service "php$v-fpm.service"
}
mi_b_imap_apply() {
    local v=${MI_CONFIG[PHP_VERSION]}
    mi_b_sury_candidate "php$v-imap" || { mi_error 'No verified IMAP APT candidate; manual review required; no PECL fallback'; return 1; }
    mi_b_install "php$v-imap" && phpenmod -v "$v" -s cli imap && phpenmod -v "$v" -s fpm imap || return 1
    "/usr/sbin/php-fpm$v" -t && systemctl restart "php$v-fpm.service"
}
mi_b_fpm_text() {
    MI_B_FPM_TEXT=$'; Managed by mautic7-installer; base FPM policy. Instance limits belong in the dedicated pool.\nexpose_php = Off\ncgi.fix_pathinfo = 0\nmemory_limit = 256M\nmax_execution_time = 120\npost_max_size = 64M\nupload_max_filesize = 32M\nopcache.enable = 1'
    MI_B_FPM_PATH=/etc/php/${MI_CONFIG[PHP_VERSION]}/fpm/conf.d/$MI_B_FPM_INI_NAME
}
mi_b_fpm_settings() {
    local v=${MI_CONFIG[PHP_VERSION]} info pair key value
    "/usr/sbin/php-fpm$v" -t || return 20
    info=$("/usr/sbin/php-fpm$v" -i) || return 20
    for pair in expose_php=Off cgi.fix_pathinfo=0 memory_limit=256M max_execution_time=120 post_max_size=64M upload_max_filesize=32M opcache.enable=On; do
        key=${pair%%=*}; value=${pair#*=}
        awk -F ' => ' -v k="$key" -v v="$value" '$1==k && $2==v && $3==v {ok=1} END {exit !ok}' <<< "$info" || return 20
    done
}
mi_b_fpm_verify() {
    local v=${MI_CONFIG[PHP_VERSION]} started mtime
    mi_b_imap_verify || return 20
    mi_b_fpm_text
    mi_b_managed_status "$MI_B_FPM_PATH" "$MI_B_FPM_TEXT" || return $?
    mi_b_fpm_settings || return 20
    mi_b_service "php$v-fpm.service" || return $?
    # Detect an interrupted run that wrote the configuration but did not restart FPM.
    started=$(LC_ALL=C systemctl show --property=ExecMainStartTimestamp --value "php$v-fpm.service") || return 20
    [[ -n $started && $started != n/a ]] || return 20
    started=$(LC_ALL=C date -d "$started" +%s) || return 20
    mtime=$(stat -c '%Y' "$MI_B_FPM_PATH") || return 20
    [[ $started =~ ^[0-9]+$ && $mtime =~ ^[0-9]+$ ]] || return 20
    (( started >= mtime )) || return 10
}
mi_b_fpm_apply() {
    local v=${MI_CONFIG[PHP_VERSION]} rc new=no
    mi_b_fpm_text
    mi_b_managed_status "$MI_B_FPM_PATH" "$MI_B_FPM_TEXT"; rc=$?
    case $rc in 0);; 10) new=yes;; *) return 1;; esac
    mi_b_write_managed "$MI_B_FPM_PATH" "$MI_B_FPM_TEXT" || return 1
    if ! mi_b_fpm_settings || ! systemctl restart "php$v-fpm.service"; then
        if [[ $new == yes ]]; then
            rm -f -- "$MI_B_FPM_PATH" || return 1
            "/usr/sbin/php-fpm$v" -t && systemctl restart "php$v-fpm.service" || mi_error 'FPM rollback requires manual recovery'
        fi
        return 1
    fi
    return 0
}
