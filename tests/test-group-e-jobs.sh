#!/bin/bash
# Exercise the runner and health checks with isolated homes and mock commands.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$BASE/lib/group-e-job-run.sh"
source "$BASE/lib/group-e-job-health-check.sh"
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T"/{a,b}/{home,app,control} "$T/bin" "$T/track"
export TRACK=$T/track
cat > "$T/bin/php-fixture" <<'EOF'
#!/bin/bash
set -euo pipefail
instance=$(basename -- "$(dirname -- "$(dirname -- "$(dirname -- "$3")")")")
mkdir "$TRACK/$instance.active" || { echo overlap > "$TRACK/overlap"; exit 1; }
trap 'rmdir "$TRACK/$instance.active"' EXIT
touch "$TRACK/$instance.started"
if [[ ${BARRIER:-no} == yes ]]; then
    for ((i=0; i<100; i++)); do
        [[ -e $TRACK/release ]] && break
        sleep .05
    done
    [[ -e $TRACK/release ]] || exit 1
else
    sleep .2
fi
[[ ${FAIL_JOB:-no} != yes ]] || exit 42
EOF
cat > "$T/bin/systemctl" <<'EOF'
#!/bin/bash
case "$3" in
    ActiveState) echo "${MOCK_ACTIVE:-inactive}";;
    Result) echo "${MOCK_RESULT:-success}";;
    ExecMainStatus) echo "${MOCK_STATUS:-0}";;
    *) exit 1;;
esac
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
run_job() {
    local instance=$1 job=$2
    mi_e_run_job "$instance" "$job" "$T/bin/php-fixture" "$T/$instance/home" "$T/$instance/app" "$T/$instance/control"
}
expect_failure() {
    if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
# The same instance serializes different jobs.
run_job a segments & p1=$!
run_job a campaigns-update & p2=$!
wait "$p1"; wait "$p2"
[[ ! -e $TRACK/overlap ]]
# Different instances can execute concurrently.
rm -f -- "$TRACK/a.started" "$TRACK/b.started"
BARRIER=yes run_job a segments & p1=$!
BARRIER=yes run_job b segments & p2=$!
for ((i=0; i<100; i++)); do
    [[ -e $TRACK/a.started && -e $TRACK/b.started ]] && break
    sleep .05
done
touch "$TRACK/release"
wait "$p1"; wait "$p2"
[[ -e $TRACK/a.started && -e $TRACK/b.started && ! -e $TRACK/overlap ]]
run_job a campaigns-trigger
mi_e_job_health a "$T/a/home"
previous=$(cat "$T/a/home/scheduled-jobs/segments.success")
FAIL_JOB=yes expect_failure run_job a segments
[[ $(cat "$T/a/home/scheduled-jobs/segments.success") == "$previous" ]]
expect_failure mi_e_job_health a "$T/a/home"
run_job a segments
previous=$(cat "$T/a/home/scheduled-jobs/segments.success")
result=$(cat "$T/a/home/scheduled-jobs/segments.result")
rm -- "$TRACK/a.started"
for signal in backup-in-progress restore-in-progress; do
    (
        # Maintenance begins while the runner is acquiring the instance lock.
        flock() { touch "$T/a/control/$signal"; }
        run_job a segments
    )
    [[ ! -e $TRACK/a.started && ! -e $T/a/home/scheduled-jobs/segments.running ]]
    [[ $(cat "$T/a/home/scheduled-jobs/segments.success") == "$previous" ]]
    [[ $(cat "$T/a/home/scheduled-jobs/segments.result") == "$result" ]]
    rm -- "$T/a/control/$signal"
done
(
    flock() { return 1; }
    rc=0
    run_job a segments || rc=$?
    [[ $rc == 75 ]]
)
read -r _ code _ < "$T/a/home/scheduled-jobs/segments.result"
[[ $code == 75 ]]

# Reset the last result before testing health based on timestamps.
run_job a segments
now=$(date +%s)
printf '%s\n' "$((now - 1801))" > "$T/a/home/scheduled-jobs/segments.success"
expect_failure mi_e_job_health a "$T/a/home"
printf '%s\n' "$now" > "$T/a/home/scheduled-jobs/segments.success"
printf '%s\n' "$((now - 301))" > "$T/a/home/scheduled-jobs/segments.running"
warning=$(MOCK_ACTIVE=activating mi_e_job_health a "$T/a/home" 2>&1)
[[ $warning == *"WARNING: segments running for "* ]]
expect_failure mi_e_job_health a "$T/a/home"
printf '%s\n' "$((now - 1801))" > "$T/a/home/scheduled-jobs/segments.running"
MOCK_ACTIVE=activating expect_failure mi_e_job_health a "$T/a/home"
run_job a segments
MOCK_RESULT=exit-code MOCK_STATUS=42 expect_failure mi_e_job_health a "$T/a/home"
printf 'invalid\n' > "$T/a/home/scheduled-jobs/segments.result"
expect_failure mi_e_job_health a "$T/a/home"
echo 'Scheduled job coordination and health scenarios passed'
