#!/bin/bash
# Root-only isolated test; never writes production directories.
set -u -o pipefail
[[ $EUID == 0 ]] || { echo 'Run as root in a disposable environment'; exit 77; }
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$BASE/lib/module.sh" || exit 1
T=$(mktemp -d /root/mautic-lib-test.XXXXXXXX) || exit 1
trap 'rm -rf -- "$T"' EXIT
count=0
expect() {
    local expected=$1 rc; shift
    if "$@"; then rc=0; else rc=$?; fi
    [[ $rc == "$expected" ]] || { printf 'FAIL expected %s got %s: %s\n' "$expected" "$rc" "$1" >&2; exit 1; }
    count=$((count+1))
}
assert() { [[ $1 == "$2" ]]; }
mkdir -m 700 "$T/config"
C=$T/config/install.conf
(umask 077; cat > "$C" <<CONF
INSTANCE_ID=demo
DOMAIN=m.example.com
MAUTIC_VERSION=7.2.4-security.1
ARTIFACT_URL=https://example.com/mautic.zip
ARTIFACT_SHA256=$(printf '%064d' 0)
CONF
)
expect 0 mi_config_load "$C"
expect 0 mi_config_validate demo
expect 0 assert "${MI_CONFIG[PHP_VERSION]}" 8.5
expect 1 mi_config_validate wrong
chmod 644 "$C"; expect 1 mi_config_load "$C"; chmod 600 "$C"
ln -s "$C" "$T/config/link"; expect 1 mi_config_load "$T/config/link"
cp "$C" "$T/config/duplicate"; chmod 600 "$T/config/duplicate"; echo DOMAIN=other.example.com >> "$T/config/duplicate"
expect 1 mi_config_load "$T/config/duplicate"
cp "$C" "$T/config/bad"; chmod 600 "$T/config/bad"; printf 'UNKNOWN=oops\n' >> "$T/config/bad"
expect 1 mi_config_load "$T/config/bad"
cp "$C" "$T/config/nul"; chmod 600 "$T/config/nul"; printf '\000' >> "$T/config/nul"
expect 1 mi_config_load "$T/config/nul"
cp "$C" "$T/config/literal"; chmod 600 "$T/config/literal"; printf 'BACKUP_TARGET=$(touch %s/owned)\n' "$T" >> "$T/config/literal"
expect 0 mi_config_load "$T/config/literal"
expect 1 mi_config_validate demo
expect 0 test ! -e "$T/owned"
expect 10 mi_state_status "$T/state" a10
expect 0 test ! -e "$T/state"
expect 0 mi_state_init "$T/state"
expect 0 mi_state_mark_verified "$T/state" a10
expect 0 mi_state_status "$T/state" a10
printf 'invalid\n' > "$T/state/a10.verified"
expect 20 mi_state_status "$T/state" a10
expect 0 mi_state_invalidate "$T/state" a10
expect 10 mi_state_status "$T/state" a10
expect 0 mi_secret_generate "$T/secrets" DB_PASSWORD
first=$(mi_secret_get "$T/secrets" DB_PASSWORD) || exit 1
expect 0 assert "${#first}" 64
expect 0 mi_secret_generate "$T/secrets" DB_PASSWORD
expect 0 assert "$(mi_secret_get "$T/secrets" DB_PASSWORD)" "$first"
expect 1 mi_secret_generate "$T/secrets" ../bad
expect 1 mi_secret_create "$T/secrets" MULTILINE <<< $'a\nb'
expect 0 test ! -e "$T/secrets/MULTILINE"
chmod 644 "$T/secrets/DB_PASSWORD"; expect 1 mi_secret_get "$T/secrets" DB_PASSWORD; chmod 600 "$T/secrets/DB_PASSWORD"
expect 0 mi_log_init "$T/log/install.log"
expect 0 mi_log_register_secret "$first"
expect 0 mi_log INFO "secret=$first"
expect 1 grep -Fq "$first" "$T/log/install.log"
expect 0 grep -Fq '[REDACTED]' "$T/log/install.log"
MI_LOCK_PATH=$T/lock/install.lock
MI_BACKUP_HOST_PATH=$T/backup
export TEST_BACKUP_HOST_PATH=$MI_BACKUP_HOST_PATH
expect 0 mi_lock_acquire
# Same inherited file description may be used by a child.
expect 0 bash -c 'source "$1/lib/common.sh"; MI_LOCK_PATH=$2; MI_BACKUP_HOST_PATH=$TEST_BACKUP_HOST_PATH; mi_lock_acquire' _ "$BASE" "$MI_LOCK_PATH"
# Independent contender must fail, even though its parent still holds the FD.
expect 1 env -u MI_LOCK_FD bash -c 'source "$1/lib/common.sh"; MI_LOCK_PATH=$2; mi_lock_acquire' _ "$BASE" "$MI_LOCK_PATH"
expect 1 env -u MI_BACKUP_HOST_FD bash -c 'source "$1/lib/common.sh"; MI_BACKUP_HOST_PATH=$TEST_BACKUP_HOST_PATH; mi_backup_host_lock_acquire -s' _ "$BASE"
expect 0 mi_lock_release
(
    expect 0 mi_backup_host_lock_acquire -s
    expect 0 env -u MI_BACKUP_HOST_FD bash -c 'source "$1/lib/common.sh"; MI_BACKUP_HOST_PATH=$TEST_BACKUP_HOST_PATH; mi_backup_host_lock_acquire -s' _ "$BASE"
    expect 1 env -u MI_BACKUP_HOST_FD bash -c 'source "$1/lib/common.sh"; MI_LOCK_PATH=$2; MI_BACKUP_HOST_PATH=$TEST_BACKUP_HOST_PATH; mi_lock_acquire' _ "$BASE" "$MI_LOCK_PATH"
) || exit 1
expect 0 mi_lock_acquire
expect 0 mi_lock_release
# Test actual dispatcher with isolated storage via an explicit test shim.
cat > "$T/module.sh" <<'MOD'
#!/bin/bash
set -u -o pipefail
source "$BASE/lib/module.sh" || exit 1
MI_LOCK_PATH=$T/lock/install.lock
MI_BACKUP_HOST_PATH=$TEST_BACKUP_HOST_PATH
# The dispatcher unit test supplies a running session without host state.
mi_install_session_status() { return 0; }
mi_install_live_exists() { return 1; }
mi_state_init() { MI_STATE_DIR=$T/module-state; MI_LOG_DIR=$T/module-log; mi_ensure_private_dir "$MI_STATE_DIR"; }
check() { [[ ! -e $T/check-fail ]]; }
verify() { [[ -e $T/verify-error ]] && return 20; [[ -e $T/desired ]] && return 0; return 10; }
apply() { [[ -e $T/apply-fail ]] && return 1; printf 'applied\n' >> "$T/count" || return 1; [[ -e $T/post-fail ]] || touch "$T/desired"; return 0; }
mi_module_main b50 "$@"
MOD
export BASE T
run_module() { bash "$T/module.sh" "$1" --config "$C" --instance demo; }
expect 10 run_module verify
expect 0 run_module check
expect 0 test ! -e "$T/module-state"
touch "$T/check-fail"; expect 20 run_module apply; rm "$T/check-fail"
touch "$T/verify-error"; expect 20 run_module apply; rm "$T/verify-error"
expect 0 test ! -e "$T/count"
touch "$T/apply-fail"; expect 20 run_module apply; rm "$T/apply-fail"
expect 10 mi_state_status "$T/module-state" b50
touch "$T/post-fail"; expect 20 run_module apply; rm "$T/post-fail"
expect 10 mi_state_status "$T/module-state" b50
expect 0 run_module apply
expect 0 mi_state_status "$T/module-state" b50
expect 0 run_module apply
expect 0 assert "$(wc -l < "$T/count")" 2
printf 'PASS: %s checks\n' "$count"
