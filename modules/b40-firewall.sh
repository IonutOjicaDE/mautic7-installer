#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_base_ready && mi_b_ssh_confirmed && mi_require_commands ufw; }
apply() { mi_b_ufw_apply; }
verify() { mi_b_ssh_confirmed || return 20; mi_b_ufw_verify; }
mi_module_main b40 "$@"
