#!/bin/bash
# Integration test with fake modules and isolated paths; no host provisioning.
set -u -o pipefail
[[ $EUID == 0 ]] || { echo 'Run as root in a disposable environment'; exit 77; }
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
T=$(mktemp -d /root/mautic-orchestrator.XXXXXXXX) || exit 1
trap 'rm -rf -- "$T"' EXIT
export T
mkdir -m 700 "$T/config" "$T/project" "$T/project/modules" || exit 1
cp -r "$BASE/lib" "$T/project/" || exit 1
cp "$BASE/install.sh" "$T/project/" || exit 1
cp -r "$BASE/config" "$T/project/" || exit 1
# Substitute only fixed paths in the disposable test copy.
sed -i "s|/var/lib/mautic-installer|$T/state|g" "$T/project/install.sh" "$T/project/lib/module.sh"
sed -i "s|/var/log/mautic-installer|$T/log|g" "$T/project/lib/module.sh"
sed -i "s|/run/mautic-installer/install.lock|$T/lock/install.lock|g" "$T/project/lib/common.sh"
M=$T/project/modules/manifest.conf
cat > "$M" <<'MAN'
a10|a10-preflight.sh|always|-
a20|a20-config.sh|always|a10
a30|a30-validate.sh|always|a20
b10|b10-base.sh|always|a30
c60|c60-tls.sh|tls|b10
d30|d30-ses.sh|ses|b10
f40|f40-summary.sh|always|b10,c60,d30
MAN
C=$T/config/install.conf
(umask 077; cat > "$C" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=$(printf '%064d' 0)
TLS_MODE=disabled
CONF
)
while IFS='|' read -r id name gate deps; do
    cat > "$T/project/modules/$name" <<'MOD'
#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
id=${0##*/}; id=${id%%-*}
check() { [[ ! -e $T/check-fail-$id ]]; }
apply() { [[ ! -e $T/apply-fail-$id ]] || return 1; printf '%s\n' "$id" >> "$T/applied" || return 1; touch "$T/desired-$id"; }
verify() { [[ -e $T/desired-$id ]] && return 0; return 10; }
mi_module_main "$id" "$@"
MOD
done < "$M"
count=0
expect() {
    local want=$1 got; shift
    "$@" > "$T/output" 2>&1; got=$?
    if [[ $want != "$got" ]]; then cat "$T/output"; printf 'FAIL expected %s got %s: %s\n' "$want" "$got" "$*" >&2; exit 1; fi
    count=$((count+1))
}
run() { bash "$T/project/install.sh" --instance demo --config "$C" "$@"; }
assert() { [[ $1 == "$2" ]]; }
expect 0 bash "$T/project/install.sh" --list
expect 0 run --plan
expect 0 run --status
expect 0 run --check
expect 0 test ! -e "$T/state"
expect 0 test ! -e "$T/lock"
expect 2 run --module d30
expect 2 run --module a99
expect 2 run --resume --check
mv "$T/project/modules/f40-summary.sh" "$T/f40"
expect 20 run
expect 0 test ! -e "$T/lock"
mv "$T/f40" "$T/project/modules/f40-summary.sh"
# Initial check failure stops before any module apply.
touch "$T/check-fail-a10"
expect 20 run
expect 0 test ! -e "$T/applied"
rm "$T/check-fail-a10"
# Standalone execution requires prior dependencies to hold.
expect 20 run --module b10
expect 0 test ! -e "$T/applied"
# Failure midway preserves earlier verified stages and prevents later changes.
touch "$T/apply-fail-b10"
expect 20 run
expect 0 assert "$(cat "$T/applied")" $'a10\na20\na30'
expect 0 test ! -e "$T/desired-f40"
rm "$T/apply-fail-b10"
expect 0 run --resume
expect 0 assert "$(cat "$T/applied")" $'a10\na20\na30\nb10\nf40'
expect 0 test ! -e "$T/desired-c60"
expect 0 test ! -e "$T/desired-d30"
expect 0 run
expect 0 assert "$(wc -l < "$T/applied")" 5
# Drift of completed stage blocks resume before applying anything.
rm "$T/desired-a20"
expect 20 run --resume
expect 0 assert "$(wc -l < "$T/applied")" 5
expect 20 run --from b10
expect 0 run --module a20
expect 0 run --from b10
# Invalid marker and dependency ordering are rejected.
printf 'bad\n' > "$T/state/demo/b10.verified"
expect 20 run --resume
printf 'a99|a99-bad.sh|always|f99\n' >> "$M"
expect 2 run --plan
printf 'PASS: %s orchestrator checks\n' "$count"
