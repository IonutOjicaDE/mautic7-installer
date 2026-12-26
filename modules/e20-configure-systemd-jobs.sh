#!/bin/bash

job_runner=/usr/local/lib/mautic-installer/run-jobs.sh
systemd_units=/etc/systemd/system
php_bin="/usr/bin/php$PHP_VERSION"
config_dir=/etc/mautic-installer
install -d -m 0755 "$config_dir"
if [[ ! -e "$config_dir/job-limits.conf" ]]; then
  install -m 0644 "$module_dir/e21-job-limits.conf" "$config_dir/job-limits.conf"
fi
printf '%s\n' "$ADMIN_EMAIL" > "$config_dir/alert-recipient"
chmod 0644 "$config_dir/alert-recipient"
install -D -m 0755 "$module_dir/e21-run-mautic-jobs.sh" "$job_runner"
install -m 0644 "$module_dir/e22-check-worker.php" /usr/local/lib/mautic-installer/check-worker.php
install -m 0755 "$module_dir/e23-send-job-alerts.sh" /usr/local/lib/mautic-installer/send-job-alerts.sh
apt-get install -y --no-install-recommends msmtp
if [[ ! -f "$config_dir/alerts.msmtprc" ]]; then
  printf 'Hard timeout alerts will be retained until SMTP is configured in %s/alerts.msmtprc.\n' "$config_dir"
fi
if ! "$php_bin" -r 'exit(extension_loaded("imap") ? 0 : 1);'; then
  printf 'PHP IMAP is unavailable. Monitored inbox fetching is inactive.\n'
fi

# Enable database queues when the full release includes the Doctrine transport.
if [[ -n "$RESTORE_BACKUP" ]]; then
  printf 'Preserving Messenger configuration from the backup.\n'
elif runuser -u www-data -- "$php_bin" -r '
    require $argv[1];
    exit(class_exists(Symfony\Component\Messenger\Bridge\Doctrine\Transport\DoctrineTransportFactory::class) ? 0 : 1);
  ' "$MAUTIC_FOLDER/vendor/autoload.php"; then
  (
    local_config="$MAUTIC_FOLDER/config/local.php"
    new_config=$(mktemp "$MAUTIC_FOLDER/config/.local.php.XXXXXX")
    trap 'rm -f -- "$new_config"' EXIT
    runuser -u www-data -- "$php_bin" -r '
      require $argv[1];
      if (!isset($parameters) || !is_array($parameters)) {
          exit(1);
      }
      $parameters["messenger_dsn_email"] = "doctrine://default?queue_name=email";
      $parameters["messenger_dsn_hit"] = "doctrine://default?queue_name=hit";
      echo "<?php\n\n\$parameters = ", var_export($parameters, true), ";\n";
    ' "$local_config" > "$new_config"
    chown www-data:www-data "$new_config"
    chmod 0640 "$new_config"
    mv -fT -- "$new_config" "$local_config"
    cd "$MAUTIC_FOLDER"
    timeout --kill-after=5s 110s runuser -u www-data -- "$php_bin" -d memory_limit=512M \
      bin/console cache:clear --env=prod --no-debug --no-interaction
  )
else
  printf 'Doctrine Messenger transport unavailable. Workers run once asynchronous queues are configured.\n'
fi

cat > "$systemd_units/mautic-jobs@.service" <<UNIT
[Unit]
Description=Mautic jobs (%i)
After=mariadb.service
Requires=mariadb.service

[Service]
Type=oneshot
User=www-data
Group=www-data
WorkingDirectory=$MAUTIC_FOLDER
StateDirectory=mautic-jobs
StateDirectoryMode=0750
UMask=0027
ExecStart=$job_runner %i $php_bin $config_dir/job-limits.conf
TimeoutStartSec=infinity
TimeoutStopSec=10s
UNIT

cat > "$systemd_units/mautic-worker@.service" <<UNIT
[Unit]
Description=Mautic Messenger worker (%i)
After=mariadb.service
Requires=mariadb.service

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=$MAUTIC_FOLDER
UMask=0027
ExecCondition=/usr/bin/timeout --kill-after=5s 10s $php_bin /usr/local/lib/mautic-installer/check-worker.php %i
ExecStart=$php_bin -d memory_limit=512M bin/console messenger:consume %i --time-limit=3600 --memory-limit=256M --env=prod --no-debug --no-interaction
Restart=always
RestartSec=5s
RuntimeMaxSec=3700s
TimeoutStopSec=30s

[Install]
WantedBy=multi-user.target
UNIT

cat > "$systemd_units/mautic-jobs-alerts.service" <<UNIT
[Unit]
Description=Send pending Mautic hard timeout alerts
ConditionPathExists=$config_dir/alerts.msmtprc

[Service]
Type=oneshot
User=www-data
Group=www-data
StateDirectory=mautic-jobs
StateDirectoryMode=0750
UMask=0027
LoadCredential=smtp:$config_dir/alerts.msmtprc
ExecStart=/usr/local/lib/mautic-installer/send-job-alerts.sh
TimeoutStartSec=21min
UNIT

cat > "$systemd_units/mautic-jobs-alerts.timer" <<'UNIT'
[Unit]
Description=Send Mautic timeout digest at 01:21

[Timer]
OnCalendar=*-*-* 01:21:00
AccuracySec=1s
Persistent=true

[Install]
WantedBy=timers.target
UNIT

for schedule in 'cycle|*-*-* *:*:00' 'iplookup|*-*-* 01:01:00' 'cleanup|*-*-01 01:30:00'; do
  IFS='|' read -r job_set calendar <<< "$schedule"
  cat > "$systemd_units/mautic-jobs-$job_set.timer" <<UNIT
[Unit]
Description=Schedule Mautic jobs ($job_set)

[Timer]
OnCalendar=$calendar
AccuracySec=1s
Unit=mautic-jobs@$job_set.service

[Install]
WantedBy=timers.target
UNIT
done

systemctl daemon-reload
systemctl enable --now mautic-worker@email.service mautic-worker@hit.service \
  mautic-jobs-cycle.timer mautic-jobs-iplookup.timer mautic-jobs-cleanup.timer mautic-jobs-alerts.timer
