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
       install.sh [--resume]
Actions: --list | --plan | --status | --check | --resume | --module ID | --from ID
Without arguments: show backups and offer to start or continue a session.
Mutating actions require root and a trusted checkout.
--list needs no configuration; --check validates initial preflight and reports missing code.
On an active instance, --module c80 verifies and restores a missing c80 marker.
HELP
}
fail() { mi_error "$1"; exit "${2:-2}"; }
plain_start=no
(( $# != 0 )) || plain_start=yes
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
mi_require_root || fail 'Root required'
[[ -z $instance ]] || mi_valid_instance "$instance" || fail 'Invalid --instance'
host_state=/var/lib/mautic-installer/_host
recovery_record=$host_state/recovery-session
recovery_instance= recovery_name= recovery_digest= recovery_phase=
session_instance= session_phase= session_config=
declare -a backups=()
present() { [[ -f $BASE/modules/${names[$1]} && ! -L $BASE/modules/${names[$1]} ]]; }
trusted() { present "$1" && mi_safe_path "$BASE/modules/${names[$1]}"; }
timing_run_id="$EPOCHREALTIME-$BASHPID"
timing_fd= timing_call=0
run_module() {
    local module=$1 operation=$2 requested_by=${3:-$1}
    local context started finished start_uptime end_uptime elapsed_ms rc=0
    if [[ -z $timing_fd ]]; then
        mi_log_init "/var/log/mautic-installer/$instance/install.log" &&
            exec {timing_fd}>>"$MI_LOG_FILE" || fail 'Cannot open module timing journal' 20
    fi
    timing_call=$((timing_call + 1))
    context="run_id=$timing_run_id call=$timing_call module=$module action=$operation requested_by=$requested_by"
    started=$EPOCHREALTIME
    printf 'module_timing event=start time_unix=%s %s\n' "$started" "$context" >&"$timing_fd" ||
        fail 'Cannot record module start' 20
    # Linux uptime uses a monotonic clock and has centisecond precision.
    read -r start_uptime _ < /proc/uptime || fail 'Cannot read module timing clock' 20
    bash "$BASE/modules/${names[$module]}" "$operation" --config "$config" --instance "$instance" {timing_fd}>&- || rc=$?
    read -r end_uptime _ < /proc/uptime || fail 'Cannot read module timing clock' 20
    finished=$EPOCHREALTIME
    elapsed_ms=$(( (10#${end_uptime/./} - 10#${start_uptime/./}) * 10 ))
    printf 'module_timing event=end time_unix=%s %s duration_ms=%s exit_code=%s\n' \
        "$finished" "$context" "$elapsed_ms" "$rc" >&"$timing_fd" ||
        fail 'Cannot record module result' 20
    return "$rc"
}
repair_active_c80() (
    local locked_session marker expected_config=$session_config
    local recorded_recovery="$recovery_instance $recovery_name $recovery_digest $recovery_phase"
    [[ -z $instance || $instance == "$session_instance" ]] ||
        fail 'The active installation belongs to another instance' 20
    instance=$session_instance
    if [[ -n $recovery_instance ]]; then
        [[ $recovery_instance == "$instance" && $recovery_phase == activate ]] ||
            fail 'Host recovery has not reached activation' 20
        expected_config=/etc/mautic-installer/instances/$instance/recovery-install.conf
    fi
    [[ -z $expected_config || -z $config || $config == "$expected_config" ]] ||
        fail 'Use the configuration recorded for this installation' 20
    config=${expected_config:-${config:-/etc/mautic-installer/instances/$instance/install.conf}}
    local state=/var/lib/mautic-installer/$instance
    [[ ${names[c80]+x} ]] && trusted c80 || fail 'Missing or untrusted c80 module' 20
    mi_lock_acquire || fail 'Host installation lock unavailable' 20
    trap 'mi_lock_release' EXIT
    locked_session=$(mi_install_session_read "$host_state") &&
        [[ $locked_session == "$initial_session" ]] && mi_install_live_exists "$instance" ||
        fail 'Activation state changed before marker repair' 20
    mi_recovery_read "$recovery_record"; marker=$?
    [[ $marker == "$recovery_rc" &&
        "$recovery_instance $recovery_name $recovery_digest $recovery_phase" == "$recorded_recovery" ]] ||
        fail 'Host recovery state changed before marker repair' 20
    mi_state_status "$state" f40 || fail 'Activation verification marker is missing or invalid' 20
    mi_state_status "$state" c80; marker=$?
    [[ $marker == 0 || $marker == 10 ]] || fail 'Invalid c80 verification marker' 20
    run_module c80 check && run_module c80 verify ||
        fail 'Active c80 verification failed' 20
    if [[ $marker == 10 ]]; then
        mi_state_mark_verified "$state" c80 && mi_state_status "$state" c80 ||
            fail 'Cannot record c80 verification' 20
        printf 'Restored c80 verification marker for %s.\n' "$instance"
    else
        printf 'c80 verification marker is already valid for %s.\n' "$instance"
    fi
)
choose_continuation() {
    local label=$1 answer
    printf '  1) %s\n  0) Stop (default)\nSelect an action [0]: ' "$label"
    IFS= read -r answer && [[ $answer == 1 ]]
}
if [[ $action =~ ^(install|resume|module|from)$ ]]; then
    mi_safe_path "$BASE" && mi_safe_path "$manifest" || fail 'Untrusted installer checkout'
    source "$BASE/lib/recover-host.sh" || fail 'Host recovery helper unavailable'
    initial_session=$(mi_install_session_read "$host_state"); initial_session_rc=$?
    case $initial_session_rc in
        0) read -r session_instance session_phase session_config <<< "$initial_session";;
        10) ;;
        *) fail 'Invalid host installation session' 20;;
    esac
    mi_recovery_read "$recovery_record"; recovery_rc=$?
    [[ $recovery_rc == 0 || $recovery_rc == 10 ]] || fail 'Invalid host recovery session' 20

    if [[ $action == module && $selected == c80 && -n $session_instance ]] &&
        mi_install_live_exists "$session_instance"; then
        repair_active_c80
        exit $?
    fi

    if [[ $plain_start == yes || ( $action == install && $initial_session_rc == 10 && $recovery_rc == 10 ) ]]; then
        inventory_rc=0 number_backups=no
        [[ $initial_session_rc != 10 || $recovery_rc != 10 ]] || number_backups=yes
        mi_recovery_inventory "$number_backups" || inventory_rc=$?
        if [[ $session_phase == complete ]]; then
            printf 'Installation session: %s (complete).\n' "$session_instance"
        elif [[ -n $recovery_instance ]]; then
            printf 'Recovery session: %s from %s (phase: %s).\n' "$recovery_instance" "$recovery_name" "$recovery_phase"
        elif [[ -n $session_instance ]]; then
            printf 'New installation in progress: %s.\n' "$session_instance"
        else
            printf 'No installation or recovery session found.\n'
        fi
        if [[ $initial_session_rc == 10 && $recovery_rc == 10 ]]; then
            (( inventory_rc == 0 )) || fail 'Backup inventory unavailable' 20
            mi_recovery_choose || fail 'No installation or restore was started' 20
        fi
    fi

    [[ $session_phase != complete ]] || fail 'Installation already completed on this host' 20
    if [[ -n $session_instance ]] && mi_install_live_exists "$session_instance"; then
        fail 'Instance is already active; installation refused' 20
    fi
    if [[ -n $recovery_instance ]]; then
        [[ $action == install || $action == resume ]] || fail 'Use the installer to resume host recovery' 20
        [[ -z $config && ( -z $instance || $instance == "$recovery_instance" ) ]] ||
            fail 'Host recovery uses the instance and configuration in the selected backup' 20
        instance=$recovery_instance
        config=/etc/mautic-installer/instances/$instance/recovery-install.conf
        [[ ( $session_phase == running && $session_instance == "$instance" && -z $session_config ) ||
            ( $initial_session_rc == 10 && $recovery_phase =~ ^(prepare)?$ ) ]] ||
            fail 'Installation already completed, belongs to another instance, or has invalid state' 20
        if [[ $action == install && -n $recovery_phase ]]; then
            case $recovery_phase in
                prepare) continuation='Continue preparing recovery from the same backup';;
                import) continuation='Restart the import from the same backup';;
                ready) continuation='Review activation of the restored instance';;
                activate) continuation='Continue the approved activation';;
            esac
            choose_continuation "$continuation" || fail 'Host recovery paused' 20
        fi
    elif [[ $session_phase == running ]]; then
        if [[ -z $instance && ( $action == install || $action == resume ) ]]; then instance=$session_instance; fi
        [[ $instance == "$session_instance" ]] || fail 'Running installation belongs to another instance' 20
        if [[ -n $session_config ]]; then
            [[ -z $config || $config == "$session_config" ]] ||
                fail 'Use the configuration recorded for this installation' 20
            config=$session_config
        fi
        if [[ $plain_start == yes ]]; then
            choose_continuation 'Continue the running new installation' || fail 'Installation paused' 20
        fi
    fi
