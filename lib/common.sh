# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Common helpers for the Debian Server Installer (DSI) provisioning engine.
#
# This file is sourced. It must not change shell options of the caller.
# Conventions (see docs/ARCHITECTURE_DECISIONS.md):
#   DSI_ROOT        prefix for every path the engine writes (default: "")
#   DSI_SYSFS_ROOT  prefix for hardware reads under /sys and /proc (default: "")
#   DSI_DRY_RUN     1 = print intended changes, change nothing

DSI_VERSION="0.9.0-rc1"

: "${DSI_ROOT:=}"
: "${DSI_SYSFS_ROOT:=}"
: "${DSI_DRY_RUN:=0}"
: "${DSI_ASSUME_YES:=0}"
: "${DSI_VERBOSE:=0}"
: "${DSI_QUIET:=0}"
: "${DSI_LOG_FILE:=}"
: "${DSI_UNATTENDED:=0}"

# Strip a trailing slash so "${DSI_ROOT}/etc" never becomes "//etc".
DSI_ROOT="${DSI_ROOT%/}"
DSI_SYSFS_ROOT="${DSI_SYSFS_ROOT%/}"

DSI_STATE_DIR="${DSI_ROOT}/var/lib/dsi"
DSI_LOG_DIR="${DSI_ROOT}/var/log/dsi"
DSI_ETC_DIR="${DSI_ROOT}/etc/dsi"

# Module currently executing (used for journal attribution).
DSI_MODULE="${DSI_MODULE:-core}"
# Set to 1 by helpers whenever the current module changed something.
DSI_CHANGED=0
# Set by the last ensure_* helper: 1 if it changed (or would change) state.
DSI_LAST_CHANGED=0

if [[ -t 2 && -z ${NO_COLOR:-} ]]; then
    _DSI_C_RED=$'\033[31m'
    _DSI_C_YEL=$'\033[33m'
    _DSI_C_GRN=$'\033[32m'
    _DSI_C_BLU=$'\033[34m'
    _DSI_C_DIM=$'\033[2m'
    _DSI_C_OFF=$'\033[0m'
else
    _DSI_C_RED='' _DSI_C_YEL='' _DSI_C_GRN='' _DSI_C_BLU='' _DSI_C_DIM='' _DSI_C_OFF=''
fi

_dsi_log_file_write() {
    [[ -n $DSI_LOG_FILE ]] || return 0
    printf '%s [%s] %s: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$DSI_MODULE" "$1" "$2" \
        >>"$DSI_LOG_FILE" 2>/dev/null || true
}

log_info() {
    _dsi_log_file_write INFO "$*"
    [[ $DSI_QUIET == 1 ]] && return 0
    printf '%s\n' "$*" >&2
}

log_step() {
    _dsi_log_file_write STEP "$*"
    [[ $DSI_QUIET == 1 ]] && return 0
    printf '%s==>%s %s\n' "$_DSI_C_BLU" "$_DSI_C_OFF" "$*" >&2
}

log_ok() {
    _dsi_log_file_write OK "$*"
    [[ $DSI_QUIET == 1 ]] && return 0
    printf '%s  ok%s %s\n' "$_DSI_C_GRN" "$_DSI_C_OFF" "$*" >&2
}

log_change() {
    _dsi_log_file_write CHANGE "$*"
    printf '%s  ~~%s %s\n' "$_DSI_C_YEL" "$_DSI_C_OFF" "$*" >&2
}

log_dry() {
    _dsi_log_file_write DRYRUN "$*"
    printf '%s  [dry-run]%s would %s\n' "$_DSI_C_YEL" "$_DSI_C_OFF" "$*" >&2
}

log_skip() {
    _dsi_log_file_write SKIP "$*"
    [[ $DSI_QUIET == 1 ]] && return 0
    printf '%s  --%s %s\n' "$_DSI_C_DIM" "$_DSI_C_OFF" "$*" >&2
}

log_warn() {
    _dsi_log_file_write WARN "$*"
    printf '%sWARNING:%s %s\n' "$_DSI_C_YEL" "$_DSI_C_OFF" "$*" >&2
}

log_error() {
    _dsi_log_file_write ERROR "$*"
    printf '%sERROR:%s %s\n' "$_DSI_C_RED" "$_DSI_C_OFF" "$*" >&2
}

