#!/bin/bash
# Isolated test of the actual B modules and dispatcher. Every external mutation
# is intercepted; no package, daemon, firewall, SSH or network operation is real.
set -u -o pipefail
[[ $EUID == 0 ]] || { echo 'Run as root in a disposable environment'; exit 77; }
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
T=$(mktemp -d /root/mautic-group-b.XXXXXXXX) || exit 1
trap 'rm -rf -- "$T"' EXIT
export T
mkdir -m 700 "$T/project" "$T/project/modules" "$T/bin" "$T/config" || exit 1
cp -a "$BASE/lib" "$T/project/" || exit 1
cp "$BASE/modules/"b*.sh "$T/project/modules/" || exit 1
# Patch paths in test copies only; the production libraries have fixed paths.
sed -i "s|/etc/mautic-installer|$T/etc/mautic-installer|g; s|/var/lib/mautic-installer|$T/state|g; s|/var/log/mautic-installer|$T/log|g; s|/var/www/mautic|$T/app|g" "$T/project/lib/module.sh" || exit 1
sed -i "s|/run/mautic-installer/install.lock|$T/lock/install.lock|g; s|/var/backups/mautic|$T/backup|g" "$T/project/lib/common.sh" || exit 1
sed -i "s|/var/lib/mautic-installer|$T/state|g; s|/run/reboot-required|$T/reboot-required|g; s|/etc/apt|$T/etc/apt|g; s|/etc/ssh|$T/etc/ssh|g; s|/etc/default/ufw|$T/etc/default/ufw|g; s|/etc/php|$T/etc/php|g; s|/usr/share/keyrings|$T/keyrings|g; s|/usr/sbin/sshd|$T/bin/sshd|g; s|/usr/bin/php|$T/bin/php|g; s|/usr/sbin/php-fpm|$T/bin/php-fpm|g; s|/var/tmp/mautic-sury|$T/mautic-sury|g" "$T/project/lib/group-b.sh" || exit 1
sed -i "s|/var/www/mautic-control|$T/control|g" "$T/project/lib/state.sh" || exit 1
# Seed a running session for isolated module tests.
mkdir -p -m 700 "$T/state/_host" || exit 1
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
chmod 600 "$T/state/_host/install-session"
# In tests use no real OS/route/resource checks: covered by Group A tests.
cat > "$T/project/lib/group-a.sh" <<'MOCK'
mi_a_preflight() { [[ ! -e $T/preflight-fail ]]; }
mi_a_config_policy() { return 0; }
MOCK
mkdir -p "$T/etc/apt/"{apt.conf.d,sources.list.d,preferences.d} "$T/etc/ssh/sshd_config.d" "$T/etc/default" "$T/etc/php/8.5/fpm/conf.d" "$T/etc/php/8.4/fpm/conf.d" "$T/keyrings" || exit 1
printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' > "$T/etc/ssh/sshd_config"
printf 'IPV6=yes\n' > "$T/etc/default/ufw"
printf 'fixture keyring package\n' > "$T/keyring.deb"
: > "$T/packages"; : > "$T/calls"; : > "$T/ufw-rules"
touch "$T/ssh.service"
cat > "$T/bin/mock" <<'MOCK'
#!/bin/bash
set -u
name=${0##*/}
printf '%s %s\n' "$name" "$*" >> "$T/calls"
case $name in
    apt-get)
        [[ ! -e $T/apt-fail ]] || exit 1
        while (( $# )); do
            case $1 in
                install) shift; printf '%s\n' "$@" >> "$T/packages"; exit 0;;
                update) exit 0;;
                upgrade) [[ ! -e $T/upgrade-fail ]]; exit $?;;
            esac
            shift
        done
        exit 99;;
    apt-config)
        if [[ -e $T/periodic-override ]]; then printf "PERIODIC='1'\n"; exit 0; fi
        printf "PERIODIC='0'\nLISTS='0'\nDOWNLOAD='0'\nUPGRADE='0'\n";;
    dpkg-query)
        pkg=${!#}; grep -Fxq "$pkg" "$T/packages" || exit 1
        printf installed;;
    dpkg)
        case ${1:-} in
            --audit) [[ ! -e $T/dpkg-dirty ]] || echo 'half-configured';;
            -V) [[ ! -e $T/keyring-drift ]] || echo 'changed keyring';;
            -i) printf 'debsuryorg-archive-keyring\n' >> "$T/packages"; cp "$T/keyring.deb" "$T/keyrings/debsuryorg-archive-keyring.gpg";;
            *) exit 99;;
        esac;;
    dpkg-deb) printf 'debsuryorg-archive-keyring\n';;
    systemctl)
        service=${!#}
        case $1 in
            is-active) if [[ -e $T/$service ]]; then echo active; else echo inactive; exit 3; fi;;
            is-enabled) if [[ -e $T/$service ]]; then echo enabled; else echo disabled; exit 1; fi;;
            enable|restart|reload) [[ ! -e $T/systemctl-fail ]] || exit 1; touch "$T/$service";;
            show) [[ -e $T/$service ]] || exit 1; date -u -d "@$(stat -c %Y "$T/$service")" '+%Y-%m-%d %H:%M:%S UTC';;
            *) exit 99;;
        esac;;
    sshd)
        case $1 in
            -t) [[ ! -e $T/ssh-invalid ]];;
            -T)
                printf 'port 22\npermitrootlogin prohibit-password\nkbdinteractiveauthentication no\npubkeyauthentication yes\n'
                if [[ -e $T/ssh-unsafe ]]; then echo 'passwordauthentication yes'; else echo 'passwordauthentication no'; fi;;
            *) exit 99;;
        esac;;
    ss)
        [[ ! -e $T/ssh-no-listener ]] && printf 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=12,fd=3))\n'
        [[ ! -e $T/ssh-extra-port ]] || printf 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=12,fd=4))\n'
        [[ ! -e $T/nginx.service ]] || printf 'LISTEN 0 128 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=15,fd=3))\n'
        if [[ -e $T/mariadb.service ]]; then
            addr=127.0.0.1; [[ ! -e $T/db-public ]] || addr=0.0.0.0
            printf 'LISTEN 0 128 %s:3306 0.0.0.0:* users:(("mariadbd",pid=16,fd=3))\n' "$addr"
        fi
        exit 0;;
    nft) [[ ! -e $T/foreign-nft ]] || echo 'table inet filter {}';;
    iptables-save|ip6tables-save) [[ ! -e $T/foreign-iptables ]] || echo '-A INPUT -j DROP';;
    ufw)
        case "$*" in
            'show added') cat "$T/ufw-rules";;
            'status verbose')
                if [[ ! -e $T/ufw-active ]]; then echo 'Status: inactive'; exit 0; fi
                printf 'Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n'
                while read -r _ _ port; do
                    printf '%s   ALLOW IN    Anywhere\n%s (v6)   ALLOW IN    Anywhere (v6)\n' "$port" "$port"
                done < "$T/ufw-rules";;
            'allow '*) rule="ufw $*"; grep -Fxq "$rule" "$T/ufw-rules" || echo "$rule" >> "$T/ufw-rules";;
            'default deny incoming'|'default allow outgoing'|'default deny routed') :;;
            '--force enable') touch "$T/ufw-active";;
            *) exit 99;;
        esac;;
    nginx) [[ $* == -t && ! -e $T/nginx-invalid ]];;
    mariadb)
        [[ -e $T/mariadb.service ]] || exit 1
        if [[ -e $T/db-public ]]; then printf '0.0.0.0\t0\t3306\n'; else printf '127.0.0.1\t0\t3306\n'; fi;;
    curl)
        while (( $# )); do
            if [[ $1 == --output ]]; then out=$2; break; fi; shift
        done
        if [[ ${out:-} == /dev/null ]]; then [[ ! -e $T/http-fail ]]; else cp "$T/keyring.deb" "$out"; fi;;
    apt-cache)
        if [[ -e $T/no-imap-candidate && $2 == *-imap ]]; then
            echo '  Candidate: (none)'
        else
            printf '%s\n' '  Candidate: 3:1.0.3-1' '  Version table:' '     3:1.0.3-1 700' '        700 https://packages.sury.org/php trixie/main amd64 Packages'
            [[ ! -e $T/foreign-candidate ]] || echo '        900 https://untrusted.example/php trixie/main amd64 Packages'
        fi;;
    phpenmod) [[ ! -e $T/imap-enable-fail ]] || exit 1; touch "$T/imap-enabled";;
    php8.4|php8.5|php-fpm8.4|php-fpm8.5)
        v=${name: -3}
        case $1 in
            -r)
                if [[ $2 == *extension_loaded* ]]; then [[ -e $T/imap-enabled ]]; else printf '%s' "$v"; fi;;
            -t) [[ ! -e $T/fpm-invalid ]];;
            -m)
                printf '%s\n' PDO pdo_mysql mbstring xml dom curl gd zip intl bcmath iconv zlib 'Zend OPcache'
                [[ ! -e $T/imap-enabled ]] || echo imap;;
            -i)
                [[ -e $T/etc/php/$v/fpm/conf.d/99-mautic-installer.ini ]] || exit 1
                printf '%s\n' "expose_php => $(if [[ -e $T/fpm-overridden ]]; then echo On; else echo Off; fi) => Off" 'cgi.fix_pathinfo => 0 => 0' 'memory_limit => 256M => 256M' 'max_execution_time => 120 => 120' 'post_max_size => 64M => 64M' 'upload_max_filesize => 32M => 32M' 'opcache.enable => On => On';;
            *) exit 99;;
        esac;;
    *) exit 99;;
