#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_preflight && mi_b_dpkg_clean && mi_require_commands apt-get apt-config date; }
apply() { mi_b_update_apply; }
verify() { mi_b_update_status; }
mi_module_main b10 "$@"
