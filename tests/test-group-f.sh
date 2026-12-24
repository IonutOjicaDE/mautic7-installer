#!/bin/bash
# Isolated static contract checks: no services, passwords, network or filesystem mutation.
set -euo pipefail
cd "$(dirname -- "$0")/.."
for f in lib/*.sh modules/*.sh tests/*.sh; do bash -n "$f"; done
python3 -c 'import ast; ast.parse(open("lib/group-f-email.py").read())'
python3 tests/test-group-f-email.py
for id in f10 f20 f30 f40; do
  count=$(find modules -maxdepth 1 -name "$id-*.sh" | wc -l)
  [[ $count == 1 ]]
  grep -q "mi_module_main $id" modules/"$id"-*.sh
 done
source lib/common.sh
source lib/secrets.sh
source lib/group-f.sh
MI_INSTANCE=sample; MI_STATE_DIR=/var/lib/mautic-installer/sample
MI_APP_DIR=/var/www/mautic/sample; MI_BACKUP_DIR=/var/backups/mautic/sample
MI_C_URL=https://sample.example.net; MI_C_DB=m7fake; MI_C_USER=m7fake
declare -A MI_CONFIG=()
MI_CONFIG[MAUTIC_VERSION]=7.2.4; MI_CONFIG[PHP_VERSION]=8.5
MI_SECRETS_DIR=/etc/mautic-installer/instances/sample/secrets
MI_CONFIG[SEND_PASSWORD_EMAIL]=no
text=$(mi_f_summary_text)
[[ $text == *'No credentials or AWS secrets'* && $text != *'DB_PASSWORD'* ]]
[[ $(mi_f_email_expected) == 'schema=1 email=no' ]]
(
    MI_E_BACKUP_TOOL=/fixture/group-e-backup.sh
    delegated=no
    mi_f_latest_backup() { return 10; }
    timeout() {
        [[ $* == "--signal=TERM --kill-after=90 3600 /bin/bash $MI_E_BACKUP_TOOL under-host-lock $MI_INSTANCE" ]] || return 1
        delegated=yes
    }
    mi_f_health_verify() { [[ $delegated == yes ]]; }
    mi_f_health_apply || exit 1
)
! grep -Rqi 'rm -rf /\|apt autoremove\|messenger:consume failed' lib/group-f.sh modules/f*.sh
[[ $(grep -c '^f[0-9][0-9]|' modules/manifest.conf) == 4 ]]
[[ $(awk -F'|' '/^e[0-9][0-9]\|/ { print $1 }' modules/manifest.conf) == $'e10\ne20\ne30\ne40\ne50' ]]
printf 'PASS: group F static checks and module contracts\n'
