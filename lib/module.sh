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

# Helpers referenced by systemd units are copied here so that units never
# depend on where the repository checkout lives (and work under --root).
DSI_HELPER_DIR=/usr/local/lib/dsi

# install_helper NAME — install scripts/NAME as $DSI_HELPER_DIR/NAME (0755).
install_helper() {
    local name=$1
    [[ -f $DSI_HOME/scripts/$name ]] || {
        log_error "helper scripts/$name is missing from $DSI_HOME"
        return 1
    }
    ensure_file "$DSI_HELPER_DIR/$name" 0755 root:root <"$DSI_HOME/scripts/$name"
}

# helper_path NAME — the helper's path as seen from this process (honours --root).
helper_path() { dsi_path "$DSI_HELPER_DIR/$1"; }

# DSI's Python tools are shared by several modules (monitoring, diagnostics),
# so they are installed as program files, like a package: written atomically
# when they differ, not journalled per module, and kept on rollback/remove
# (ADR-015). Layout: $DSI_HELPER_DIR/python/dsi/*.py and entry points
# $DSI_HELPER_DIR/<tool>, linked from /usr/local/sbin/<tool>.
DSI_PY_TOOLS=(dsi-sysmon dsi-rapl-logger dsi-power-summary dsi-thermal-test)

_install_program_file() {
    local src=$1 dest=$2 mode=$3 target tmp
    target=$(dsi_path "$dest")
    if [[ -f $target && ! -L $target ]] && cmp -s -- "$src" "$target" &&
        [[ $(stat -c '%a' "$target") == "${mode#0}" ]]; then
        return 0
    fi
    if is_dry_run; then
        log_dry "install program file $dest"
        mark_changed
        return 0
    fi
    mkdir -p -- "$(dirname "$target")"
    tmp=$(mktemp "$(dirname "$target")/.dsi-new.XXXXXX")
    cat -- "$src" >"$tmp"
    chmod "$mode" "$tmp"
    mv -f -- "$tmp" "$target"
    log_change "installed $dest"
    mark_changed
}

install_python_tools() {
    local f t changed=0
    for f in "$DSI_HOME"/python/dsi/*.py; do
        DSI_LAST_CHANGED=0
        _install_program_file "$f" "$DSI_HELPER_DIR/python/dsi/${f##*/}" 0644
        [[ $DSI_LAST_CHANGED == 1 ]] && changed=1
    done
    for t in "${DSI_PY_TOOLS[@]}"; do
        DSI_LAST_CHANGED=0
        _install_program_file "$DSI_HOME/bin/$t" "$DSI_HELPER_DIR/$t" 0755
        [[ $DSI_LAST_CHANGED == 1 ]] && changed=1
        local link
        link=$(dsi_path "/usr/local/sbin/$t")
        if [[ $(readlink "$link" 2>/dev/null) != "$DSI_HELPER_DIR/$t" ]]; then
            if [[ -e $link && ! -L $link ]]; then
                log_warn "/usr/local/sbin/$t exists and is not a link; not replacing it"
            elif is_dry_run; then
                log_dry "link /usr/local/sbin/$t -> $DSI_HELPER_DIR/$t"
                changed=1
            else
                mkdir -p -- "$(dirname "$link")"
                ln -sfn -- "$DSI_HELPER_DIR/$t" "$link"
                log_change "linked /usr/local/sbin/$t"
                changed=1
            fi
        fi
    done
    DSI_LAST_CHANGED=$changed
}

