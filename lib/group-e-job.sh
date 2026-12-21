#!/bin/bash
# Run one scheduled job per instance. Executed as the instance account.
set -euo pipefail
umask 077
[[ $# == 4 && $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]] || exit 2
instance=$1 job=$2 php=$3 home=$4
control=/var/www/mautic-control/$instance
app=/var/www/mautic/$instance
[[ $home == "/var/lib/mautic-runtime/$instance" && -d $home && ! -L $home ]] || exit 2
source "$(dirname -- "${BASH_SOURCE[0]}")/group-e-job-run.sh"
mi_e_run_job "$instance" "$job" "$php" "$home" "$app" "$control"
