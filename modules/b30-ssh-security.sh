#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_base_ready && mi_b_ssh_confirmed; }
apply() { mi_b_ssh_confirmed; }
verify() { mi_b_ssh_confirmed; }
mi_module_main b30 "$@"
