#!/bin/bash
set -euo pipefail

job_set=${1:?Missing job set}
php=${2:?Missing PHP executable}
limits_file=${3:?Missing job limits file}
state_dir=${STATE_DIRECTORY:?Missing systemd state directory}

# Only scheduled jobs use this lock.
exec 9</var/lib/mautic-locks/jobs.lock
flock --wait 1200 9
if [[ -f /run/mautic-backup/active ]]; then exit 0; fi

cycle_state="$state_dir/cycle-hard-count"
hard_cycles=0
counted_cycle=0

if [[ "$job_set" == resume ]]; then
  rm -f -- "$cycle_state"
  printf 'event=cycle-resumed\n'
  exit 0
fi

if [[ "$job_set" == cycle && -f "$cycle_state" ]]; then
  hard_cycles=$(<"$cycle_state")
  [[ "$hard_cycles" != suspended ]] || exit 0
  if [[ ! "$hard_cycles" =~ ^[0-5]$ ]]; then
    printf 'Invalid Mautic cycle suspension state: %s\n' "$cycle_state" >&2
    exit 2
  fi
fi

failed=0
declare -A soft_limits hard_limits
while read -r name soft hard extra; do
  [[ -n "$name" && "$name" != \#* ]] || continue
  if [[ ! "$name" =~ ^[a-z][a-z-]+$ || ! "$soft" =~ ^[1-9][0-9]{0,4}$ ||
        ! "$hard" =~ ^[1-9][0-9]{0,4}$ || -n "$extra" ]] || (( soft >= hard )); then
    printf 'Invalid limits for job %s\n' "$name" >&2
    exit 2
  fi
  soft_limits[$name]=$soft
  hard_limits[$name]=$hard
done < "$limits_file"

monotonic_centiseconds() {
  local uptime
  read -r uptime _ < /proc/uptime
  printf '%s\n' "${uptime//./}"
}

record_hard_cycle() {
  local next_state temporary_state
  [[ "$job_set" == cycle && "$counted_cycle" == 0 ]] || return 0
  counted_cycle=1
  hard_cycles=$((hard_cycles + 1))
  next_state=$hard_cycles
  # The legacy cycle suspended after five previous hard-overrun cycles.
  if (( hard_cycles == 6 )); then next_state=suspended; fi

  temporary_state=$(mktemp "$state_dir/.cycle-hard-count.XXXXXX")
  printf '%s\n' "$next_state" > "$temporary_state"
  mv -fT -- "$temporary_state" "$cycle_state"
  printf 'event=cycle-hard-overrun count=%s state=%s\n' "$hard_cycles" "$next_state"
}

run_job() {
  local name=$1 started elapsed duration rc=0 outcome threshold=none timestamp
  local soft=${soft_limits[$name]:?Missing soft limit for $name}
  local hard=${hard_limits[$name]:?Missing hard limit for $name}
  shift
  started=$(monotonic_centiseconds)
  printf 'event=start job=%s soft_s=%s hard_s=%s\n' "$name" "$soft" "$hard"
  timeout --kill-after=5s "${hard}s" "$php" -d memory_limit=512M bin/console \
    "$@" --env=prod --no-debug --no-interaction || rc=$?
  elapsed=$((10#$(monotonic_centiseconds) - 10#$started))
  case "$rc" in
    0) outcome=success ;;
    124) outcome=timeout ;;
    137) outcome=killed ;;
    *) outcome=error ;;
  esac
  if (( rc == 124 || elapsed >= hard * 100 )); then
    threshold=hard
  elif (( elapsed >= soft * 100 )); then
    threshold=soft
  fi
  printf -v duration '%d.%02d' "$((elapsed / 100))" "$((elapsed % 100))"
  timestamp=$(date -u +%FT%TZ)
  printf 'event=finish job=%s elapsed_s=%s exit=%s outcome=%s threshold=%s\n' \
    "$name" "$duration" "$rc" "$outcome" "$threshold"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$timestamp" "$name" "$duration" "$soft" "$hard" "$rc" "$outcome" "$threshold" >> "$state_dir/durations.tsv"
  if [[ "$threshold" == hard ]]; then
    printf '%s job=%s elapsed_s=%s hard_s=%s exit=%s outcome=%s\n' \
      "$timestamp" "$name" "$duration" "$hard" "$rc" "$outcome" >> "$state_dir/hard-alerts.log"
    record_hard_cycle
  fi
  if (( rc != 0 )); then failed=1; fi
}

run_periodic_job() {
  local interval=$1 name=$2 slot stamp
  shift 2
  slot=$((cycle_time / (interval * 60)))
  stamp="$state_dir/$name.slot"
  if [[ -f "$stamp" && $(<"$stamp") == "$slot" ]]; then return 0; fi
  printf '%s\n' "$slot" > "$stamp"
  run_job "$name" "$@"
}

case "$job_set" in
  cycle)
    cycle_time=$(date +%s)
    if timeout --kill-after=5s 10s "$php" -r 'exit(extension_loaded("imap") ? 0 : 1);'; then
      run_periodic_job 10 email-fetch mautic:email:fetch --message-limit=100
    fi
    run_periodic_job 60 reports mautic:reports:scheduler
    run_job segments mautic:segments:update --batch-limit=1000
    run_job campaigns-rebuild mautic:campaigns:rebuild --batch-limit=1000
    run_job campaigns-trigger mautic:campaigns:trigger --batch-limit=1000
    run_job broadcasts mautic:broadcasts:send --limit=350
    if [[ -d var/tmp/imports ]]; then
      shopt -s nullglob dotglob
      imports=(var/tmp/imports/*)
      if (( ${#imports[@]} )); then
        run_job imports mautic:import --limit=300
      fi
    else
      run_job imports mautic:import --limit=300
    fi
    run_job messages mautic:messages:send
    ;;
  iplookup) run_job iplookup mautic:iplookup:download ;;
  cleanup) run_job cleanup mautic:maintenance:cleanup --days-old=180 ;;
  *) printf 'Unknown job set: %s\n' "$job_set" >&2; exit 2 ;;
esac
exit "$failed"
