#!/usr/bin/env bats

@test "Group D configuration is idempotent and handles failures without leaking secrets" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-config.sh"
    [ "$status" -eq 0 ]
}