log_debug() {
    [[ $DSI_VERBOSE == 1 ]] || return 0
    _dsi_log_file_write DEBUG "$*"
    printf '%s  dbg %s%s\n' "$_DSI_C_DIM" "$*" "$_DSI_C_OFF" >&2
}

die() {
    log_error "$*"
    exit 1
}

is_dry_run() { [[ $DSI_DRY_RUN == 1 ]]; }

# Mark that the current module changed (or, in dry-run, would change) state.
# Callers that pipe into ensure_* rely on `shopt -s lastpipe` (set by bin/dsi
# and module_exec); without it the flags would be lost in a subshell.
mark_changed() {
    DSI_CHANGED=1
    DSI_LAST_CHANGED=1
}

# dsi_path /etc/foo -> ${DSI_ROOT}/etc/foo   (paths the engine WRITES or reads config from)
dsi_path() { printf '%s%s' "$DSI_ROOT" "$1"; }

# sys_path /sys/class/... -> ${DSI_SYSFS_ROOT}/sys/class/...   (hardware reads)
sys_path() { printf '%s%s' "$DSI_SYSFS_ROOT" "$1"; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Quote a command line for display.
_dsi_quote_cmd() {
    local out='' a
    for a in "$@"; do
        out+="$(printf '%q' "$a") "
    done
    printf '%s' "${out% }"
}

# run_cmd CMD ARGS...   Execute a MUTATING command (honours dry-run).
# Output goes to the log file (and to stderr in verbose mode).
run_cmd() {
    if is_dry_run; then
        log_dry "run: $(_dsi_quote_cmd "$@")"
        return 0
    fi
    log_debug "+ $(_dsi_quote_cmd "$@")"
    local rc=0
    if [[ $DSI_VERBOSE == 1 ]]; then
        if [[ -n $DSI_LOG_FILE ]]; then
            "$@" 2>&1 | tee -a "$DSI_LOG_FILE" >&2
            rc=${PIPESTATUS[0]}
        else
            "$@" >&2 || rc=$?
        fi
    else
        local out
        out=$(mktemp "${TMPDIR:-/tmp}/dsi-cmd.XXXXXX")
        "$@" >"$out" 2>&1 || rc=$?
        if [[ -n $DSI_LOG_FILE ]]; then
            cat "$out" >>"$DSI_LOG_FILE" 2>/dev/null || true
        fi
        if ((rc != 0)); then
            log_error "command failed (exit $rc): $(_dsi_quote_cmd "$@")"
            tail -n 20 "$out" | sed 's/^/    | /' >&2
        fi
        rm -f "$out"
    fi
    return "$rc"
}

# read_file PATH -> prints first line without trailing whitespace; fails if unreadable.
read_file() {
    local f=$1 line
    [[ -r $f ]] || return 1
    IFS= read -r line <"$f" || [[ -n $line ]] || return 1
    line="${line%"${line##*[![:space:]]}"}"
    printf '%s' "$line"
}

# read_sys /sys/... -> read_file on the sysfs-prefixed path.
read_sys() { read_file "$(sys_path "$1")"; }

# trim STRING
trim() {
    local s=$1
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# confirm "Question?"  -> 0 if confirmed.
# --yes confirms. Non-interactive sessions without --yes decline.
confirm() {
    local q=$1 ans
    if [[ $DSI_ASSUME_YES == 1 ]]; then
        log_debug "auto-confirmed: $q"
        return 0
    fi
    if [[ $DSI_UNATTENDED == 1 || ! -t 0 ]]; then
        log_warn "not confirmed (non-interactive): $q"
        return 1
    fi
    read -r -p "$q [y/N] " ans || return 1
    [[ $ans == y || $ans == Y || $ans == yes || $ans == YES ]]
}

# Require effective root unless operating on an alternate root or in dry-run.
require_root() {
    if [[ $EUID -ne 0 && -z $DSI_ROOT ]] && ! is_dry_run; then
        die "this command must run as root (use sudo), or use --dry-run"
    fi
}

is_root() { [[ $EUID -eq 0 ]]; }

# True when the engine operates on the live system (not an alternate root).
is_live_system() { [[ -z $DSI_ROOT ]]; }

# Detect whether the current session arrived over SSH. The environment is not
# enough: sudo's default env_reset removes SSH_CONNECTION, SSH_CLIENT and
# SSH_TTY, so `sudo dsi apply` over SSH would look local. Also look for an
# sshd ancestor process, and ask logind whether this process's session is
# remote (catches tmux/screen sessions started over SSH, whose processes are
# re-parented away from sshd but stay in the login session's cgroup).
# DSI_REMOTE_SESSION=yes|no overrides the detection (tests, unusual setups).
# DSI_PROC_ROOT prefixes /proc (tests).
is_remote_session() {
    case ${DSI_REMOTE_SESSION:-} in
        yes) return 0 ;;
        no) return 1 ;;
    esac
    [[ -n ${SSH_CONNECTION:-} || -n ${SSH_CLIENT:-} || -n ${SSH_TTY:-} ]] && return 0
    _dsi_sshd_ancestor "$BASHPID" && return 0
    _dsi_logind_session_remote "$BASHPID" && return 0
    return 1
}

# _dsi_sshd_ancestor PID -> 0 if PID or one of its ancestors is an sshd
# process (OpenSSH ≥ 9.8 runs sessions as sshd-session).
_dsi_sshd_ancestor() {
    local pid=$1 proc=${DSI_PROC_ROOT:-}/proc comm ppid n=0
    while [[ $pid =~ ^[0-9]+$ ]] && ((pid > 1 && n < 128)); do
        comm=$(cat "$proc/$pid/comm" 2>/dev/null) || return 1
        case $comm in
            sshd | sshd-session | sshd-auth) return 0 ;;
        esac
        ppid=$(sed -n 's/^PPid:[[:space:]]*//p' "$proc/$pid/status" 2>/dev/null) || return 1
        pid=$ppid
        n=$((n + 1))
    done
    return 1
}

