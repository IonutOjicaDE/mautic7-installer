#!/usr/bin/env bats

@test "plugin CLI failure requires a successful retry" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-cli.sh"
    [ "$status" -eq 0 ]
}
