#!/bin/bash
# Record one outcome and at most one SMTP attempt per scheduled UTC day.
set -euo pipefail
umask 077
source "$(dirname -- "${BASH_SOURCE[0]}")/module.sh"
[[ $# == 2 && $EUID == 0 ]] && mi_valid_instance "$2" || exit 2
action=$1 instance=$2
state=/var/lib/mautic-installer/$instance/backup-alerts
inputs=/etc/mautic-installer/instances/$instance
live=/var/www/mautic-control/$instance/live
unit=mautic7-$instance-backup
invocation=${INVOCATION_ID:-none}
[[ $invocation == none || $invocation =~ ^[0-9a-f]{32}$ ]] || exit 2
case $action in start|finish|check|initial-failed) ;; *) exit 2;; esac

# Preserve recovery even if the public marker has disappeared.
result=${SERVICE_RESULT:-failed}
if [[ $action == finish ]]; then
    bash "$MI_LIB_DIR/group-e-backup.sh" recover "$instance" || result=failed
fi

mi_private_dir "$state" || exit 1
if [[ $action != initial-failed ]]; then
    [[ -e $live || -L $live ]] || exit 0
    mi_safe_path "$live" && [[ -f $live ]] &&
        cmp -s -- "$live" <(printf 'schema=1 instance=%s live=yes\n' "$instance") || exit 1
    now=$(date +%s)
    activated=$(stat -c '%Y' -- "$live")
    offset=8100
    first=$(( (activated - offset + 86399) / 86400 ))
    slot=$(( (now - offset) / 86400 ))
fi
running_slot=

mi_safe_path "$state/lock" || exit 1
exec {alert_fd}>>"$state/lock"
flock -w 15 "$alert_fd"
if [[ -e $state/running ]]; then
    mi_private_file "$state/running"
    read -r owner running_slot < "$state/running"
    [[ $running_slot =~ ^[1-9][0-9]{0,6}$ ]] || exit 1
fi

notify() {
    local event_slot=$1 day outcome=$2 username password rc=0
    [[ ! -e $state/$event_slot.ok && ! -e $state/$event_slot.intent ]] || return 0
    mi_config_load "$inputs/backup-install.conf" && mi_config_smtp_validate || return 1
    username=$(mi_secret_get "$inputs/secrets" SMTP_USERNAME) &&
        password=$(mi_secret_get "$inputs/secrets" SMTP_PASSWORD) || return 1
    if [[ $event_slot == initial ]]; then day=initial
    else day=$(date -u -d "@$(( event_slot * 86400 ))" +%F) || return 1; fi
    printf '%s\n' "$outcome" | mi_atomic_write "$state/$event_slot.intent" || return 1
    exec {alert_fd}>&-
    printf '%s\n' "$username" "$password" "${MI_CONFIG[SMTP_HOST]}" "${MI_CONFIG[SMTP_PORT]}" \
        "${MI_CONFIG[SMTP_SECURITY]}" "${MI_CONFIG[SMTP_FROM]}" "${MI_CONFIG[EMAIL_RECIPIENT]}" \
        "$instance" "$day" "$outcome" | timeout 65s /usr/bin/python3 -I "$MI_LIB_DIR/group-f-email.py" --backup-alert || rc=$?
    if [[ $rc == 0 ]]; then
        printf 'accepted\n' | mi_atomic_write "$state/$event_slot.receipt"
    elif [[ $rc == 10 ]]; then
        # A known pre-submission failure cannot have delivered any message.
        exec {alert_fd}>>"$state/lock"
        flock -w 15 "$alert_fd" && rm -- "$state/$event_slot.intent" || return 1
        mi_error "Backup alert was not submitted for $day; a later check can retry"
        return 1
    else
        mi_error "Backup alert delivery failed or is ambiguous for $day; review the SMTP journal"
        return 1
    fi
}

case $action in
    initial-failed) notify initial failed;;
    start)
        printf '%s %s\n' "$invocation" "$slot" | mi_atomic_write "$state/running"
        printf 'started\n' | mi_atomic_write "$state/$slot.started"
        ;;
    finish)
        if [[ -n $running_slot && $owner == "$invocation" ]]; then slot=$running_slot; fi
        (( slot >= first )) || exit 0
        if [[ $result == success ]]; then
            printf 'completed\n' | mi_atomic_write "$state/$slot.ok"
        else
            notify "$slot" failed
            exit 1
        fi
        ;;
    check)
        due=$(( (now - offset - 120) / 86400 ))
        for ((slot=first; slot<=due; slot++)); do
            [[ ! -e $state/$slot.ok && ! -e $state/$slot.intent ]] || continue
            if [[ $slot == "$running_slot" ]]; then
                status=$(systemctl show -p ActiveState --value "$unit.service") || exit 1
                case $status in activating|active|deactivating) continue;; esac
            fi
            if [[ -e $state/$slot.started ]]; then notify "$slot" failed
            else notify "$slot" missed; fi
            exit 1
        done
        systemctl is-active --quiet "$unit.timer" || { mi_error 'Backup timer is inactive'; exit 1; }
        if (( due >= first )) && [[ -e $state/$due.intent && ! -e $state/$due.ok ]]; then
            mi_error 'Latest scheduled backup failed or was missed'
            exit 1
        fi
        ;;
esac
