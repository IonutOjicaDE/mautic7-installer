#!/bin/bash
# Verify plugin CLI failures leave the module eligible for retry.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
export MI_LIB_DIR=$BASE/lib
source "$BASE/lib/module.sh"
source "$BASE/lib/group-d.sh"
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
MI_APP_DIR=$T/app
MI_STATE_DIR=$T/state
mkdir -p "$MI_STATE_DIR"
mi_c_permissions_verify() { return 0; }
mi_private_file() { [[ -f $1 && ! -L $1 ]]; }
mi_d_registry() { printf 'filesystem-queue|example/repo|commit|QueueBundle|1.1.0\n'; }
mi_d_source_verify() { return 0; }
mi_d_compatibility() { [[ ${FAIL_COMPATIBILITY:-no} != yes ]]; }
mi_d_install_one() { return 0; }
mi_c_record_status() {
    [[ -e $MI_STATE_DIR/$1 ]] || return 10
    [[ $(cat "$MI_STATE_DIR/$1") == "$2" ]] || return 20
}
mi_c_record() { printf '%s\n' "$2" > "$MI_STATE_DIR/$1"; }
mi_c_php() {
    printf '%s\n' "$2" >> "$T/calls"
    [[ $2 != "${FAIL_COMMAND:-none}" ]]
}
expect_status() {
    local expected=$1 actual
    shift
    if "$@"; then actual=0; else actual=$?; fi
    [[ $actual == "$expected" ]] || { echo "Expected $expected, got $actual: $*" >&2; exit 1; }
}
expect_status 10 mi_d_plugins_verify
FAIL_COMPATIBILITY=yes expect_status 20 mi_d_plugins_verify
FAIL_COMMAND=mautic:plugins:reload expect_status 1 mi_d_plugins_apply
expect_status 10 mi_d_plugins_verify
FAIL_COMMAND=cache:clear expect_status 1 mi_d_plugins_apply
expect_status 10 mi_d_plugins_verify
expect_status 0 mi_d_plugins_apply
expect_status 0 mi_d_plugins_verify
printf 'schema=1 registry=%064d\n' 0 > "$MI_STATE_DIR/d20-plugins-ready"
expect_status 10 mi_d_plugins_verify
expect_status 0 mi_d_plugins_apply
expect_status 0 mi_d_plugins_verify
touch "$MI_STATE_DIR/d20-other-digest"
expect_status 20 mi_d_plugins_verify
expect_status 1 mi_d_plugins_apply
rm -- "$MI_STATE_DIR/d20-other-digest"
printf 'corrupt\n' > "$MI_STATE_DIR/d20-plugins-ready"
expect_status 20 mi_d_plugins_verify
echo 'Group D CLI recovery scenarios passed'