fi
mi_valid_instance "$instance" || fail 'Valid --instance required for a new installation'
config=${config:-/etc/mautic-installer/instances/$instance/install.conf}
state=/var/lib/mautic-installer/$instance
# Test suites use a private copy of this script with paths substituted, not a production override.
load_config() { mi_config_load "$config" && mi_config_validate "$instance" || fail 'Configuration rejected'; }
select_enabled() {
    local id secrets=/etc/mautic-installer/instances/$instance/secrets
    for id in "${ids[@]}"; do
        enabled[$id]=yes
        case ${gates[$id]} in
            tls) [[ ${MI_CONFIG[TLS_MODE]} != disabled ]] || enabled[$id]=no;;
            ses) [[ -z $recovery_instance ]] && mi_ses_inputs_present "$secrets" || enabled[$id]=no;;
            sns) [[ -z $recovery_instance ]] && mi_sns_input_present "$secrets" || enabled[$id]=no;;
        esac
    done
}
if [[ -n $recovery_instance ]]; then
    mi_recovery_load_inputs || fail 'Host recovery inputs are unavailable or incompatible' 20
else
    load_config
fi
select_enabled
# Review only when the enabled dependency tree requires plugin installation.
review_plugins() {
    local registry
    local -a registry_options
    [[ ${needed[d20]+x} ]] || return 0
    if command -v python3 >/dev/null 2>&1; then
        registry=$BASE/config/plugins.json
        registry_options=("--mautic-version=${MI_CONFIG[MAUTIC_VERSION]}")
        if [[ ${enabled[d30]:-no} == yes || ${enabled[d40]:-no} == yes ]]; then
            registry_options+=(--require-ses)
        fi
        if ! python3 -B "$BASE/lib/group-d-plugin.py" review "$registry" "${registry_options[@]}"; then
            if [[ -z $recovery_instance && $action != check && -t 0 && -t 1 ]]; then
                mi_safe_path "$registry" || fail 'Untrusted plugin registry'
                bash "$BASE/plugins.sh" --file "$registry" "${registry_options[@]}" || fail 'Plugin registry rejected'
            else
                fail 'Plugin registry rejected; review with bash plugins.sh'
            fi
        fi
        # Source review is possible before mutation when Git and a terminal exist.
        if [[ -z $recovery_instance && $action != check && -t 0 && -t 1 ]] && command -v git >/dev/null 2>&1; then
            if ! python3 -B "$BASE/lib/group-d-plugin.py" review "$registry" --sources "${registry_options[@]}"; then
                bash "$BASE/plugins.sh" --file "$registry" --sources "${registry_options[@]}" || fail 'Plugin source review rejected'
            fi
        fi
    fi
}
if [[ -n $selected ]]; then
    [[ ${names[$selected]+x} ]] || fail 'Unknown selected module'
    [[ ${enabled[$selected]} == yes ]] || fail 'Selected module disabled'
