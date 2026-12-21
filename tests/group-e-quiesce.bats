#!/usr/bin/env bats

@test "backup coordinates jobs and queues and rejects incomplete drains" {
    run bash "$BATS_TEST_DIRNAME/test-group-e-quiesce.sh"
    [ "$status" -eq 0 ]
}
