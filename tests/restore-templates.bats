#!/usr/bin/env bats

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
