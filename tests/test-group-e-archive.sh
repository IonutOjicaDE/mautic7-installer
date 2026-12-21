#!/bin/bash
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source "$BASE/lib/group-e-archive.sh"
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/app/var"/{cache,logs,queue} "$T/app/media/files" "$T/app/config"
touch "$T/app/var/cache/cache" "$T/app/var/logs/log" "$T/app/var/queue/keep" \
    "$T/app/media/files/upload" "$T/app/config/local.php"
mi_e_archive_application "$T/app" "$T/app.tar.gz"
tar -tzf "$T/app.tar.gz" > "$T/list"
! grep -Eq '^\./var/(cache|logs)(/|$)' "$T/list"
grep -q '^\./var/queue/keep$' "$T/list"
grep -q '^\./media/files/upload$' "$T/list"
grep -q '^\./config/local.php$' "$T/list"
[[ -f $T/app/var/cache/cache && -f $T/app/var/logs/log ]]
mariadb-dump() { printf 'SELECT 1;\n'; }
mi_e_dump_database "$T/client.cnf" demo "$T/database.sql.gz"
[[ $(gzip -dc "$T/database.sql.gz") == 'SELECT 1;' ]]
mariadb-dump() { printf 'partial'; return 1; }
if mi_e_dump_database "$T/client.cnf" demo "$T/failed.gz"; then exit 1; fi
echo 'Archive and streaming checks passed'
