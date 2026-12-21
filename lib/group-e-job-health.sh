#!/bin/bash
# Read job state as the instance account. Never interpret state as shell code.
set -euo pipefail
[[ $# == 2 && $1 =~ ^[a-z][a-z0-9-]{0,31}$ ]] || exit 2
instance=$1 home=$2
[[ $home == "/var/lib/mautic-runtime/$instance" ]] || exit 2
source "$(dirname -- "${BASH_SOURCE[0]}")/group-e-job-health-check.sh"
mi_e_job_health "$instance" "$home"
