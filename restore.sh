#!/bin/bash
# Inspect, restore or activate a managed Mautic instance.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
case ${1:-} in
    --help|-h)
        cat <<'HELP'
Usage
  bash restore.sh --instance SOURCE [--directory PATH] [--list | --backup NAME]
  bash restore.sh --execute --instance SOURCE --target TARGET [--directory PATH] [--backup NAME]
  bash restore.sh --activate --target TARGET
HELP
        ;;
    --execute) shift; exec bash "$BASE/lib/restore-apply.sh" "$@";;
    --activate) shift; exec bash "$BASE/lib/restore-activate.sh" "$@";;
    *) exec python3 -B "$BASE/lib/restore-inspect.py" "$@";;
esac
