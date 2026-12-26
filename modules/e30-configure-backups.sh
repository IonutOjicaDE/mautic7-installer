#!/bin/bash

install -d -m 0700 /var/backups/mautic
printf '%s\n' "$MAUTIC_VERSION" > /etc/mautic-installer/backup-version
install -m 0755 "$module_dir/e31-run-backup.sh" /usr/local/lib/mautic-installer/run-backup.sh

cat > /etc/systemd/system/mautic-backup.service <<UNIT
[Unit]
Description=Back up Mautic after draining the Messenger queues
After=nginx.service mariadb.service php$PHP_VERSION-fpm.service
Requires=mariadb.service

[Service]
Type=oneshot
UMask=0077
ExecStart=/usr/local/lib/mautic-installer/run-backup.sh backup
ExecStopPost=/usr/local/lib/mautic-installer/run-backup.sh recover
TimeoutStartSec=45min
TimeoutStopSec=5min
UNIT

cat > /etc/systemd/system/mautic-backup.timer <<'UNIT'
[Unit]
Description=Schedule the daily Mautic backup

[Timer]
OnCalendar=*-*-* 01:10:00
AccuracySec=1s

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable --now mautic-backup.timer
