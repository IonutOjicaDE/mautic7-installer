#!/bin/bash
# Test queue and service coordination without touching the host's systemd.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$BASE/lib/group-e-quiesce.sh"
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
queue=$T/queue
mkdir -p "$queue"/{hit,email,failed}
systemctl() {
    printf '%s\n' "$*" >> "$T/calls"
    case $1 in
        show) printf '%s\n' "${MOCK_STATE:-inactive}";;
        is-active) [[ ${WORKER_DOWN:-no} != yes ]];;
        stop)
            if [[ ${CHANGE_ON_STOP:-no} == yes ]]; then touch "$queue/email/late.message"; fi
            ;;
        *) return 1;;
    esac
}
sleep() {
    # Simulate completion of pending work, including a retry file.
    rm -f -- "$queue/hit/one.processing" "$queue/email/two.message.retry.1"
}
expect_failure() {
    if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
deadline=$((SECONDS + 30))
mi_e_wait_jobs test "$deadline"
MOCK_STATE=failed
expect_failure mi_e_wait_jobs test "$deadline"
unset MOCK_STATE
touch "$queue/hit/one.processing" "$queue/email/two.message.retry.1"
mi_e_drain_queues test "$queue" "$deadline"
grep -q 'stop test-hit.service' "$T/calls"
grep -q 'stop test-email.service' "$T/calls"
touch "$queue/failed/one.message"
expect_failure mi_e_drain_queues test "$queue" "$deadline"
rm -- "$queue/failed/one.message"
touch "$queue/email/delayed.message.retry.2"
expect_failure mi_e_drain_queues test "$queue" "$SECONDS"
rm -- "$queue/email/delayed.message.retry.2"
CHANGE_ON_STOP=yes
expect_failure mi_e_drain_queues test "$queue" "$deadline"
echo 'Queue coordination scenarios passed'
