#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-d.sh" || exit 1
check() { mi_d_paths && mi_d_queue_check; }
apply() { mi_d_paths && mi_d_queue_apply; }
verify() { mi_d_paths || return 20; mi_d_queue_verify; }
mi_module_main d10 "$@"
