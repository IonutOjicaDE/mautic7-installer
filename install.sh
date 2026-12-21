#!/bin/bash
# Orchestrate trusted modules; never source executable module code.
set +x
set -u -o pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
source "$BASE/lib/module.sh" || exit 2
export LC_ALL=C
usage() {
    cat <<'HELP'
Usage: install.sh --instance ID [--config FILE] [ACTION]
Actions: --list | --plan | --status | --check | --resume | --module ID | --from ID
Default: apply all enabled modules. Mutating actions require root and a trusted checkout.
--list needs no configuration; --check validates initial preflight and reports missing code.
HELP
}
fail() { mi_error "$1"; exit "${2:-2}"; }
action=install; selected=; instance=; config=; action_set=0
while (( $# )); do
    case $1 in
        --help|-h) usage; exit 0;;
        --instance|--config) [[ $# -ge 2 && -n $2 && $2 != --* ]] || fail "Missing argument: $1"
            if [[ $1 == --instance ]]; then [[ -z $instance ]] || fail 'Duplicate instance'; instance=$2
            else [[ -z $config ]] || fail 'Duplicate config'; config=$2; fi; shift 2;;
        --list|--plan|--status|--check|--resume|--module|--from)
            (( action_set == 0 )) || fail 'Select only one action'
            action_set=1; action=${1#--}; shift
            if [[ $action == module || $action == from ]]; then
                [[ $# -ge 1 ]] && mi_valid_module "$1" || fail 'Invalid module ID'; selected=$1; shift
            fi;;
        *) fail "Unknown argument: $1";;
    esac
done
manifest=$BASE/modules/manifest.conf
declare -a ids=() queue=()
declare -A names=() gates=() deps=() enabled=() needed=() verified=()
load_manifest() {
    local line id name gate dependencies dep
    local -a list=()
    [[ -f $manifest ]] || fail 'Manifest missing'
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -z $line || $line == \#* ]] && continue
        [[ $line =~ ^([a-f][0-9]{2})\|([a-f][0-9]{2}-[a-z0-9-]+\.sh)\|(always|tls|ses|sns)\|(-|[a-f][0-9]{2}(,[a-f][0-9]{2})*)$ ]] || fail 'Malformed manifest row'
        IFS='|' read -r id name gate dependencies <<< "$line"
        [[ $name == "$id-"* && ! ${names[$id]+x} ]] || fail "Duplicate ID or invalid name: $id"
        if [[ $dependencies != - ]]; then
            IFS=, read -r -a list <<< "$dependencies"
            for dep in "${list[@]}"; do [[ ${names[$dep]+x} ]] || fail "Dependency must precede $id: $dep"; done
        fi
        ids+=("$id"); names[$id]=$name; gates[$id]=$gate; deps[$id]=$dependencies
    done < "$manifest"
    (( ${#ids[@]} > 0 )) || fail 'Empty manifest'
}
load_manifest
if [[ $action == list ]]; then
    for id in "${ids[@]}"; do printf '%s %s [%s] deps=%s\n' "$id" "${names[$id]}" "${gates[$id]}" "${deps[$id]}"; done
    exit 0
fi
mi_require_root && mi_valid_instance "$instance" || fail 'Valid --instance and root required'
config=${config:-/etc/mautic-installer/instances/$instance/install.conf}
state=/var/lib/mautic-installer/$instance
# Test suites use a private copy of this script with paths substituted, not a production override.
load_config() { mi_config_load "$config" && mi_config_validate "$instance" || fail 'Configuration rejected'; }
select_enabled() {
    local id
    for id in "${ids[@]}"; do
        enabled[$id]=yes
        case ${gates[$id]} in
            tls) [[ ${MI_CONFIG[TLS_MODE]} != disabled ]] || enabled[$id]=no;;
            ses) enabled[$id]=${MI_CONFIG[ENABLE_SES]};;
            sns) enabled[$id]=${MI_CONFIG[ENABLE_SNS]};;
        esac
    done
}
load_config; select_enabled
# Validate the registry before host changes when Python is available.
# Interactive corrections require explicit confirmation before writing the file.
if [[ $action == install || $action == resume || $action == module || $action == from || $action == check ]]; then
    if command -v python3 >/dev/null 2>&1; then
        registry=$BASE/config/plugins.json
        registry_options=("--mautic-version=${MI_CONFIG[MAUTIC_VERSION]}")
        [[ ${MI_CONFIG[ENABLE_SES]} != yes ]] || registry_options+=(--require-ses)
        if ! python3 -B "$BASE/lib/group-d-plugin.py" review "$registry" "${registry_options[@]}"; then
            if [[ $action != check && -t 0 && -t 1 ]]; then
                mi_safe_path "$registry" || fail 'Untrusted plugin registry'
                bash "$BASE/plugins.sh" --file "$registry" "${registry_options[@]}" || fail 'Plugin registry rejected'
            else
                fail 'Plugin registry rejected; review with bash plugins.sh'
            fi
        fi
        # Source review is possible before mutation when Git and a terminal exist.
        if [[ $action == install || $action == resume || $action == from || $selected == d20 ]] &&
           [[ -t 0 && -t 1 ]] && command -v git >/dev/null 2>&1; then
            if ! python3 -B "$BASE/lib/group-d-plugin.py" review "$registry" --sources "${registry_options[@]}"; then
                bash "$BASE/plugins.sh" --file "$registry" --sources "${registry_options[@]}" || fail 'Plugin source review rejected'
            fi
        fi
    fi
fi
if [[ -n $selected ]]; then
    [[ ${names[$selected]+x} ]] || fail 'Unknown selected module'
    [[ ${enabled[$selected]} == yes ]] || fail 'Selected module disabled'
fi
present() { [[ -f $BASE/modules/${names[$1]} && ! -L $BASE/modules/${names[$1]} ]]; }
trusted() { present "$1" && mi_safe_path "$BASE/modules/${names[$1]}"; }
run_module() { bash "$BASE/modules/${names[$1]}" "$2" --config "$config" --instance "$instance"; }
status_label() {
    local id=$1 rc
    if [[ ${enabled[$id]} == no ]]; then printf 'disabled'; return; fi
    if ! present "$id"; then printf 'missing'; return; fi
    if ! trusted "$id"; then printf 'untrusted'; return; fi
    mi_state_status "$state" "$id"; rc=$?
    case $rc in 0) printf 'recorded';; 10) printf 'unrecorded';; *) printf 'invalid-marker';; esac
}
if [[ $action == plan || $action == status ]]; then
    for id in "${ids[@]}"; do
        label=$(status_label "$id")
        if [[ $action == status && $label =~ ^(recorded|unrecorded)$ ]]; then
            run_module "$id" verify >/dev/null; rc=$?
            case $rc in 0) label+=/satisfied;; 10) label+=/not-satisfied;; *) label+=/verify-error;; esac
        fi
        printf '%s %-38s %s\n' "$id" "${names[$id]}" "$label"
    done
    exit 0
