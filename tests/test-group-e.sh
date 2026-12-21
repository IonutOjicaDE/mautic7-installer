#!/bin/bash
# Non-mutating contract checks for group E.
set -euo pipefail
cd "$(dirname -- "$0")/.."
for f in lib/group-e.sh lib/group-e-backup.sh lib/group-e-health.sh modules/e*.sh; do bash -n "$f"; done
source lib/common.sh
source lib/group-e.sh
MI_INSTANCE=test
MI_APP_DIR=/var/www/mautic/test
MI_BACKUP_DIR=/var/backups/mautic/test
declare -A MI_CONFIG=()
MI_CONFIG[PHP_VERSION]=8.5
MI_C_USER=m7dummydummydummydummydumm
MI_C_HOME=/var/lib/mautic-runtime/test
MI_C_FPM_SERVICE=php8.5-fpm.service
MI_C_PHP=/usr/bin/php8.5
MI_E_PREFIX=mautic7-test
MI_E_UNIT_DIR=/etc/systemd/system
MI_E_BACKUP_TOOL=/opt/mautic-installer/lib/group-e-backup.sh
MI_E_HEALTH_TOOL=/opt/mautic-installer/lib/group-e-health.sh
MI_E_JOB_TOOL=/opt/mautic-installer/lib/group-e-job.sh
MI_E_BACKUP_PATH=/var/backups/mautic/test
mi_e_services
count=0
for job in email hit segments campaigns-update campaigns-trigger backup health; do
  unit=$(mi_e_unit_text "$job" service); [[ $unit == *'[Service]'* ]]; ((count+=1))
  if [[ $job != email && $job != hit ]]; then timer=$(mi_e_unit_text "$job" timer); [[ $timer == *'Persistent=true'* ]]; ((count+=1)); fi
done
[[ $(mi_e_unit_text email service) == *'messenger:consume email'* ]]
[[ $(mi_e_unit_text hit service) == *'messenger:consume hit'* ]]
[[ $(mi_e_unit_text campaigns-trigger service) == *'group-e-job.sh test campaigns-trigger '* ]]
[[ $(mi_e_unit_text segments service) == *'group-e-job.sh test segments '* ]]
[[ $(mi_e_unit_text campaigns-update service) == *'group-e-job.sh test campaigns-update '* ]]
[[ $(mi_e_unit_text campaigns-trigger service) == *'ConditionPathExists=!/var/www/mautic-control/test/backup-in-progress'* ]]
[[ $(mi_e_unit_text backup service) == *'ExecStopPost='* ]]
[[ $(mi_e_unit_text backup-recovery service) == *'Before=nginx.service'* ]]
[[ $(mi_e_unit_text backup-recovery service) == *'RemainAfterExit=yes'* ]]
! grep -q 'mautic:emails:supervisor' lib/group-e.sh
! grep -q 'messenger:consume failed' lib/group-e.sh
[[ $(mi_e_unit_text email service) != *'mautic:emails:supervisor'* ]]
[[ $(mi_e_unit_text backup service) == *'/bin/bash '* ]]
[[ $(mi_e_unit_text backup service) != *'DB_PASSWORD'* ]]
[[ $(mi_e_unattended_text) == *'Automatic-Reboot "false"'* ]]
[[ $count == 12 ]]
printf 'PASS: Group E syntax and %s generated unit/timer contracts\n' "$count"
