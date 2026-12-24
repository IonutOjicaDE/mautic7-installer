#!/usr/bin/env bats

setup() {
    export MI_TEST_ROOT="$BATS_TEST_TMPDIR"
    export MI_TEST_REPO
    MI_TEST_REPO=$(cd -- "$BATS_TEST_DIRNAME/.." && pwd -P)
    mkdir -p "$MI_TEST_ROOT/state"
}

verify_plugin_fixture() {
    bash -u -c '
        source "$MI_TEST_REPO/lib/module.sh" || exit 1
        source "$MI_TEST_REPO/lib/group-d.sh" || exit 1
        MI_STATE_DIR="$MI_TEST_ROOT/state"
        mi_c_record_status() {
            case "$1" in
                d20-filesystem-queue) return "$MI_TEST_RECORD_STATUS";;
                d20-filesystem-queue-digest) [[ $2 == fixture-digest ]];;
                *) return 20;;
            esac
        }
        mi_safe_path() { return 0; }
        mi_d_digest() { printf "%s\n" fixture-digest; }
        mi_d_source_verify filesystem-queue aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$MI_TEST_ROOT/plugin" 1.1.0
    '
}

@test "uninstalled plugin returns missing under nounset" {
    export MI_TEST_RECORD_STATUS=10
    run verify_plugin_fixture
    [ "$status" -eq 10 ]
}

@test "recorded plugin verifies under nounset" {
    export MI_TEST_RECORD_STATUS=0
    touch "$MI_TEST_ROOT/state/d20-filesystem-queue-digest"
    mkdir -p "$MI_TEST_ROOT/plugin/Config"
    printf "'version' => '1.1.0'\n" > "$MI_TEST_ROOT/plugin/Config/config.php"
    run verify_plugin_fixture
    [ "$status" -eq 0 ]
}

@test "incomplete unrecorded plugin requires replacement" {
    export MI_TEST_RECORD_STATUS=10
    mkdir -p "$MI_TEST_ROOT/plugin"
    run verify_plugin_fixture
    [ "$status" -eq 10 ]
}