fi
# Missing or untrusted code must be detected before any persistent mutation.
mi_safe_path "$BASE" && mi_safe_path "$manifest" || fail 'Untrusted installer checkout'
require_tree() {
    local id=$1 dep
    local -a list=()
    [[ ${enabled[$id]} == yes ]] || return 0
    [[ ! ${needed[$id]+x} ]] || return 0
    needed[$id]=1
    if [[ ${deps[$id]} != - ]]; then
        IFS=, read -r -a list <<< "${deps[$id]}"
        for dep in "${list[@]}"; do require_tree "$dep"; done
    fi
}
prepare_queue() {
    local id started=0
    queue=(); needed=(); verified=()
    [[ $action == from ]] || started=1
    for id in "${ids[@]}"; do
        [[ $id != "$selected" ]] || started=1
        [[ ${enabled[$id]} == yes ]] || continue
        if [[ $action == module && $id != "$selected" ]]; then continue; fi
        # --from requires all preceding enabled stages to be healthy, even unrelated ones.
        require_tree "$id"
        (( started )) && queue+=("$id")
    done
    for id in "${ids[@]}"; do
        [[ ${needed[$id]+x} ]] || continue
        trusted "$id" || fail "Missing or untrusted module: ${names[$id]}" 20
    done
}
prepare_queue
if [[ $action == check ]]; then
    # Future prerequisites (e.g. installed database) cannot hold on a fresh host.
    for id in a10 a20 a30; do
        [[ ${needed[$id]+x} ]] || continue
        run_module "$id" check || fail "Initial check failed: $id" 20
    done
    printf 'Configuration, manifest, module availability and initial checks passed.\n'; exit 0
fi
mi_lock_acquire || fail 'Host installation lock unavailable' 20
trap 'mi_lock_release' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
load_config; select_enabled
if [[ -n $selected && ${enabled[$selected]} != yes ]]; then fail 'Selected module disabled after config reload'; fi
prepare_queue
# Validate initial checks under lock before any module modifies the host.
for id in a10 a20 a30; do
    [[ ${needed[$id]+x} ]] || continue
    run_module "$id" check || fail "Initial check failed: $id" 20
done
live_verify() {
    local id=$1
    [[ ${verified[$id]+x} ]] && return 0
    run_module "$id" verify || fail "Prerequisite or previous stage not satisfied: $id" 20
    verified[$id]=1
}
verify_deps() {
    local id=$1 dep
    local -a list=()
    [[ ${deps[$id]} != - ]] || return 0
    IFS=, read -r -a list <<< "${deps[$id]}"
    for dep in "${list[@]}"; do
        [[ ${enabled[$dep]} == yes ]] || continue
        verify_deps "$dep"
        live_verify "$dep"
    done
}
# Resume never blindly trusts a marker; reject all recorded drift before applying anything.
if [[ $action == resume || $action == from ]]; then
    for id in "${ids[@]}"; do
        [[ ${needed[$id]+x} ]] || continue
        mi_state_status "$state" "$id"; rc=$?
        case $rc in 0) live_verify "$id";; 10) :;; *) fail "Invalid state marker: $id" 20;; esac
    done
fi
if [[ $action == from ]]; then
    for id in "${ids[@]}"; do
        [[ $id != "$selected" ]] || break
        [[ ${enabled[$id]} == yes ]] || continue
        live_verify "$id"
    done
fi
for id in "${queue[@]}"; do
    verified=()
    verify_deps "$id"
    printf 'APPLY %s %s\n' "$id" "${names[$id]}"
    run_module "$id" apply || fail "Module failed: $id" 20
    # Recheck the module even if its own dispatcher reports success.
    unset 'verified[$id]'
    live_verify "$id"
    mi_state_status "$state" "$id" || fail "Verified state marker missing or invalid: $id" 20
done
printf 'Requested module sequence verified successfully.\n'
