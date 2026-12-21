#!/usr/bin/env bats

@test "scheduled jobs serialize per instance and report failures and age" {
    run bash "$BATS_TEST_DIRNAME/test-group-e-jobs.sh"
    [ "$status" -eq 0 ]
}
