#!/usr/bin/env bats

@test "fresh publication is idempotent" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-recovery.sh" fresh
    [ "$status" -eq 0 ]
}

@test "publication recovers after missing digest record" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-recovery.sh" interrupted
    [ "$status" -eq 0 ]
}

@test "publication recovers after missing source record" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-recovery.sh" partial-record
    [ "$status" -eq 0 ]
}

@test "recovery rejects modified content" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-recovery.sh" tampered
    [ "$status" -eq 0 ]
}

@test "recovery requires successful Git fetch" {
    run bash "$BATS_TEST_DIRNAME/test-group-d-recovery.sh" fetch-failure
    [ "$status" -eq 0 ]
}
