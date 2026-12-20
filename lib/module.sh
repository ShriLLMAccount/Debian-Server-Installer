# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Module discovery, execution, removal and run rollback.
#
# Module interface (modules/<name>/module.sh), see docs/MODULES.md:
#   MODULE_DESCRIPTION   one line
#   MODULE_ENABLE_KEY    schema key that enables the module
#   MODULE_REMOTE_RISK   1 if changes can cut off remote access (ssh, firewall)
#   module_supported     return 0, or print a reason and return 1 to skip
#   module_apply         converge the system to the configuration
#   module_verify        check the converged state; return non-zero on problems
#   module_remove        optional; default restores originals and unit states
#   module_reconcile     optional; reload services after a rollback/remove

# Canonical execution order.
DSI_MODULE_ORDER=(base networking ssh firewall updates tailscale headless power cooling battery gpu monitoring diagnostics containers)

# Exit status used by a module subshell to report "skipped".
DSI_RC_SKIPPED=3

module_list() { printf '%s\n' "${DSI_MODULE_ORDER[@]}"; }

module_exists() {
    local m
    for m in "${DSI_MODULE_ORDER[@]}"; do
        [[ $m == "$1" ]] && [[ -f $DSI_HOME/modules/$1/module.sh ]] && return 0
    done
    return 1
}

module_description() {
    sed -n 's/^MODULE_DESCRIPTION="\(.*\)"$/\1/p' "$DSI_HOME/modules/$1/module.sh" | head -n1
}

module_enable_key() {
    sed -n 's/^MODULE_ENABLE_KEY=\([A-Z_]*\)$/\1/p' "$DSI_HOME/modules/$1/module.sh" | head -n1
}

module_is_remote_risk() {
    grep -q '^MODULE_REMOTE_RISK=1$' "$DSI_HOME/modules/$1/module.sh"
}

module_enabled() {
    local key
    key=$(module_enable_key "$1")
    [[ -n $key ]] || return 0
    cfg_true "$key"
}

# Order a user-supplied module list canonically; die on unknown names.
module_select() {
    local want=("$@") m w out=()
    for w in "${want[@]}"; do
        module_exists "$w" || die "unknown module '$w' (available: ${DSI_MODULE_ORDER[*]})"
    done
    for m in "${DSI_MODULE_ORDER[@]}"; do
        if ((${#want[@]} == 0)); then
            if module_exists "$m"; then
                out+=("$m")
            else
                log_warn "module '$m' is not installed in $DSI_HOME/modules; ignoring"
            fi
            continue
        fi
        for w in "${want[@]}"; do
            [[ $w == "$m" ]] && out+=("$m")
        done
    done
    printf '%s\n' "${out[@]}"
}

# module_exec ACTION NAME  — run one module action in an isolated subshell.
# Writes "<name> <status> <changed>" to $DSI_MODULE_RESULTS.
module_exec() {
    local action=$1 name=$2 rc=0 changed_file
    changed_file=$(mktemp "$(dsi_tmpdir)/changed.XXXXXX")
    # shellcheck disable=SC2030,SC2031  # module state is intentionally subshell-local
    (
        set -Eeuo pipefail
        DSI_MODULE=$name
        DSI_CHANGED=0
        MODULE_DIR="$DSI_HOME/modules/$name"
        trap 'printf "%s" "$DSI_CHANGED" >"'"$changed_file"'"' EXIT
        if [[ ! -f $MODULE_DIR/module.sh ]]; then
            log_error "module '$name' has no module.sh"
            exit 1
        fi
        # shellcheck source=/dev/null
        source "$MODULE_DIR/module.sh" || exit 1
        local fn
        for fn in module_supported module_apply module_verify; do
            if ! declare -F "$fn" >/dev/null; then
                log_error "module '$name' does not define $fn"
                exit 1
            fi
        done
        case $action in
            apply)
                if ! module_supported; then
                    exit "$DSI_RC_SKIPPED"
                fi
                module_apply
                ;;
            verify)
                if ! module_supported >/dev/null 2>&1; then
                    exit "$DSI_RC_SKIPPED"
                fi
                module_verify
                ;;
            remove)
                if declare -F module_remove >/dev/null; then
                    module_remove
                else
                    module_remove_default
                fi
                if declare -F module_reconcile >/dev/null; then
                    module_reconcile
                fi
                ;;
            reconcile)
                if declare -F module_reconcile >/dev/null; then
                    module_reconcile
                fi
                ;;
            *)
                log_error "unknown module action '$action'"
                exit 2
                ;;
        esac
    ) || rc=$?
    local changed
    changed=$(cat "$changed_file" 2>/dev/null || echo 0)
    rm -f -- "$changed_file"
    local status=ok
    ((rc == DSI_RC_SKIPPED)) && status=skipped
    ((rc != 0 && rc != DSI_RC_SKIPPED)) && status=failed
    if [[ -n ${DSI_MODULE_RESULTS:-} ]]; then
        printf '%s %s %s\n' "$name" "$status" "${changed:-0}" >>"$DSI_MODULE_RESULTS"
    fi
    return "$rc"
}