# _dsi_logind_session_remote PID -> 0 if logind reports PID's login session
# (from its session-N.scope cgroup) as remote.
_dsi_logind_session_remote() {
    local proc=${DSI_PROC_ROOT:-}/proc sid
    have_cmd loginctl || return 1
    sid=$(sed -n 's#.*/session-\([A-Za-z0-9]*\)\.scope$#\1#p' "$proc/$1/cgroup" 2>/dev/null | head -n1)
    [[ -n $sid ]] || return 1
    [[ $(loginctl show-session "$sid" -p Remote --value 2>/dev/null) == yes ]]
}

# Create this process's temporary directory. Must run in the main shell
# (not inside $(...)) so that DSI_TMP is shared by every later call,
# including module subshells; dsi_cleanup_tmp removes it on exit.
dsi_tmp_init() {
    if [[ -z ${DSI_TMP:-} || ! -d ${DSI_TMP:-} ]]; then
        DSI_TMP=$(mktemp -d "${TMPDIR:-/tmp}/dsi.XXXXXX")
        export DSI_TMP
    fi
}

# Print the temporary directory. Usually called as $(dsi_tmpdir), i.e. in a
# subshell: without a prior dsi_tmp_init each call would create (and leak)
# a new directory, so that case is an internal error.
dsi_tmpdir() {
    if [[ -z ${DSI_TMP:-} || ! -d ${DSI_TMP:-} ]]; then
        log_error "internal error: dsi_tmp_init was not called"
        return 1
    fi
    printf '%s' "$DSI_TMP"
}

dsi_cleanup_tmp() {
    if [[ -n ${DSI_TMP:-} && -d $DSI_TMP && $DSI_TMP == */dsi.* ]]; then
        rm -rf -- "$DSI_TMP"
    fi
}

# os_release_get KEY  -> value from ${DSI_ROOT}/etc/os-release (parsed, not sourced)
os_release_get() {
    local key=$1 f line val
    f=$(dsi_path /etc/os-release)
    [[ -r $f ]] || f=$(dsi_path /usr/lib/os-release)
    [[ -r $f ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == "$key="* ]]; then
            val=${line#*=}
            val=${val#\"}
            val=${val%\"}
            val=${val#\'}
            val=${val%\'}
            printf '%s' "$val"
            return 0
        fi
    done <"$f"
    return 1
}