fi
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
            run_module "$id" verify status >/dev/null; rc=$?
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
    review_plugins
    # Future prerequisites (e.g. installed database) cannot hold on a fresh host.
    for id in a10 a20 a30; do
        [[ ${needed[$id]+x} ]] || continue
        run_module "$id" check preflight || fail "Initial check failed: $id" 20
    done
    printf 'Configuration, manifest, module availability and initial checks passed.\n'; exit 0
fi
mi_lock_acquire || fail 'Host installation lock unavailable' 20
trap 'mi_lock_release' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
locked_session=$(mi_install_session_read "$host_state"); locked_session_rc=$?
[[ $locked_session_rc == "$initial_session_rc" && $locked_session == "$initial_session" ]] ||
    fail 'Installation session changed while waiting for the lock; rerun the installer' 20
if [[ -n $recovery_instance ]]; then
    locked_choice="$recovery_instance $recovery_name $recovery_digest $recovery_phase"
    mi_recovery_read "$recovery_record"; recovery_rc=$?
    if [[ $recovery_rc == 0 ]]; then
        [[ $locked_choice == "$recovery_instance $recovery_name $recovery_digest $recovery_phase" ]] ||
            fail 'Host recovery changed while waiting for the lock; rerun the installer' 20
    else
        [[ $recovery_rc == 10 && -z $recovery_phase ]] || fail 'Host recovery state changed; rerun the installer' 20
    fi
    mi_recovery_verify_source || fail 'Host recovery backup verification failed' 20
