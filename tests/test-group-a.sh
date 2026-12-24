#!/bin/bash
# Exercise real group A hooks with simulated host probes and private test paths.
# No system configuration, network requests or real package operations.
set -u -o pipefail
[[ $EUID == 0 ]] || { echo 'Run as root in a disposable environment'; exit 77; }
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
T=$(mktemp -d /root/mautic-group-a.XXXXXXXX) || exit 1
trap 'rm -rf -- "$T"' EXIT
export T
mkdir -m 700 "$T/project" "$T/project/modules" "$T/bin" "$T/config" || exit 1
cp -a "$BASE/lib" "$T/project/" || exit 1
cp "$BASE/install.sh" "$T/project/" || exit 1
cp "$BASE/modules/manifest.conf" "$BASE/modules/"a*.sh "$T/project/modules/" || exit 1
# Change paths only in disposable copies. Host-probe commands are mocked below.
sed -i "s|/etc/mautic-installer|$T/etc|g; s|/var/lib/mautic-installer|$T/state|g; s|/var/log/mautic-installer|$T/log|g; s|/var/www/mautic|$T/app|g" "$T/project/install.sh" "$T/project/lib/module.sh" || exit 1
sed -i "s|/run/mautic-installer/install.lock|$T/lock/install.lock|g; s|/var/backups/mautic|$T/backup|g" "$T/project/lib/common.sh" || exit 1
sed -i "s|/etc/os-release|$T/os-release|g; s|/proc/1/comm|$T/init|g; s|/proc/meminfo|$T/meminfo|g" "$T/project/lib/group-a.sh" || exit 1
cat > "$T/bin/dpkg" <<'MOCK'
#!/bin/bash
[[ $* == --print-architecture ]] || exit 99
cat "$T/arch"
MOCK
cat > "$T/bin/systemctl" <<'MOCK'
#!/bin/bash
[[ $* == 'show --property=SystemState --value' && ! -e $T/systemd-fail ]] || exit 99
printf 'running\n'
MOCK
cat > "$T/bin/ip" <<'MOCK'
#!/bin/bash
[[ ! -e $T/ip-fail ]] || exit 99
case "$*" in '-4 route show default') cat "$T/route4";; '-6 route show default') cat "$T/route6";; *) exit 99;; esac
MOCK
cat > "$T/bin/ss" <<'MOCK'
#!/bin/bash
[[ $* == '-H -ltnp' && ! -e $T/ss-fail ]] || exit 99
cat "$T/sockets"
MOCK
cat > "$T/bin/df" <<'MOCK'
#!/bin/bash
[[ $# == 3 && $1 == -Pk && $2 == -- ]] || exit 99
free=$(cat "$T/free") || exit 99
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nfixture 99999999 1 %s 1%% /\n' "$free"
MOCK
cat > "$T/bin/apt-get" <<'MOCK'
#!/bin/bash
# The preflight may check existence but must never invoke apt.
printf 'Unexpected apt operation\n' >&2
touch "$T/apt-called"
exit 99
MOCK
chmod 700 "$T/bin/"* || exit 1
export PATH="$T/bin:$PATH"
reset_host() {
    printf 'ID=debian\nVERSION_ID="13"\n' > "$T/os-release"
    printf 'systemd\n' > "$T/init"
    printf 'amd64\n' > "$T/arch"
    printf 'MemTotal: 4000000 kB\n' > "$T/meminfo"
    printf '20000000\n' > "$T/free"
    printf 'default via 192.0.2.1 dev eth0\n' > "$T/route4"
    : > "$T/route6"; : > "$T/sockets"
    rm -f "$T/systemd-fail" "$T/ip-fail" "$T/ss-fail"
}
reset_host
C=$T/config/install.conf
(umask 077; cat > "$C" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=$(printf 'a%.0s' {1..64})
TLS_MODE=production
CONF
) || exit 1
cp "$C" "$T/config-original" || exit 1
S=$T/etc/instances/demo/secrets
count=0
expect() {
    local want=$1 got; shift
    "$@" > "$T/output" 2>&1; got=$?
    if [[ $want != "$got" ]]; then cat "$T/output"; printf 'FAIL expected %s got %s: %s\n' "$want" "$got" "$*" >&2; exit 1; fi
    count=$((count+1))
}
run() {
    local id=$1 action=$2; shift 2
    local -a scripts=("$T/project/modules/$id-"*.sh)
    bash "${scripts[0]}" "$action" --instance demo --config "$C" "$@"
}
install_run() { bash "$T/project/install.sh" --instance demo --config "$C" "$@"; }
restore_config() { cat "$T/config-original" > "$C"; chmod 600 "$C"; }
for id in a10 a20 a30 a40; do expect 0 run "$id" check; done
for id in a10 a20 a30; do expect 0 run "$id" verify; done
expect 10 run a40 verify
for p in state log lock etc apt-called; do expect 0 test ! -e "$T/$p"; done
# Fail-closed host checks; accept future managed listeners for reruns.
printf 'ID=debian\nVERSION_ID=12\n' > "$T/os-release"; expect 0 run a10 verify; reset_host
printf 'x86\n' > "$T/arch"; expect 20 run a10 verify; reset_host
printf 'arm64\n' > "$T/arch"; expect 0 run a10 verify; reset_host
printf 'supervisord\n' > "$T/init"; expect 20 run a10 verify; reset_host
touch "$T/systemd-fail"; expect 20 run a10 verify; reset_host
printf 'MemTotal: 1000000 kB\n' > "$T/meminfo"; expect 20 run a10 verify; reset_host
printf '8000000\n' > "$T/free"; expect 20 run a10 verify; reset_host
: > "$T/route4"; expect 20 run a10 verify
printf 'default via 2001:db8::1 dev eth0\n' > "$T/route6"; expect 0 run a10 verify; reset_host
touch "$T/ip-fail"; expect 20 run a10 verify; reset_host
touch "$T/ss-fail"; expect 20 run a10 verify; reset_host
printf 'LISTEN 0 128 0.0.0.0:80 0.0.0.0:* users:(("apache2",pid=7,fd=3))\n' > "$T/sockets"; expect 20 run a10 verify
printf 'LISTEN 0 128 0.0.0.0:80 0.0.0.0:*\n' > "$T/sockets"; expect 20 run a10 verify
printf 'LISTEN 0 128 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=7,fd=3),("other",pid=8,fd=3))\n' > "$T/sockets"; expect 20 run a10 verify
printf 'LISTEN 0 128 [::]:443 [::]:* users:(("nginx",pid=7,fd=3),("nginx",pid=8,fd=3))\nLISTEN 0 128 127.0.0.1:3306 0.0.0.0:* users:(("mariadbd",pid=9,fd=3))\n' > "$T/sockets"; expect 0 run a10 verify; reset_host
# Parser and extra policy checks, including independent a40 invocation.
printf 'UNKNOWN=bad\n' >> "$C"; expect 2 run a20 verify; restore_config
chmod 644 "$C"; expect 2 run a20 verify; restore_config
printf 'SSH_PORT=443\n' >> "$C"; expect 20 run a30 verify; expect 20 run a40 apply; restore_config
sed -i 's|https://example.com/mautic.zip|https://example.com/../mautic.zip|' "$C"; expect 20 run a30 verify; restore_config
sed -i 's|https://example.com/mautic.zip|https://-example.com/mautic.zip|' "$C"; expect 20 run a30 verify; restore_config
sed -i "s/^ARTIFACT_SHA256=.*/ARTIFACT_SHA256=$(printf '%064d' 0)/" "$C"; expect 20 run a30 verify; restore_config
printf 'BACKUP_TARGET=\n' >> "$C"; expect 20 run a30 verify; restore_config
printf 'SEND_PASSWORD_EMAIL=yes\nEMAIL_RECIPIENT=bad..address@example.com\nSMTP_HOST=smtp.example.com\nSMTP_FROM=admin@example.com\n' >> "$C"; expect 20 run a30 verify; restore_config
printf 'SEND_PASSWORD_EMAIL=yes\nEMAIL_RECIPIENT=admin+install@example.com\nSMTP_HOST=smtp.example.com\nSMTP_FROM=admin@example.com\n' >> "$C"; expect 0 run a30 verify; restore_config
mkdir -p -m 755 "$T/etc/instances/demo"; expect 20 run a20 verify; rmdir "$T/etc/instances/demo" "$T/etc/instances" "$T/etc"
expect 0 test ! -e "$S"
mkdir -p "$T/app/demo"; expect 20 run a40 apply; rmdir "$T/app/demo" "$T/app"
# Model an interrupted first run: preserve its first credential.
mkdir -p -m 700 "$S" || exit 1
chmod 700 "$T/etc/instances/demo" || exit 1
(umask 077; openssl rand -hex 32 > "$S/DB_PASSWORD") || exit 1
partial_hash=$(sha256sum "$S/DB_PASSWORD") || exit 1
# The partial project supports selected modules, but never a full install.
expect 20 install_run
sed -i "s|/var/www/mautic-control|$T/control|g" "$T/project/lib/state.sh" || exit 1
# Seed a running session for isolated module tests.
mkdir -p -m 700 "$T/state/_host" || exit 1
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
chmod 600 "$T/state/_host/install-session"
for id in a10 a20 a30 a40; do expect 0 install_run --module "$id"; done
for id in a10 a20 a30 a40; do expect 0 test -f "$T/state/demo/$id.verified"; done
expect 0 run a40 verify
expect 0 test "$(sha256sum "$S/DB_PASSWORD")" = "$partial_hash"
expect 0 test "$(stat -c '%a:%u' "$S")" = 700:0
for name in DB_PASSWORD MAUTIC_ADMIN_PASSWORD; do
    expect 0 test "$(stat -c '%a:%u:%h' "$S/$name")" = 600:0:1
    expect 0 grep -Eq '^[a-f0-9]{64}$' "$S/$name"
done
# Compare hashes only; never output or log actual credentials.
first=$(sha256sum "$S/DB_PASSWORD") || exit 1
second=$(sha256sum "$S/MAUTIC_ADMIN_PASSWORD") || exit 1
expect 0 test "${first%% *}" != "${second%% *}"
expect 0 install_run --module a40
expect 0 test "$(sha256sum "$S/DB_PASSWORD")" = "$first"
expect 0 test "$(sha256sum "$S/MAUTIC_ADMIN_PASSWORD")" = "$second"
# Reject unsafe existing credentials rather than overwriting them.
chmod 644 "$S/DB_PASSWORD"; expect 20 run a40 verify; expect 20 run a40 apply; chmod 600 "$S/DB_PASSWORD"
expect 0 test "$(sha256sum "$S/DB_PASSWORD")" = "$first"
install -m 600 "$S/MAUTIC_ADMIN_PASSWORD" "$T/recovery-secret" || exit 1
rm "$S/MAUTIC_ADMIN_PASSWORD"; ln -s "$S/DB_PASSWORD" "$S/MAUTIC_ADMIN_PASSWORD"
expect 20 run a40 verify; expect 20 run a40 apply; rm "$S/MAUTIC_ADMIN_PASSWORD"
expect 10 run a40 verify
# After a40 has been verified, missing credentials require recovery, not regeneration.
expect 20 run a40 apply
expect 0 test ! -e "$S/MAUTIC_ADMIN_PASSWORD"
install -m 600 "$T/recovery-secret" "$S/MAUTIC_ADMIN_PASSWORD" || exit 1
expect 0 test "$(sha256sum "$S/DB_PASSWORD")" = "$first"
expect 0 test "$(sha256sum "$S/MAUTIC_ADMIN_PASSWORD")" = "$second"
expect 0 run a40 verify
expect 0 test ! -e "$T/apt-called"
# Logs must not contain either secret.
expect 1 grep -Fqf "$S/DB_PASSWORD" "$T/log/demo/install.log"
expect 1 grep -Fqf "$S/MAUTIC_ADMIN_PASSWORD" "$T/log/demo/install.log"
expect 0 cmp -s "$C" "$T/config-original"
printf 'PASS: %s group A checks (simulated host; real config, state and secret handling)\n' "$count"
