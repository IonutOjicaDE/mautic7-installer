#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-c.sh" || exit 1
check() { mi_c_paths && mi_c_permissions_check; }
apply() { mi_c_paths && mi_c_permissions_apply; }
verify() { mi_c_paths || return 20; mi_c_permissions_verify; }
mi_module_main c80 "$@"
