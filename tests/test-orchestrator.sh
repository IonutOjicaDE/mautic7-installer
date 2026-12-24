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
sed -i "s|/var/lib/mautic-installer|$T/state|g; s|/etc/mautic-installer/instances|$T/instances|g" "$T/project/install.sh" "$T/project/lib/module.sh"
sed -i "s|/var/log/mautic-installer|$T/log|g" "$T/project/install.sh" "$T/project/lib/module.sh"
sed -i "s|/var/www/mautic-control|$T/control-root|g; s|/var/www/mautic|$T/app|g; s|/var/www/html|$T/html|g; s|/var/www|$T/www|g; s|/opt/mautic|$T/opt|g" "$T/project/lib/state.sh"
sed -i "s|/run/mautic-installer/install.lock|$T/lock/install.lock|g; s|/var/backups/mautic|$T/backup|g" "$T/project/lib/common.sh"
sed -i "s|/root/mautic-restore|$T/recovery-inbox|g" "$T/project/lib/recover-host.sh"
M=$T/project/modules/manifest.conf
cat > "$M" <<'MAN'
a10|a10-preflight.sh|always|-
a20|a20-config.sh|always|a10
a30|a30-validate.sh|always|a20
b10|b10-base.sh|always|a30
c60|c60-tls.sh|tls|b10
d30|d30-ses.sh|ses|b10
d40|d40-sns.sh|sns|b10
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
expect 2 run --module d40
aws_inputs=$T/instances/demo/secrets
mkdir -p -m 700 "$aws_inputs"
printf 'fixture-key\n' > "$aws_inputs/SES_ACCESS_KEY_ID"
printf 'manual topic fixture\n' > "$aws_inputs/SNS_TOPIC_ARN"
chmod 600 "$aws_inputs/"*
expect 0 run --plan
grep -Eq '^d30 .*disabled$' "$T/output" || exit 1
grep -Eq '^d40 .*unrecorded$' "$T/output" || exit 1
printf 'fixture-secret\n' > "$aws_inputs/SES_SECRET_ACCESS_KEY"
chmod 600 "$aws_inputs/SES_SECRET_ACCESS_KEY"
expect 0 run --plan
grep -Eq '^d30 .*unrecorded$' "$T/output" || exit 1
rm -- "$aws_inputs/"*
expect 2 run --module a99
expect 2 run --resume --check
# A missing or empty backup directory is displayed before a new installation.
expect 20 run <<< ''
grep -Fq "No valid backups found in $T/recovery-inbox" "$T/output" || exit 1
grep -Fq 'Continue with a new installation?' "$T/output" || exit 1
expect 0 test ! -e "$T/lock"
mkdir -m 700 "$T/recovery-inbox" || exit 1
expect 20 run <<< n
expect 0 test ! -e "$T/state"
mv "$T/project/modules/f40-summary.sh" "$T/f40"
expect 20 run <<< y
expect 0 test ! -e "$T/lock"
mv "$T/f40" "$T/project/modules/f40-summary.sh"
# An existing application without a running session must be refused.
mkdir -p "$T/app/demo" || exit 1
expect 20 run
expect 0 test ! -e "$T/applied"
rmdir "$T/app/demo" "$T/app" || exit 1
expect 20 run --resume
# A session belonging to another instance cannot be adopted.
mkdir -p -m 700 "$T/state/_host" || exit 1
printf 'schema=1 instance=other phase=running\n' > "$T/state/_host/install-session"
chmod 600 "$T/state/_host/install-session"
expect 20 run
rm -- "$T/state/_host/install-session" || exit 1
# Initial check failure stops before any module apply.
touch "$T/check-fail-a10"
expect 20 run <<< y
expect 0 test ! -e "$T/applied"
rm "$T/check-fail-a10"
# Standalone execution requires prior dependencies to hold.
expect 20 run --module b10
expect 0 test ! -e "$T/applied"
# Failure midway preserves earlier verified stages and prevents later changes.
touch "$T/apply-fail-b10"
expect 20 run <<< y
timing_log=$T/log/demo/install.log
failed_run=$(sed -nE 's/^module_timing event=end time_unix=[^ ]+ run_id=([^ ]+) call=[0-9]+ module=b10 action=apply requested_by=b10 duration_ms=[0-9]+ exit_code=20$/\1/p' "$timing_log" | tail -n 1)
[[ -n $failed_run ]] || exit 1
grep -Eq "^module_timing event=start .* run_id=$failed_run call=[0-9]+ module=b10 action=apply requested_by=b10$" "$timing_log" || exit 1
grep -Eq "^module_timing event=end .* run_id=$failed_run call=[0-9]+ module=a10 action=verify requested_by=b10 duration_ms=[0-9]+ exit_code=0$" "$timing_log" || exit 1
expect 0 assert "$(cat "$T/applied")" $'a10\na20\na30'
expect 0 test ! -e "$T/desired-f40"
rm "$T/apply-fail-b10"
# A running session takes precedence over an existing application directory.
mkdir -p "$T/app/demo" || exit 1
expect 20 bash "$T/project/install.sh" <<< ''
grep -Fq 'New installation in progress: demo.' "$T/output" || exit 1
grep -Fq 'Stop (default)' "$T/output" || exit 1
grep -Fq "No valid backups found in $T/recovery-inbox" "$T/output" || exit 1
expect 0 assert "$(cat "$T/applied")" $'a10\na20\na30'
cp "$C" "$T/config/different.conf" || exit 1
expect 20 bash "$T/project/install.sh" --instance demo --config "$T/config/different.conf" --resume
expect 0 bash "$T/project/install.sh" <<< 1
resumed_run=$(sed -nE 's/^module_timing event=end time_unix=[^ ]+ run_id=([^ ]+) call=[0-9]+ module=b10 action=apply requested_by=b10 duration_ms=[0-9]+ exit_code=0$/\1/p' "$timing_log" | tail -n 1)
[[ -n $resumed_run && $resumed_run != "$failed_run" ]] || exit 1
grep -Fq "run_id=$failed_run " "$timing_log" || exit 1
rmdir "$T/app/demo" "$T/app" || exit 1
expect 0 assert "$(cat "$T/applied")" $'a10\na20\na30\nb10\nf40'
expect 0 test ! -e "$T/desired-c60"
expect 0 test ! -e "$T/desired-d30"
expect 20 run
expect 20 run --resume
expect 20 bash "$T/project/modules/a20-config.sh" apply --instance demo --config "$C"
expect 20 run --module a20
expect 20 run --from b10
expect 0 assert "$(wc -l < "$T/applied")" 5
# Independent interrupted-session fixture for drift checks.
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
# Drift of completed stage blocks resume before applying anything.
rm "$T/desired-a20"
expect 20 run --resume
expect 0 assert "$(wc -l < "$T/applied")" 5
expect 20 run --from b10
expect 0 run --module a20
expect 0 run --from b10
# The targeted run above included f40 and completed the fixture again.
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
# Exercise the real f40 activation transaction with isolated service and SMTP fixtures.
mkdir -p -m 755 "$T/control-root/demo" || exit 1
rm -- "$T/state/demo/f40.verified" || exit 1
cat > "$T/project/modules/f40-summary.sh" <<'MOD'
#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-f.sh" || exit 1
mi_f_paths() {
    MI_C_CONTROL=$T/control-root/demo
    MI_F_LIVE_TEXT='schema=1 instance=demo live=yes'
    MI_F_MAIL_RECEIPT=$MI_STATE_DIR/f40-email-receipt
    MI_CONFIG[SEND_PASSWORD_EMAIL]=yes
}
mi_f_cleanup_verify() { [[ ! -e $T/fail-f40-health ]]; }
mi_f_summary_text() { printf 'fixture summary\n'; }
mi_f_mail_policy() { return 0; }
mi_f_email_expected() { printf 'schema=1 email=yes fixture=accepted'; }
mi_f_email_send() { printf 'accepted\n' >> "$T/sends"; }
mi_state_mark_verified() {
    [[ ! -e $T/fail-f40-marker ]] || return 1
    printf 'schema=1\nmodule=%s\nverified_at=2026-01-01T00:00:00Z\n' "$2" |
        mi_atomic_write "$1/$2.verified"
}
mv() {
    if [[ ${!#} != "$T/control-root/demo/live" ]]; then command mv "$@"; return $?; fi
    [[ ! -e $T/fail-before-live ]] || return 1
    command mv "$@" || return 1
    if [[ -e $T/interrupt-after-live ]]; then kill -KILL "$BASHPID"; fi
}
check() { mi_f_paths && mi_f_summary_check; }
apply() { mi_f_paths && mi_f_summary_apply; }
verify() { mi_f_paths && mi_f_summary_verify; }
publish() { mi_f_publish_live; }
mi_module_main f40 "$@"
MOD
touch "$T/fail-f40-marker"
expect 20 run --module f40
expect 0 test ! -e "$T/control-root/demo/live"
expect 0 test ! -e "$T/state/demo/f40.verified"
receipt=$(sha256sum "$T/state/demo/f40-email-receipt") || exit 1
rm -- "$T/fail-f40-marker"
touch "$T/fail-before-live"
expect 20 run --resume
expect 0 test ! -e "$T/control-root/demo/live"
expect 0 test -f "$T/state/demo/f40.verified"
rm -- "$T/fail-before-live"
touch "$T/interrupt-after-live"
expect 20 run --resume
expect 0 test -f "$T/control-root/demo/live"
expect 0 test -f "$T/state/demo/f40.verified"
live=$(sha256sum "$T/control-root/demo/live") || exit 1
rm -- "$T/interrupt-after-live"
expect 20 run --resume
expect 0 assert "$(wc -l < "$T/sends")" 1
expect 0 assert "$(sha256sum "$T/state/demo/f40-email-receipt")" "$receipt"
expect 0 assert "$(sha256sum "$T/control-root/demo/live")" "$live"
touch "$T/fail-f40-health"
expect 20 run --module f40
expect 0 assert "$(sha256sum "$T/control-root/demo/live")" "$live"
rm -- "$T/fail-f40-health"
# Reset only the disposable fixture for independent targeted recovery tests.
rm -- "$T/control-root/demo/live" || exit 1
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
# f30's targeted recovery bypasses the early resume check for a recorded stage.
sed -i '/^f40|/i f30|f30-cleanup.sh|always|b10' "$M" || exit 1
cat > "$T/project/modules/f30-cleanup.sh" <<'MOD'
#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-f.sh" || exit 1
mi_f_health_verify() { return 0; }
check() { mi_f_cleanup_check; }
apply() { mi_f_cleanup_apply; }
verify() { mi_f_cleanup_verify; }
mi_module_main f30 "$@"
MOD
expect 0 run --module f30
orphan=$T/state/demo/.tmp.fixture
install -m 644 /dev/null "$orphan" || exit 1
expect 20 run --module f30
expect 0 test -f "$orphan"
chmod 600 "$orphan" || exit 1
expect 20 run --resume
expect 0 test -f "$orphan"
expect 0 run --module f30
expect 0 test ! -e "$orphan"
expect 0 run --resume
expect 0 test -f "$T/control-root/demo/live"
rm -- "$T/control-root/demo/live" || exit 1
# An invalid registry blocks a full install and plugin-dependent repairs only.
sed -i '/^d30|/i d20|d20-plugins.sh|always|b10\nd21|d21-plugin-dependent.sh|always|d20' "$M" || exit 1
cp "$T/project/modules/b10-base.sh" "$T/project/modules/d20-plugins.sh" || exit 1
cp "$T/project/modules/b10-base.sh" "$T/project/modules/d21-plugin-dependent.sh" || exit 1
cp "$T/project/config/plugins.json" "$T/plugins.json" || exit 1
printf 'malformed registry\n' > "$T/project/config/plugins.json"
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
expect 0 run --module b10
expect 2 run --module d20
expect 2 run --module d21
expect 2 run --check
expect 2 run
expect 0 test ! -e "$T/desired-d20"
expect 0 test ! -e "$T/desired-d21"
mv "$T/plugins.json" "$T/project/config/plugins.json" || exit 1
# An active c80 repair verifies the application and writes only the missing marker.
sed -i '/^d20|/i c80|c80-set-permissions.sh|always|b10' "$M" || exit 1
cp "$BASE/modules/c80-set-permissions.sh" "$T/project/modules/" || exit 1
cat >> "$T/project/lib/group-c.sh" <<'STUB'
mi_c_paths() {
    MI_C_CONTROL=$T/control-root/demo
    MI_C_READY_TEXT='schema=1 instance=demo ready=yes'
    MI_C_INSTALL_TEXT='fixture'
    MI_C_UID=987 MI_C_GID=987
}
mi_c_public_dir_status() { [[ -d $1 ]]; }
mi_c_record_status() { [[ $1 == c70.complete ]]; }
mi_c_identity_status() { return 0; }
mi_c_deploy_verify() { return 0; }
mi_c_install_verify() { return 0; }
mi_c_archive() { [[ $1 == permissions && $5 == sealed && ! -e $T/c80-unsealed ]]; }
mi_c_login_probe() { [[ ! -e $T/c80-login-failed ]]; }
mi_c_web_verify() { mi_c_control_status; }
mi_c_tls_verify() { return 0; }
mi_c_permissions_apply() { touch "$T/c80-apply-called"; return 1; }
STUB
sed -i 's/^TLS_MODE=disabled$/TLS_MODE=production/' "$C" || exit 1
printf 'schema=1 instance=demo phase=complete\n' > "$T/state/_host/install-session"
umask 022
printf 'schema=1 instance=demo live=yes\n' > "$T/control-root/demo/live"
printf 'schema=1 instance=demo ready=yes\n' > "$T/control-root/demo/ready"
chmod 644 "$T/control-root/demo/"{live,ready}
activation=$(stat -c '%i %y' "$T/control-root/demo/"{live,ready}) || exit 1
expect 20 run --module c50
expect 20 run --module c60
expect 0 test ! -e "$T/state/demo/c80.verified"
touch "$T/c80-login-failed"
expect 20 run --module c80
expect 0 test ! -e "$T/state/demo/c80.verified"
rm -- "$T/c80-login-failed"
mv -- "$T/state/demo/f40.verified" "$T/f40-verified" || exit 1
expect 20 run --module c80
expect 0 test ! -e "$T/state/demo/c80.verified"
mv -- "$T/f40-verified" "$T/state/demo/f40.verified" || exit 1
expect 0 run --module c80
expect 0 grep -qx 'module=c80' "$T/state/demo/c80.verified"
marker=$(stat -c '%i %y' "$T/state/demo/c80.verified") || exit 1
expect 0 run --module c80
expect 0 assert "$(stat -c '%i %y' "$T/state/demo/c80.verified")" "$marker"
printf 'malformed\n' > "$T/state/demo/c80.verified"
expect 20 run --module c80
expect 0 grep -qx malformed "$T/state/demo/c80.verified"
expect 0 test ! -e "$T/c80-apply-called"
expect 0 assert "$(stat -c '%i %y' "$T/control-root/demo/"{live,ready})" "$activation"
rm -- "$T/control-root/demo/"{live,ready}
rm -- "$T/state/demo/c80.verified"
sed -i 's/^TLS_MODE=production$/TLS_MODE=disabled/' "$C" || exit 1
printf 'schema=1 instance=demo phase=running\n' > "$T/state/_host/install-session"
# Invalid marker and dependency ordering are rejected.
printf 'bad\n' > "$T/state/demo/b10.verified"
expect 20 run --resume
printf 'a99|a99-bad.sh|always|f99\n' >> "$M"
expect 2 run --plan
printf 'PASS: %s orchestrator checks\n' "$count"