# render_template FILE [KEY VALUE]... — print services/FILE with @KEY@
# replaced by VALUE (plain string replacement; values are schema-validated).
render_template() {
    local file=$DSI_HOME/services/$1 text k v
    shift
    [[ -f $file ]] || {
        log_error "missing template services/${file##*/}"
        return 1
    }
    text=$(<"$file")
    while (($# >= 2)); do
        k=$1 v=$2
        shift 2
        text=${text//@"$k"@/"$v"}
    done
    if [[ $text =~ @[A-Z_]+@ ]]; then
        log_error "template ${file##*/} has an unreplaced placeholder ${BASH_REMATCH[0]}"
        return 1
    fi
    printf '%s\n' "$text"
}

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

# module_check_names NAME... — die on unknown module names. Call it as a plain
# command before `mapfile ... < <(module_select ...)`: a die inside the
# process substitution would not stop the caller.
module_check_names() {
    local w
    for w in "$@"; do
        module_exists "$w" || die "unknown module '$w' (available: ${DSI_MODULE_ORDER[*]})"
    done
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

# module_exec ACTION NAME  — run one module action in a separate bash process.
# Writes "<name> <status> <changed>" to $DSI_MODULE_RESULTS.
#
# Why a process and not a ( subshell ): callers use `module_exec ... || rc=$?`,
# and bash ignores errexit for everything run from an `||`/`if` context,
# subshells included, even after an explicit `set -e` inside them. A failing
# command in a module would then not stop the module (and a failure that is
# not the last command would be reported as success). A fresh process gets
# working errexit. The effective configuration is handed over as a
# `declare -p` snapshot in the private DSI_TMP directory (ADR-016).
module_exec() {
    local action=$1 name=$2 rc=0 changed_file state
    changed_file=$(mktemp "$(dsi_tmpdir)/changed.XXXXXX")
    state=$(mktemp "$(dsi_tmpdir)/state.XXXXXX")
    _module_state_save >"$state"
    "${BASH:-bash}" "$DSI_HOME/lib/run-module.sh" "$action" "$name" "$state" "$changed_file" || rc=$?
    rm -f -- "$state"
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

# Print the engine state a module process needs, as `declare -p` lines.
_module_state_save() {
    local v
    for v in DSI_HOME DSI_ROOT DSI_SYSFS_ROOT DSI_DRY_RUN DSI_ASSUME_YES DSI_VERBOSE DSI_QUIET \
        DSI_UNATTENDED DSI_LOG_FILE DSI_RUN_ID DSI_RUN_DIR DSI_TMP DSI_MODULE_RESULTS \
        DSI_PROFILE_RESOLVED DSI_CONFIG_FILE DSI_SYSTEMD_RUN_DIR OPT_FIRSTBOOT; do
        if [[ -v $v ]]; then declare -p "$v"; fi
    done
    declare -p DSI_SCHEMA_KEYS DSI_SCHEMA_TYPE DSI_SCHEMA_DEFAULT DSI_CFG DSI_CFG_SRC
}

# _module_run_action ACTION — body of lib/run-module.sh (module already sourced).
# Must be called as a plain command so that errexit applies to the module.
_module_run_action() {
    local fn
    for fn in module_supported module_apply module_verify; do
        if ! declare -F "$fn" >/dev/null; then
            log_error "module '$DSI_MODULE' does not define $fn"
            exit 1
        fi
    done
    case $1 in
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
            log_error "unknown module action '$1'"
            exit 2
            ;;
    esac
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
    local -A first_prev=() first_meta=()
    local -a units=() paths=() pkgs=() groups=() dirs=() metas=()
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
            dir_meta)
                if [[ -z ${first_meta[$target]+x} ]]; then
                    first_meta[$target]=$detail
                    metas+=("$target")
                fi
                ;;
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
    for p in "${metas[@]}"; do
        fs_restore_dir_meta "$p" "${first_meta[$p]}" || failed=1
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
    local -A modules=() present=() reverted=() skipped=()
    local m
    while IFS= read -r m; do
        [[ -n $m ]] && reverted[$m]=1
    done < <(state_run_reverted_modules "$id")
    mapfile -t lines <"$journal"
    log_step "Rolling back run $id${filter:+ (modules: $filter)}"
    for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
        IFS=$'\t' read -r ts mod action target detail <<<"${lines[$i]}"
        [[ -n $mod ]] || continue # a line cut short by an interruption
        present[$mod]=1
        if [[ -n $filter && ",$filter," != *",$mod,"* ]]; then
            continue
        fi
        # Reverting a module twice would restore its old backups over any
        # change made since (e.g. by a later apply).
        if [[ -n ${reverted[$mod]:-} ]]; then
            skipped[$mod]=1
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
            dir_meta) fs_restore_dir_meta "$target" "$detail" || true ;;
            group_add) user_group_remove "${target%%:*}" "${target#*:}" || true ;;
        esac
    done
    DSI_MODULE=core
    if ((${#skipped[@]} > 0)); then
        log_info "already rolled back earlier, left as they are: ${!skipped[*]}"
    fi
    ((${#modules[@]} > 0)) || log_info "nothing left to revert in run $id"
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
    ((${#modules[@]} == 0)) || svc_daemon_reload
    for m in "${DSI_MODULE_ORDER[@]}"; do
        [[ -n ${modules[$m]:-} ]] || continue
        module_exec reconcile "$m" || log_warn "reconcile of $m reported a problem"
    done
    if ! is_dry_run; then
        local complete=1
        for m in "${!modules[@]}"; do
            reverted[$m]=1
            printf '%s\n' "$m" >>"$dir/rolled-back-modules"
        done
        for m in "${!present[@]}"; do
            [[ -n ${reverted[$m]:-} ]] || complete=0
        done
        # Only a run with nothing left to revert counts as rolled back, so
        # `rollback --last` and the automatic revert still find the rest.
        if ((complete)); then
            printf 'rolled-back\n' >"$dir/status"
        else
            printf 'partially-rolled-back\n' >"$dir/status"
        fi
        printf 'rolled_back_by=%s modules=%s\n' "$DSI_RUN_ID" "$(printf '%s\n' "${!modules[@]}" | sort | paste -sd, -)" \
            >>"$dir/meta"
    fi
    if ((${#pkgs[@]} > 0)); then
        log_info "packages installed by that run were kept: ${pkgs[*]}"
    fi
}
