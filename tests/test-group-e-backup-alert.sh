#!/bin/bash
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
export T
mkdir -p "$T/lib" "$T/state/demo/backup-alerts" "$T/control/demo"
sed "s|/var/lib/mautic-installer|$T/state|; s|/var/www/mautic-control|$T/control|; s|\$EUID == 0|1 == 1|" \
    "$BASE/lib/group-e-backup-alert.sh" > "$T/lib/alert.sh"
cat > "$T/lib/module.sh" <<'STUB'
MI_LIB_DIR=$T/lib
mi_valid_instance() { [[ $1 == demo ]]; }
mi_safe_path() { [[ ! -L $1 ]]; }
mi_private_dir() { [[ -d $1 ]]; }
mi_private_file() { [[ -f $1 && ! -L $1 ]]; }
mi_atomic_write() { cat > "$1.tmp" && mv -fT -- "$1.tmp" "$1"; }
mi_config_load() {
    declare -gA MI_CONFIG=([SMTP_HOST]=smtp.example [SMTP_PORT]=587 [SMTP_SECURITY]=starttls
        [SMTP_FROM]=a@example.com [EMAIL_RECIPIENT]=b@example.com)
}
mi_config_smtp_validate() { return 0; }
mi_secret_get() { printf 'fixture-value\n'; }
mi_error() { echo "$*" >&2; return 1; }
flock() { return 0; }
systemctl() { if [[ $1 == show ]]; then echo "${MOCK_SERVICE:-inactive}"; fi; }
stat() { printf '%s\n' "$MOCK_LIVE"; }
date() { if [[ $1 == +%s ]]; then echo "$MOCK_NOW"; else command date "$@"; fi; }
timeout() {
    if [[ ${MOCK_SMTP_FAIL:-no} == before-submit ]]; then cat >/dev/null; return 10; fi
    tail -n 2 | paste -sd ' ' >> "$T/sends"
    [[ ${MOCK_SMTP_FAIL:-no} != yes ]]
}
STUB
printf 'exit 0\n' > "$T/lib/group-e-backup.sh"
alert() { bash "$T/lib/alert.sh" "$1" demo; }
expect_failure() {
    local rc=0
    alert "$1" || rc=$?
    [[ $rc == 1 ]]
}
printf 'schema=1 instance=demo live=yes\n' > "$T/control/demo/live"
state=$T/state/demo/backup-alerts
export MOCK_LIVE=$((20000 * 86400)) MOCK_NOW=$((20000 * 86400 + 8400))
export INVOCATION_ID=00000000000000000000000000000001
alert start
MOCK_SERVICE=activating alert check
[[ ! -e $T/sends ]]
SERVICE_RESULT=exit-code expect_failure finish
expect_failure check
[[ $(wc -l < "$T/sends") == 1 && -f $state/20000.receipt ]]
grep -q ' failed$' "$T/sends"

MOCK_NOW=$((20002 * 86400 + 8400))
alert start
SERVICE_RESULT=success alert finish
expect_failure check
alert check
[[ $(wc -l < "$T/sends") == 2 && -f $state/20001.receipt && -f $state/20002.ok ]]
grep -q ' missed$' "$T/sends"

MOCK_NOW=$((20003 * 86400 + 8400))
MOCK_SMTP_FAIL=yes expect_failure check
expect_failure check
[[ $(wc -l < "$T/sends") == 3 && -f $state/20003.intent && ! -e $state/20003.receipt ]]
MOCK_NOW=$((20004 * 86400 + 8400))
MOCK_SMTP_FAIL=before-submit expect_failure check
[[ ! -e $state/20004.intent ]]
expect_failure check
[[ $(wc -l < "$T/sends") == 4 && -f $state/20004.receipt ]]
rm "$T/control/demo/live"
alert initial-failed
alert initial-failed
[[ $(wc -l < "$T/sends") == 5 && -f $state/initial.receipt ]]
printf 'Backup alert failure, missed-run and deduplication scenarios passed\n'
