#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-e.sh" || exit 1
check() { mi_e_paths && mi_e_services && mi_e_unattended_check; }
apply() { mi_e_paths && mi_e_services && mi_e_unattended_apply; }
verify() { mi_e_paths && mi_e_services || return 20; mi_e_unattended_verify; }
mi_module_main e60 "$@"
