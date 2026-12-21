#!/bin/bash
# Review and optionally correct the plugin registry before installation.
set -euo pipefail
base=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
file=$base/config/plugins.json
options=()
while (( $# )); do
    case $1 in
        --file) [[ $# -ge 2 ]] || exit 2; file=$2; shift 2;;
        --sources|--require-ses|--mautic-version=*) options+=("$1"); shift;;
        --help|-h)
            echo 'Usage: bash plugins.sh [--file FILE] [--sources] [--require-ses] [--mautic-version=VERSION]'
            exit 0;;
        *) echo "Unknown option: $1" >&2; exit 2;;
    esac
done
exec python3 -B "$base/lib/group-d-plugin.py" review "$file" --interactive "${options[@]}"
