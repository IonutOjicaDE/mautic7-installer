#!/usr/bin/env bats

setup() {
    source "$BATS_TEST_DIRNAME/../lib/php-update-policy.sh"
}

@test "APT may only change explicitly approved packages" {
    run mi_php_validate_simulation $'Inst php8.5-cli [1] (2)\nConf php8.5-cli (2)' php8.5-cli=2
    [ "$status" -eq 0 ]
    run mi_php_validate_simulation $'Inst php8.5-cli [1] (2)\nInst other (3)' php8.5-cli=2
    [ "$status" -ne 0 ]
}

@test "APT removals and unrelated configurations are rejected" {
    run mi_php_validate_simulation 'Remv old-package' php8.5-cli=2
    [ "$status" -ne 0 ]
    run mi_php_validate_simulation 'Conf other-package (3)' php8.5-cli=2
    [ "$status" -ne 0 ]
}
