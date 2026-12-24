#!/bin/bash
# Shared scheduled-job runner. Call with instance, job, PHP, home, app and control.
mi_e_run_job() (
    local instance=$1 job=$2 php=$3 home=$4 app=$5 control=$6 command state lock_fd start code
    case $job in
        segments) command=mautic:segments:update;;
        campaigns-update) command=mautic:campaigns:update;;
        campaigns-trigger) command=mautic:campaigns:trigger;;
        *) exit 2;;
    esac
    state=$home/scheduled-jobs
    [[ ! -L $state ]] || exit 2
    mkdir -p -- "$state"
    [[ -d $state && ! -L $state && ! -L $state/lock ]] || exit 2
    exec {lock_fd}>>"$state/lock"

    write_state() {
        local name=$1 value=$2 temporary
        temporary=$(mktemp -- "$state/.state.XXXXXXXX") || return 1
        if ! printf '%s\n' "$value" > "$temporary" || ! mv -fT -- "$temporary" "$state/$name"; then
            rm -f -- "$temporary"
            return 1
        fi
    }
    blocked() { [[ -e $control/backup-in-progress || -L $control/backup-in-progress || -e $control/restore-in-progress || -L $control/restore-in-progress ]]; }
    finish() {
        local code=$1 now elapsed
        now=$(date +%s); elapsed=$((now - start))
        if (( code == 0 )); then write_state "$job.success" "$now" || return 1; fi
        write_state "$job.result" "$now $code $elapsed" || return 1
        rm -f -- "$state/$job.running" || return 1
        if (( elapsed >= 300 )); then echo "WARNING: $instance $job took ${elapsed}s" >&2; fi
    }
    start=$(date +%s)
    if ! flock -w 1800 "$lock_fd"; then
        finish 75
        echo "Scheduled job $job timed out waiting for instance lock" >&2
        exit 75
    fi
    # Backup can start while this job is waiting for the lock.
    if blocked; then
        echo "Scheduled job $job deferred during backup or restore" >&2
        # A deliberate deferral leaves the previous health records intact.
        exit 0
    fi
    start=$(date +%s)
    write_state "$job.running" "$start"
    set +e
    timeout --signal=TERM --kill-after=10 1800 "$php" -d memory_limit=512M "$app/bin/console" "$command" --no-interaction --env=prod --no-debug
    code=$?
    set -e
    finish "$code" || exit 1
    exit "$code"
)
