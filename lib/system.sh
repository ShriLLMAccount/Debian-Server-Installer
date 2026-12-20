# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# systemd, APT and sysfs helpers. All mutations are journalled and honour dry-run.

# ---------------------------------------------------------------- systemd ----

_systemctl() {
    if [[ -n $DSI_ROOT ]]; then
        systemctl --root="$DSI_ROOT" "$@"
    else
        systemctl "$@"
    fi
}

# _svc_job VERB UNIT — systemctl start/stop/restart/reload-or-restart with a
# time limit. These wait for the unit's job, and a job ordered after
# something that waits for this dsi run (an ordering cycle, e.g. a unit
# ordered after multi-user.target started from first-boot provisioning)
# would wait forever. On timeout systemctl gives up but the job stays queued
# and runs later; dsi warns and carries on (`dsi verify` sees the result).
DSI_SVC_JOB_TIMEOUT=${DSI_SVC_JOB_TIMEOUT:-300}
_svc_job() {
    local verb=$1 unit=$2 rc=0
    run_cmd timeout "$DSI_SVC_JOB_TIMEOUT" systemctl "$verb" "$unit" || rc=$?
    if ((rc == 124)); then
        log_warn "systemctl $verb $unit did not finish within ${DSI_SVC_JOB_TIMEOUT}s; the job stays queued (see: systemctl list-jobs)"
        return 0
    fi
    return "$rc"
}

# True when we can talk to a running systemd (live system only).
systemd_running() {
    is_live_system && [[ -d ${DSI_SYSTEMD_RUN_DIR:-/run/systemd/system} ]] && have_cmd systemctl
}

# Unit file state: enabled, disabled, masked, static, not-found, ...
svc_state() {
    local unit=$1 out
    have_cmd systemctl || {
        printf 'unknown'
        return 0
    }
    out=$(_systemctl is-enabled "$unit" 2>/dev/null) || true
    out=$(trim "${out%%$'\n'*}")
    [[ -n $out ]] || out=not-found
    printf '%s' "$out"
}

svc_is_active() {
    systemd_running || return 1
    systemctl is-active --quiet "$1" 2>/dev/null
}

svc_exists() {
    local st
    st=$(svc_state "$1")
    [[ $st != not-found && $st != unknown ]]
}

svc_daemon_reload() {
    systemd_running || return 0
    run_cmd systemctl daemon-reload
}

# svc_enable UNIT [--now]
svc_enable() {
    local unit=$1 now=${2:-} st
    DSI_LAST_CHANGED=0
    st=$(svc_state "$unit")
    case $st in
        enabled | enabled-runtime | alias) ;;
        masked)
            log_warn "$unit is masked by the administrator; not unmasking it automatically"
            return 1
            ;;
        not-found | unknown)
            if is_dry_run; then
                log_dry "enable $unit (unit not present yet)"
                mark_changed
                return 0
            fi
            log_warn "cannot enable $unit: unit not found"
            return 1
            ;;
        *)
            if is_dry_run; then
                log_dry "enable $unit"
            else
                run_cmd _systemctl enable "$unit" || return 1
                state_journal unit_enable "$unit" "$st"
                log_change "enabled $unit"
            fi
            mark_changed
            ;;
    esac
    if [[ $now == --now ]] && systemd_running && ! svc_is_active "$unit"; then
        if is_dry_run; then
            log_dry "start $unit"
        else
            _svc_job start "$unit" || return 1
            log_change "started $unit"
        fi
        mark_changed
    fi
    return 0
}

# svc_disable UNIT [--now]
svc_disable() {
    local unit=$1 now=${2:-} st
    DSI_LAST_CHANGED=0
    st=$(svc_state "$unit")
    if [[ $now == --now ]] && svc_is_active "$unit"; then
        if is_dry_run; then
            log_dry "stop $unit"
        else
            _svc_job stop "$unit" || return 1
            log_change "stopped $unit"
        fi
        mark_changed
    fi
    case $st in
        enabled | enabled-runtime)
            if is_dry_run; then
                log_dry "disable $unit"
            else
                run_cmd _systemctl disable "$unit" || return 1
                state_journal unit_disable "$unit" "$st"
                log_change "disabled $unit"
            fi
            mark_changed
            ;;
        *) ;;
    esac
    return 0
}

svc_mask() {
    local unit=$1 st
    DSI_LAST_CHANGED=0
    st=$(svc_state "$unit")
    [[ $st == masked ]] && return 0
    if is_dry_run; then
        log_dry "mask $unit"
    else
        run_cmd _systemctl mask "$unit" || return 1
        state_journal unit_mask "$unit" "$st"
        log_change "masked $unit"
    fi
    mark_changed
}

svc_unmask() {
    local unit=$1 st
    DSI_LAST_CHANGED=0
    st=$(svc_state "$unit")
    [[ $st == masked ]] || return 0
    if is_dry_run; then
        log_dry "unmask $unit"
    else
        run_cmd _systemctl unmask "$unit" || return 1
        state_journal unit_unmask "$unit" "$st"
        log_change "unmasked $unit"
    fi
    mark_changed
}

# Restart a unit on a live system (only if it is active, unless --start is given).
svc_restart() {
    local unit=$1 mode=${2:-}
    if ! systemd_running; then
        log_skip "not restarting $unit (systemd not running or alternate root)"
        return 0
    fi
    if [[ $mode != --start ]] && ! svc_is_active "$unit"; then
        log_debug "$unit not active; not restarting"
        return 0
    fi
    if is_dry_run; then
        log_dry "restart $unit"
        return 0
    fi
    _svc_job restart "$unit"
}

