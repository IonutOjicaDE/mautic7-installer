#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-f.sh" || exit 1
check() { mi_f_paths && mi_f_summary_check; }
apply() { mi_f_paths && mi_f_summary_apply; }
verify() { mi_f_paths || return 20; mi_f_summary_verify; }
publish() { mi_f_publish_live; }
mi_module_main f40 "$@"
