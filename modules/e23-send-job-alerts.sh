#!/bin/bash
set -euo pipefail

state_dir=${STATE_DIRECTORY:?Missing systemd state directory}
alerts="$state_dir/hard-alerts.log"
cycle_state="$state_dir/cycle-hard-count"
exec 9</var/lib/mautic-locks/jobs.lock
flock --wait 1200 9
[[ -s "$alerts" ]] || exit 0
suspended=no
if [[ -f "$cycle_state" && $(<"$cycle_state") == suspended ]]; then suspended=yes; fi

read -r recipient < /etc/mautic-installer/alert-recipient
{
  printf 'To: %s\nSubject: Mautic job hard time limits exceeded\nContent-Type: text/plain; charset=UTF-8\n\n' "$recipient"
  if [[ "$suspended" == yes ]]; then
    printf 'The scheduled Mautic cycle is suspended. After fixing the cause, run systemctl start mautic-jobs@resume.service.\n\n'
  fi
  cat "$alerts"
} | timeout --kill-after=5s 45s /usr/bin/msmtp \
  --file="${CREDENTIALS_DIRECTORY:?Missing systemd credentials}/smtp" -- "$recipient"

: > "$alerts"
if [[ "$suspended" == no ]]; then rm -f -- "$cycle_state"; fi