svc_reload_or_restart() {
    local unit=$1
    systemd_running || {
        log_skip "not reloading $unit (systemd not running or alternate root)"
        return 0
    }
    svc_is_active "$unit" || return 0
    if is_dry_run; then
        log_dry "reload-or-restart $unit"
        return 0
    fi
    _svc_job reload-or-restart "$unit"
}

# Revert a journalled unit operation (used by rollback/remove).
#   svc_revert ACTION UNIT PREVIOUS_STATE
svc_revert() {
    local action=$1 unit=$2 prev=$3
    case $action in
        unit_enable)
            [[ $prev == enabled* ]] || svc_disable "$unit"
            ;;
        unit_disable)
            [[ $prev == enabled* ]] && svc_enable "$unit"
            ;;
        unit_mask)
            [[ $prev == masked ]] || svc_unmask "$unit"
            ;;
        unit_unmask)
            [[ $prev == masked ]] && svc_mask "$unit"
            ;;
    esac
    return 0
}

# -------------------------------------------------------------------- APT ----

_dpkg_query() {
    if [[ -n $DSI_ROOT ]]; then
        dpkg-query --admindir="$DSI_ROOT/var/lib/dpkg" "$@"
    else
        dpkg-query "$@"
    fi
}

pkg_is_installed() {
    local st
    have_cmd dpkg-query || return 1
    # shellcheck disable=SC2016  # dpkg-query format string, not a shell expansion
    st=$(_dpkg_query -W -f='${db:Status-Status}' "$1" 2>/dev/null) || return 1
    [[ $st == installed ]]
}

pkg_has_candidate() {
    local line
    have_cmd apt-cache || return 1
    line=$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')
    [[ -n $line && $line != "(none)" ]]
}

_pkg_apt_update_once() {
    local marker
    if [[ -n $DSI_RUN_DIR ]]; then
        marker="$DSI_RUN_DIR/apt-updated"
        [[ -e $marker ]] && return 0
    fi
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update || return 1
    [[ -n ${marker:-} ]] && : >"$marker"
    return 0
}

# pkg_ensure PKG...  Install missing packages (never upgrades the system).
pkg_ensure() {
    local p missing=()
    DSI_LAST_CHANGED=0
    for p in "$@"; do
        pkg_is_installed "$p" || missing+=("$p")
    done
    ((${#missing[@]} == 0)) && return 0
    if is_dry_run; then
        log_dry "install packages: ${missing[*]}"
        mark_changed
        return 0
    fi
    if ! is_live_system; then
        log_warn "skipping package installation in alternate root: ${missing[*]}"
        return 0
    fi
    _pkg_apt_update_once || return 1
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        "${missing[@]}" || return 1
    state_journal pkg_install "${missing[*]}" ''
    log_change "installed packages: ${missing[*]}"
    mark_changed
}

# ------------------------------------------------------------------ sysfs ----

# sysfs_write PATH VALUE  — runtime only (non-persistent); journalled with old value.
sysfs_write() {
    local path=$1 value=$2 f cur
    f=$(sys_path "$path")
    DSI_LAST_CHANGED=0
    if [[ ! -e $f ]]; then
        log_warn "sysfs attribute not present: $path"
        return 1
    fi
    cur=$(read_file "$f" 2>/dev/null) || cur=''
    if [[ $cur == "$value" ]]; then
        return 0
    fi
    if is_dry_run; then
        log_dry "write '$value' to $path (current '$cur')"
        mark_changed
        return 0
    fi
    if ! printf '%s\n' "$value" >"$f" 2>/dev/null; then
        log_warn "could not write '$value' to $path (read-only or unsupported)"
        return 1
    fi
    state_journal sysfs_write "$path" "$cur"
    log_change "set $path = $value (was '$cur')"
    mark_changed
}

# ------------------------------------------------------------------ users ----

user_exists() {
    local u=$1 passwd
    passwd=$(dsi_path /etc/passwd)
    [[ -r $passwd ]] || return 1
    grep -q "^${u}:" "$passwd"
}

user_home() {
    local u=$1 passwd
    passwd=$(dsi_path /etc/passwd)
    awk -F: -v u="$u" '$1 == u {print $6; exit}' "$passwd"
}

# user_group_add USER GROUP — journalled supplementary group membership.
user_group_add() {
    local u=$1 g=$2
    DSI_LAST_CHANGED=0
    user_in_group "$u" "$g" && return 0
    if is_dry_run; then
        log_dry "add $u to group $g"
        mark_changed
        return 0
    fi
    if [[ -n $DSI_ROOT ]]; then
        run_cmd usermod --root "$DSI_ROOT" -a -G "$g" "$u" || return 1
    else
        run_cmd usermod -a -G "$g" "$u" || return 1
    fi
    state_journal group_add "$u:$g" ''
    log_change "added $u to group $g"
    mark_changed
}

user_group_remove() {
    local u=$1 g=$2
    user_in_group "$u" "$g" || return 0
    if is_dry_run; then
        log_dry "remove $u from group $g"
        return 0
    fi
    if [[ -n $DSI_ROOT ]]; then
        run_cmd gpasswd --root "$DSI_ROOT" -d "$u" "$g" || return 1
    else
        run_cmd gpasswd -d "$u" "$g" || return 1
    fi
    log_change "removed $u from group $g"
}

user_in_group() {
    local u=$1 g=$2 group line members
    group=$(dsi_path /etc/group)
    line=$(grep "^${g}:" "$group" 2>/dev/null) || return 1
    members=${line##*:}
    [[ ",$members," == *",$u,"* ]]
}
