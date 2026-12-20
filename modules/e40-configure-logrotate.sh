#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-e.sh" || exit 1
check() { mi_e_paths && mi_e_services && mi_e_logrotate_check; }
apply() { mi_e_paths && mi_e_services && mi_e_logrotate_apply; }
verify() { mi_e_paths && mi_e_services || return 20; mi_e_logrotate_verify; }
mi_module_main e40 "$@"
