#!/usr/bin/env bats

@test "restore target exposes the job and queue quiesce helpers" {
    run bash -c '
        source "$1/lib/restore-target.sh" || exit 1
        declare -F mi_e_wait_jobs mi_e_queue_empty
    ' _ "$BATS_TEST_DIRNAME/.."
    [ "$status" -eq 0 ]
}

@test "restore verification preserves manually configured mail and SNS values" {
    run bash -euo pipefail -c '
        source "$1/lib/restore-target.sh"
        MI_APP_DIR=$2
        mkdir "$2/config"
        cat > "$2/config/local.php" << "PHP"
<?php
$parameters = [
    "mailer_dsn" => "manual-mailer",
    "amazon_ses_sns_topic_arns" => ["manual-topic"],
    "messenger_dsn_email" => "filesystem://default/email",
    "messenger_dsn_hit" => "filesystem://default/hit",
    "messenger_dsn_failed" => "filesystem://default/failed",
];
PHP
        original=$(sha256sum "$2/config/local.php")
        MI_C_UID=987 MI_C_GID=987 MI_STATE_DIR=$2
        declare -A MI_CONFIG=([MAUTIC_VERSION]=7.2.4)
        mi_c_db_verify() { return 0; }
        mi_c_deploy_verify() { return 0; }
        mi_c_install_verify() { return 0; }
        mi_c_archive() { return 0; }
        mi_restore_queues_empty() { return 0; }
        mi_d_registry() { return 0; }
        mi_d_paths() { MI_D_PAYLOAD_TOOL=$MI_LIB_DIR/group-d-payload.py; }
        mi_c_php() {
            if [[ $1 == "$MI_LIB_DIR/group-d-config.php" ]]; then php "$@"
            else [[ $2 == doctrine:migrations:up-to-date ]]; fi
        }
        mi_restore_validate
        [[ $(sha256sum "$2/config/local.php") == "$original" ]]
    ' _ "$BATS_TEST_DIRNAME/.." "$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]
}

@test "restore accepts only current or exact previous managed templates" {
    run bash -c '
        source "$1/lib/restore-target.sh"
        mi_safe_path() { return 0; }
        stat() { printf "0:644:1\n"; }
        path=$2
        text=$'\''header\nrestore-in-progress\nfooter'\''
        printf "%s\n" "$text" > "$path"
        mi_restore_template_status "$path" "$text" || exit 1
        printf "header\nfooter\n" > "$path"
        rc=0; mi_restore_template_status "$path" "$text" || rc=$?
        [[ $rc == 10 ]] || exit 1
        printf "modified\n" > "$path"
        rc=0; mi_restore_template_status "$path" "$text" || rc=$?
        [[ $rc == 1 ]]
    ' _ "$BATS_TEST_DIRNAME/.." "$BATS_TEST_TMPDIR/template"
    [ "$status" -eq 0 ]
}
