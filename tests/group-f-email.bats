#!/usr/bin/env bats

setup() {
    MI_LIB_DIR="$BATS_TEST_DIRNAME/../lib"
    source "$MI_LIB_DIR/common.sh"
    source "$MI_LIB_DIR/group-f.sh"
    declare -gA MI_CONFIG=([SEND_PASSWORD_EMAIL]=yes)
    MI_F_MAIL_RECEIPT="$BATS_TEST_TMPDIR/receipt"
    mi_f_mail_policy() { return 0; }
    mi_f_email_expected() { printf 'test-intent'; }
    mi_f_email_send() { touch "$BATS_TEST_TMPDIR/sent"; }
}

@test "intent without receipt never sends again" {
    mi_c_record_status() { [[ $1 == f40-email-intent ]] && return 0; return 10; }
    run mi_f_email_apply
    [ "$status" -ne 0 ]
    [ ! -e "$BATS_TEST_TMPDIR/sent" ]
}

@test "confirmed receipt prevents a duplicate send" {
    mi_c_record_status() { return 0; }
    run mi_f_email_apply
    [ "$status" -eq 0 ]
    [ ! -e "$BATS_TEST_TMPDIR/sent" ]
}
