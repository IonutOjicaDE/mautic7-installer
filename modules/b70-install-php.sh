#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_php_check; }
apply() { mi_b_php_apply; }
verify() { mi_b_php_verify; }
mi_module_main b70 "$@"
