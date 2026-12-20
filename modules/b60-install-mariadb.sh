#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_db_check; }
apply() { mi_b_install mariadb-server mariadb-client && mi_b_start mariadb.service; }
verify() { mi_b_db_verify; }
mi_module_main b60 "$@"
