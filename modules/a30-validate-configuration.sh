#!/bin/bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib/module.sh" || exit 1
source "$MI_LIB_DIR/group-a.sh" || exit 1
# The desired state is read-only; apply records verification via the dispatcher.
check() { mi_a_preflight && mi_a_config_policy; }
verify() { check; }
apply() { check; }
mi_module_main a30 "$@"
