#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_base_ready && mi_b_imap_verify; }
apply() { mi_b_fpm_apply; }
verify() { mi_b_fpm_verify; }
mi_module_main b90 "$@"