elif [[ -e $recovery_record || -L $recovery_record ]]; then
    fail 'A host recovery session exists; rerun the installer' 20
fi
mi_install_session_status "$host_state" "$instance"; session_rc=$?
case $session_rc in
    0)
        # Activation may have succeeded immediately before an interruption.
        ! mi_install_live_exists "$instance" || fail 'Instance is already active; installation refused' 20
        [[ $action != install ]] || action=resume
        ;;
    10)
        if [[ -n $recovery_instance ]]; then
            mi_recovery_check_destination || fail 'Host recovery requires a clean destination' 20
        elif existing_mautic=$(mi_install_existing_mautic); then
            fail "Mautic already exists without a running installation: $existing_mautic" 20
        fi
        [[ $action == install || $recovery_phase == prepare ]] || fail 'No running installation to resume' 20
        ;;
    *) fail 'Installation already completed, belongs to another instance, or has invalid state' 20;;
esac
if [[ -n $recovery_instance ]]; then
    if [[ -z $recovery_phase ]]; then
        [[ $session_rc == 10 ]] || fail 'An installation started while the backup was being selected' 20
        mi_ensure_private_dir "$host_state" && mi_recovery_write "$recovery_record" prepare ||
            fail 'Cannot record host recovery selection' 20
    fi
    mi_recovery_prepare || fail 'Cannot prepare configuration and credentials from the selected backup' 20
    export MI_INSTALL_RECOVERY_RUN=$instance
fi
load_config; select_enabled
if [[ -n $selected && ${enabled[$selected]} != yes ]]; then fail 'Selected module disabled after config reload'; fi
prepare_queue
review_plugins
# Validate initial checks under lock before any module modifies the host.
for id in a10 a20 a30; do
    [[ ${needed[$id]+x} ]] || continue
    run_module "$id" check preflight || fail "Initial check failed: $id" 20
done
if [[ $session_rc == 10 ]]; then
    recorded_config=
    [[ -n $recovery_instance ]] || recorded_config=$config
    mi_install_session_write "$host_state" "$instance" running "$recorded_config" || fail 'Cannot record installation start' 20
