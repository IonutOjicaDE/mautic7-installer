#!/bin/bash
# Helpers for the backup transaction. The caller owns the signal and web lock.
mi_e_queue_empty() {
    local dir=$1 entry
    [[ ! -L $dir ]] || return 2
    [[ -e $dir ]] || return 0
    [[ -d $dir ]] || return 2
    entry=$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit) || return 2
    [[ -z $entry ]]
}

mi_e_wait_jobs() {
    local prefix=$1 deadline=$2 job state
    for job in segments campaigns-update campaigns-trigger; do
        while :; do
            state=$(systemctl show -p ActiveState --value "$prefix-$job.service") || return 1
            case $state in
                inactive) break;;
                active|activating|deactivating) ;;
                *) echo "Scheduled job $job: $state" >&2; return 1;;
            esac
            (( SECONDS < deadline )) || { echo 'Scheduled jobs did not finish' >&2; return 1; }
            sleep 2
        done
    done
}

mi_e_drain_queues() {
    local prefix=$1 queue=$2 deadline=$3 worker transport
    [[ ! -L $queue ]] || return 1
    echo 'Backup: waiting for hit and email queues'
    while :; do
        mi_e_queue_empty "$queue/failed" || { echo 'Failed queue is not empty or unsafe; review required' >&2; return 1; }
        if mi_e_queue_empty "$queue/hit" && mi_e_queue_empty "$queue/email"; then break; fi
        (( SECONDS < deadline )) || { echo 'Queue drain timed out' >&2; return 1; }
        for worker in hit email; do
            systemctl is-active --quiet "$prefix-$worker.service" || { echo "Worker stopped: $worker" >&2; return 1; }
        done
        sleep 2
    done
    for worker in hit email; do
        systemctl stop "$prefix-$worker.service" || return 1
        [[ $(systemctl show -p ActiveState --value "$prefix-$worker.service") == inactive ]] || return 1
    done
    for transport in hit email failed; do
        mi_e_queue_empty "$queue/$transport" || { echo "Queue changed: $transport" >&2; return 1; }
    done
}
