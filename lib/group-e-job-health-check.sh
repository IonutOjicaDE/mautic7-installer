#!/bin/bash
# Check scheduled-job records without interpreting them as shell code.
mi_e_job_health() (
    local instance=$1 home=$2 state now failed job unit active outcome status result success
    local completed code duration extra last age elapsed running
state=$home/scheduled-jobs
[[ -d $state && ! -L $state ]] || { echo 'Scheduled job state missing' >&2; exit 1; }
now=$(date +%s)
failed=0
for job in segments campaigns-update campaigns-trigger; do
    unit=mautic7-$instance-$job.service
    active=$(systemctl show -p ActiveState --value "$unit") || { failed=1; continue; }
    if [[ $active != activating && $active != active ]]; then
        outcome=$(systemctl show -p Result --value "$unit") &&
            status=$(systemctl show -p ExecMainStatus --value "$unit") || { failed=1; continue; }
        if [[ $active == failed || $outcome != success || $status != 0 ]]; then
            echo "CRITICAL: $job systemd state $active, result $outcome, exit $status" >&2; failed=1
        fi
    fi
    result=$state/$job.result success=$state/$job.success
    if [[ ! -f $result || -L $result || ! -f $success || -L $success ]]; then
        echo "CRITICAL: $job has no complete success record" >&2; failed=1; continue
    fi
    read -r completed code duration extra < "$result" || { failed=1; continue; }
    read -r last < "$success" || { failed=1; continue; }
    if [[ ! $completed =~ ^[0-9]{1,12}$ || ! $last =~ ^[0-9]{1,12}$ ||
          ! $duration =~ ^[0-9]{1,12}$ || -n ${extra:-} ||
          ! $code =~ ^(0|[1-9][0-9]{0,2})$ ]]; then
        echo "CRITICAL: invalid state for $job" >&2; failed=1; continue
    fi
    # State is generated as decimal integers without leading zeroes.
    if [[ ! $completed =~ ^[1-9][0-9]*$ || ! $last =~ ^[1-9][0-9]*$ ||
          ! $duration =~ ^(0|[1-9][0-9]*)$ || $completed -gt $now || $last -gt $now ]]; then
        echo "CRITICAL: invalid timestamps for $job" >&2; failed=1; continue
    fi
    age=$((now - last))
    if [[ $code != 0 ]]; then
        echo "CRITICAL: $job last exit status $code" >&2; failed=1
    elif (( duration >= 300 )); then
        echo "WARNING: $job last duration ${duration}s" >&2
    fi
    running=$state/$job.running
    if [[ -e $running || -L $running ]]; then
        if [[ ! -f $running || -L $running ]] || ! read -r elapsed < "$running" ||
            [[ ! $elapsed =~ ^[1-9][0-9]{0,11}$ || $elapsed -gt $now ]]; then
            echo "CRITICAL: invalid running record for $job" >&2; failed=1; continue
        fi
        if [[ $active != activating && $active != active ]]; then
            echo "CRITICAL: $job has an abandoned running record" >&2; failed=1
        else
            elapsed=$((now - elapsed))
            if (( elapsed >= 1800 )); then echo "CRITICAL: $job running for ${elapsed}s" >&2; failed=1
            elif (( elapsed >= 300 )); then echo "WARNING: $job running for ${elapsed}s" >&2; fi
        fi
    fi
    if (( age > 1800 )); then
        echo "CRITICAL: $job last success ${age}s ago" >&2; failed=1
    fi
done
(( failed == 0 ))
)