# Restore a unit to a recorded previous state.
svc_restore_state() {
    local unit=$1 prev=$2 cur
    cur=$(svc_state "$unit")
    case $prev in
        enabled | enabled-runtime)
            [[ $cur == masked ]] && svc_unmask "$unit"
            [[ $cur == enabled* ]] || svc_enable "$unit"
            ;;
        masked)
            [[ $cur == masked ]] || svc_mask "$unit"
            ;;
        *)
            [[ $cur == masked ]] && svc_unmask "$unit"
            [[ $(svc_state "$unit") == enabled* ]] && svc_disable "$unit" --now
            ;;
    esac
    return 0
}

# Default removal: restore unit states and files to their pre-DSI state.
module_remove_default() {
    # shellcheck disable=SC2031  # called inside the module subshell
    local name=$DSI_MODULE ts mod action target detail unit p
    local -A first_prev=()
    local -a units=() paths=() pkgs=() groups=() dirs=()
    local failed=0
    while IFS=$'\t' read -r ts mod action target detail; do
        case $action in
            unit_enable | unit_disable | unit_mask | unit_unmask)
                if [[ -z ${first_prev[$target]+x} ]]; then
                    first_prev[$target]=$detail
                    units+=("$target")
                fi
                ;;
            pkg_install) pkgs+=("$target") ;;
            group_add) groups+=("$target") ;;
            mkdir) dirs+=("$target") ;;
        esac
    done < <(state_journal_for_module "$name")
    local g
    for g in "${groups[@]}"; do
        user_group_remove "${g%%:*}" "${g#*:}" || true
    done
    for unit in "${units[@]}"; do
        svc_restore_state "$unit" "${first_prev[$unit]}"
    done
    mapfile -t paths < <(state_original_paths_for_module "$name")
    local i
    for ((i = ${#paths[@]} - 1; i >= 0; i--)); do
        p=${paths[$i]}
        fs_restore_original "$p" || {
            log_error "could not restore $p"
            failed=1
        }
    done
    # Remove now-empty directories that DSI created, deepest first.
    for ((i = ${#dirs[@]} - 1; i >= 0; i--)); do
        p=$(dsi_path "${dirs[$i]}")
        if [[ -d $p && -z $(ls -A "$p" 2>/dev/null) ]]; then
            if is_dry_run; then log_dry "remove empty directory ${dirs[$i]}"; else
                rmdir -- "$p" && log_change "removed empty directory ${dirs[$i]}"
            fi
        fi
    done
    svc_daemon_reload
    if ((${#pkgs[@]} > 0)); then
        log_info "packages installed by $name were kept: ${pkgs[*]}"
        log_info "remove them manually if no longer needed (apt-get remove ...)"
    fi
    return "$failed"
}

# state_rollback_run RUN_ID [MODULE_FILTER(comma list)]
# Revert every change journalled in RUN_ID (optionally only for some modules).
state_rollback_run() {
    local id=$1 filter=${2:-} dir journal i line ts mod action target detail
    dir="$DSI_STATE_DIR/runs/$id"
    journal="$dir/journal.tsv"
    [[ -f $journal ]] || die "no journal for run '$id'"
    [[ $id != "$DSI_RUN_ID" ]] || die "cannot roll back the current run"
    local -a lines=() pkgs=() dirs=()
    local -A modules=()
    mapfile -t lines <"$journal"
    log_step "Rolling back run $id${filter:+ (modules: $filter)}"
    for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
        IFS=$'\t' read -r ts mod action target detail <<<"${lines[$i]}"
        if [[ -n $filter && ",$filter," != *",$mod,"* ]]; then
            continue
        fi
        DSI_MODULE=$mod
        modules[$mod]=1
        case $action in
            backup)
                fs_restore_from "$target" "$dir/backup$target" || log_warn "could not restore $target"
                ;;
            unit_enable | unit_disable | unit_mask | unit_unmask)
                svc_revert "$action" "$target" "$detail"
                ;;
            sysfs_write)
                if is_live_system && [[ -n $detail ]]; then
                    sysfs_write "$target" "$detail" || true
                fi
                ;;
            pkg_install) pkgs+=("$target") ;;
            mkdir) dirs+=("$target") ;;
            group_add) user_group_remove "${target%%:*}" "${target#*:}" || true ;;
        esac
    done
    DSI_MODULE=core
    local d
    for d in "${dirs[@]}"; do
        if [[ -d $(dsi_path "$d") ]] && [[ -z $(ls -A "$(dsi_path "$d")") ]]; then
            if is_dry_run; then
                log_dry "remove empty directory $d"
            else
                rmdir -- "$(dsi_path "$d")" && log_change "removed empty directory $d"
            fi
        fi
    done
    svc_daemon_reload
    local m
    for m in "${DSI_MODULE_ORDER[@]}"; do
        [[ -n ${modules[$m]:-} ]] || continue
        module_exec reconcile "$m" || log_warn "reconcile of $m reported a problem"
    done
    if ! is_dry_run; then
        printf 'rolled-back\n' >"$dir/status"
        printf 'rolled_back_by=%s\n' "$DSI_RUN_ID" >>"$dir/meta"
    fi
    if ((${#pkgs[@]} > 0)); then
        log_info "packages installed by that run were kept: ${pkgs[*]}"
    fi
}
