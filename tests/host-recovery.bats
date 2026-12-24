#!/usr/bin/env bats

@test "fresh host recovery binds the selected backup and gates import and activation" {
    run bash "$BATS_TEST_DIRNAME/test-host-recovery.sh"
    [ "$status" -eq 0 ] || { printf '%s\n' "$output"; false; }
}