esac
MOCK
chmod 700 "$T/bin/mock" || exit 1
for cmd in apt-get apt-config dpkg-query dpkg dpkg-deb systemctl sshd ss nft iptables-save ip6tables-save ufw nginx mariadb curl apt-cache phpenmod php8.4 php8.5 php-fpm8.4 php-fpm8.5; do
    ln -s mock "$T/bin/$cmd" || exit 1
done
export PATH="$T/bin:$PATH"
C=$T/config/install.conf
hash=$(sha256sum "$T/keyring.deb"); hash=${hash%% *}
(umask 077; cat > "$C" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=$(printf 'a%.0s' {1..64})
PHP_VERSION=8.5
SSH_KEY_ACCESS_CONFIRMED=no
SURY_KEYRING_SHA256=$hash
CONF
) || exit 1
count=0
expect() {
    local want=$1 got; shift
    "$@" > "$T/output" 2>&1; got=$?
    if [[ $want != "$got" ]]; then cat "$T/output"; printf 'FAIL expected %s got %s: %s\n' "$want" "$got" "$*" >&2; exit 1; fi
    count=$((count+1))
}
run() {
    local id=$1 action=$2
    local -a scripts=("$T/project/modules/$id-"*.sh)
    bash "${scripts[0]}" "$action" --instance demo --config "$C"
}
expect 0 run b10 check
expect 10 run b10 verify
expect 20 run b20 apply
touch "$T/apt-fail"; expect 20 run b10 apply; rm "$T/apt-fail"
expect 10 run b10 verify
touch "$T/upgrade-fail"; expect 20 run b10 apply; rm "$T/upgrade-fail"
expect 10 run b10 verify
expect 0 run b10 apply; expect 0 run b10 verify
before=$(grep -c '^apt-get .* upgrade$' "$T/calls")
expect 0 run b10 apply
[[ $before == 2 && $(grep -c '^apt-get .* upgrade$' "$T/calls") == "$before" ]] || exit 1
[[ $(awk '/^apt-get / { print $NF }' "$T/calls" | tail -n 2) == $'update\nupgrade' ]] || exit 1
count=$((count+1))
touch "$T/periodic-override"; expect 20 run b10 verify; rm "$T/periodic-override"
touch "$T/dpkg-dirty"; expect 20 run b10 verify; rm "$T/dpkg-dirty"
touch "$T/reboot-required"; expect 20 run b20 apply; rm "$T/reboot-required"
expect 0 run b20 check; expect 10 run b20 verify; expect 0 run b20 apply; expect 0 run b20 verify
expect 20 run b30 apply
sed -i 's/SSH_KEY_ACCESS_CONFIRMED=no/SSH_KEY_ACCESS_CONFIRMED=yes/' "$C"
chmod 600 "$C"
touch "$T/ssh-unsafe"; expect 20 run b30 apply; rm "$T/ssh-unsafe"
touch "$T/ssh-invalid"; expect 20 run b30 apply; rm "$T/ssh-invalid"
touch "$T/ssh-no-listener"; expect 20 run b30 apply; rm "$T/ssh-no-listener"
printf 'Match User root\n' >> "$T/etc/ssh/sshd_config"; expect 20 run b30 apply
sed -i '/^Match/d' "$T/etc/ssh/sshd_config"
touch "$T/ssh-extra-port"; expect 20 run b30 apply; rm "$T/ssh-extra-port"
printf 'Include /other/sshd.conf\n' >> "$T/etc/ssh/sshd_config"; expect 20 run b30 apply
sed -i '/^Include/d' "$T/etc/ssh/sshd_config"
printf 'Include %s/etc/ssh/sshd_config.d/*.conf\n' "$T" >> "$T/etc/ssh/sshd_config"
expect 0 run b30 apply; expect 0 run b30 verify
expect 10 run b40 verify
touch "$T/foreign-nft"; expect 20 run b40 apply; rm "$T/foreign-nft"
touch "$T/foreign-iptables"; expect 20 run b40 apply; rm "$T/foreign-iptables"
printf 'ufw allow 3306/tcp\n' > "$T/ufw-rules"; expect 20 run b40 apply; : > "$T/ufw-rules"
expect 0 run b40 apply; expect 0 run b40 verify
expect 0 run b50 apply; expect 0 run b50 verify
touch "$T/nginx-invalid"; expect 20 run b50 verify; rm "$T/nginx-invalid"
expect 0 run b60 apply; expect 0 run b60 verify
touch "$T/db-public"; expect 20 run b60 verify; expect 20 run b60 apply; rm "$T/db-public"
# Initial keyring trust must be explicit, and the checksum must actually match.
cp "$C" "$T/config-original"
sed -i '/^SURY_KEYRING_SHA256=/d' "$C"; chmod 600 "$C"; expect 20 run b70 apply
cp "$T/config-original" "$C"; chmod 600 "$C"
sed -i "s/^SURY_KEYRING_SHA256=.*/SURY_KEYRING_SHA256=$(printf 'b%.0s' {1..64})/" "$C"; expect 20 run b70 apply
cp "$T/config-original" "$C"; chmod 600 "$C"
expect 0 run b70 check; expect 10 run b70 verify; expect 0 run b70 apply; expect 0 run b70 verify
if grep -Fxq php8.5-opcache "$T/packages"; then echo 'PHP 8.5 OPcache package must not be requested'; exit 1; fi
count=$((count+1))
touch "$T/keyring-drift"; expect 20 run b70 verify; rm "$T/keyring-drift"
printf 'deb https://packages.sury.org/php/ trixie main\n' > "$T/etc/apt/sources.list.d/foreign.list"
expect 20 run b70 verify; rm "$T/etc/apt/sources.list.d/foreign.list"
expect 10 run b80 verify
touch "$T/no-imap-candidate"; expect 20 run b80 apply; rm "$T/no-imap-candidate"
touch "$T/foreign-candidate"; expect 20 run b80 apply; rm "$T/foreign-candidate"
expect 0 run b80 apply; expect 0 run b80 verify
expect 10 run b90 verify
fpm="$T/etc/php/8.5/fpm/conf.d/99-mautic-installer.ini"
touch "$T/fpm-overridden"; expect 20 run b90 apply; rm "$T/fpm-overridden"
[[ ! -e $fpm ]] || exit 1; count=$((count+1))
expect 0 run b90 apply; expect 0 run b90 verify
# Interrupted run: on-disk config newer than the running master.
touch -d '2 minutes ago' "$T/php8.5-fpm.service"
expect 10 run b90 verify; expect 0 run b90 apply; expect 0 run b90 verify
printf 'foreign configuration\n' >> "$fpm"; expect 20 run b90 verify; expect 20 run b90 apply
sed -i '/^foreign configuration$/d' "$fpm"
# The restored file has a new timestamp; reconcile it before testing idempotency.
expect 0 run b90 apply
# A second FPM apply must not write/restart when the desired state is satisfied.
before=$(grep -c '^systemctl restart php8.5-fpm.service' "$T/calls")
expect 0 run b90 apply
[[ $(grep -c '^systemctl restart php8.5-fpm.service' "$T/calls") == "$before" ]] || exit 1
count=$((count+1))
# Switching the selected PHP version is a host-level migration, not an implicit change.
sed -i 's/PHP_VERSION=8.5/PHP_VERSION=8.4/' "$C"; expect 20 run b70 apply
# Separate simulated 8.4 installation after clearing only the fixture's policy.
rm "$T/etc/apt/sources.list.d/mautic-installer-php.sources" "$T/etc/apt/preferences.d/mautic-installer-php"
expect 0 run b70 apply; expect 0 run b70 verify
expect 0 grep -Fxq php8.4-opcache "$T/packages"
expect 0 run b80 apply; expect 0 run b80 verify
expect 0 run b90 apply; expect 0 run b90 verify
printf 'Group B: %s isolated checks passed (mock APT/systemd/SSH/firewall/PHP; real files and dispatcher).\n' "$count"
