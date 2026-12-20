#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-b.sh" || exit 1
check() { mi_b_ready && mi_require_commands dpkg-query; }
apply() { mi_b_base_list; mi_b_install "${MI_B_PACKAGES[@]}"; }
verify() { mi_b_base_list; mi_b_packages "${MI_B_PACKAGES[@]}"; }
mi_module_main b20 "$@"
