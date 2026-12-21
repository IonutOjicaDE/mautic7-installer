#!/bin/bash
# Local, non-mutating health probe. Mautic application checks are extended in F.
set -euo pipefail
[[ $# == 1 && $EUID == 0 && $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]] || exit 2
instance=$1
app=/var/www/mautic/$instance
[[ -f $app/config/local.php && -f $app/bin/console ]] || exit 1
systemctl is-active --quiet mariadb.service
systemctl is-active --quiet nginx.service
for unit in "mautic7-$instance-email.service" "mautic7-$instance-hit.service"; do
   systemctl is-active --quiet "$unit" || exit 1
done
digest=$(printf '%s' "$instance" | sha256sum)
account=m7${digest:0:24}
runuser -u "$account" -- /bin/bash "$(dirname -- "${BASH_SOURCE[0]}")/group-e-job-health.sh" \
    "$instance" "/var/lib/mautic-runtime/$instance"
printf 'Mautic %s local systemd health OK\n' "$instance"