fi
live_verify() {
    local id=$1 rc=0
    [[ ${verified[$id]+x} ]] && return 0
    run_module "$id" verify "${2:-$id}" || rc=$?
    # f40 can record verified preparation before its atomic publication.
    if [[ $id == f40 && ${3:-} == allow-pending-activation && $rc == 10 ]]; then return 0; fi
    [[ $rc == 0 ]] || fail "Prerequisite or previous stage not satisfied: $id" 20
    verified[$id]=1
}
verify_deps() {
    local id=$1 requested_by=${2:-$1} dep
    local -a list=()
    [[ ${deps[$id]} != - ]] || return 0
    IFS=, read -r -a list <<< "${deps[$id]}"
    for dep in "${list[@]}"; do
        [[ ${enabled[$dep]} == yes ]] || continue
        verify_deps "$dep" "$requested_by"
        live_verify "$dep" "$requested_by"
    done
}
# Resume never blindly trusts a marker; reject all recorded drift before applying anything.
restore_selected_backup() {
    mi_recovery_verify_source || fail 'Host recovery backup verification failed' 20
    # Call the transaction as a standalone command so its errexit stays enabled.
    mi_recovery_restore
    local rc=$?
    [[ $rc == 0 ]] || fail 'Host recovery failed; rerun the installer with the same backup' 20
    mi_recovery_write "$recovery_record" ready || fail 'Cannot record completed import' 20
}
if [[ $recovery_phase == import ]]; then restore_selected_backup; fi
if [[ $action == resume || $action == from ]]; then
    for id in "${ids[@]}"; do
        [[ ${needed[$id]+x} ]] || continue
        mi_state_status "$state" "$id"; rc=$?
        case $rc in
            0) live_verify "$id" recorded-state allow-pending-activation;;
            10) :;;
            *) fail "Invalid state marker: $id" 20;;
        esac
    done
fi
if [[ $action == from ]]; then
    for id in "${ids[@]}"; do
        [[ $id != "$selected" ]] || break
        [[ ${enabled[$id]} == yes ]] || continue
        live_verify "$id" "$selected"
    done
fi
for id in "${queue[@]}"; do
    if [[ -n $recovery_instance ]]; then
        case $id in
            c70)
                if [[ $recovery_phase == prepare ]]; then
                    verified=()
                    verify_deps "$id"
                    mi_recovery_write "$recovery_record" import || fail 'Cannot record import start' 20
                    restore_selected_backup
                fi
                ;;
            c80|d*) ;;
            e10)
                [[ $recovery_phase != prepare ]] || fail 'Host recovery did not import the backup' 20
                if [[ $recovery_phase == ready ]]; then
                    live_verify c80 "$id"
                    [[ ${MI_CONFIG[TLS_MODE]} == production ]] ||
                        fail 'Restored instance is private; public activation requires production TLS' 20
                    if ! mi_recovery_activate; then
                        printf 'Activation deferred. Run bash install.sh to reopen the menu.\n'
                        exit 0
                    fi
                    mi_recovery_write "$recovery_record" activate || fail 'Cannot record activation approval' 20
                fi
                ;;
            e*|f*)
                [[ $recovery_phase == activate ]] || fail 'Host recovery has not been approved for activation' 20
                ;;
            *) [[ $recovery_phase == prepare ]] || continue;;
        esac
    fi
    verified=()
    verify_deps "$id"
    printf 'APPLY %s %s\n' "$id" "${names[$id]}"
    run_module "$id" apply || fail "Module failed: $id" 20
    # f40 publishes live as its final operation after verification and recording.
    if [[ $id == f40 ]]; then
        mi_install_session_write "$host_state" "$instance" complete || fail 'Cannot record installation completion' 20
        continue
    fi
    # Recheck the module even if its own dispatcher reports success.
    unset 'verified[$id]'
    live_verify "$id"
    mi_state_status "$state" "$id" || fail "Verified state marker missing or invalid: $id" 20
done
printf 'Requested module sequence verified successfully.\n'
