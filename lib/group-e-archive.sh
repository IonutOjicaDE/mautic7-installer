#!/bin/bash
# Stream the SQL export through gzip. The caller must enable pipefail.
mi_e_dump_database() {
    mariadb-dump --defaults-extra-file="$1" --single-transaction --quick --routines --triggers "$2" |
        gzip -6 > "$3"
}

mi_e_archive_application() {
    tar --create --gzip --file="$2" --exclude='./var/cache' --exclude='./var/logs' -C "$1" .
}
