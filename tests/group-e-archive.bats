#!/usr/bin/env bats

@test "SQL streams and application archive excludes only regenerable paths" {
    run bash "$BATS_TEST_DIRNAME/test-group-e-archive.sh"
    [ "$status" -eq 0 ]
}
