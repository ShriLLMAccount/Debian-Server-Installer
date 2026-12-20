# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Run journal, backups, originals store and idempotent file operations (ADR-006).
#
# Layout under ${DSI_STATE_DIR} (default /var/lib/dsi):
#   runs/<run-id>/meta            key=value metadata
#   runs/<run-id>/status          running | success | failed | interrupted |
#                                 partially-rolled-back | rolled-back
#   runs/<run-id>/rolled-back-modules  modules a rollback has reverted
#   runs/<run-id>/journal.tsv     time  module  action  target  detail
#   runs/<run-id>/backup/<path>   pre-run copy of each path changed in the run
#   runs/<run-id>/backup/<path>.dsi-absent   path did not exist before the run
#   originals/<path>[.dsi-absent] pristine pre-DSI state (first touch, never overwritten)
#   originals/index.tsv           path  module  time  present|absent

DSI_RUN_ID="${DSI_RUN_ID:-}"
DSI_RUN_DIR="${DSI_RUN_DIR:-}"

_state_ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# _state_run_base PID — a new run's id: UTC second, then the PID padded to 7
# digits (the kernel's largest pid_max is 4194304), so that runs started in
# the same second still list in start order (by text, "1003" < "998").
_state_run_base() { printf '%s-%07d' "$(date -u +%Y%m%dT%H%M%SZ)" "$1"; }

# state_begin_run "command line"
state_begin_run() {
    local cmdline=$1
    if is_dry_run; then
        DSI_RUN_ID=dry-run
        DSI_RUN_DIR=''
        return 0
    fi
    mkdir -p "$DSI_STATE_DIR/runs" "$DSI_STATE_DIR/originals" "$DSI_LOG_DIR"
    chmod 0700 "$DSI_STATE_DIR" "$DSI_STATE_DIR/runs" "$DSI_STATE_DIR/originals" 2>/dev/null || true
    # Never reuse a run directory (same second and PID, e.g. a rollback run
    # started by the process that just finished a run).
    local base n=0
    base=$(_state_run_base "$$")
    DSI_RUN_ID=$base
    until mkdir -- "$DSI_STATE_DIR/runs/$DSI_RUN_ID" 2>/dev/null; do
        n=$((n + 1))
        ((n < 100)) || die "cannot create a run directory under $DSI_STATE_DIR/runs"
        DSI_RUN_ID="$base.$n"
    done
    DSI_RUN_DIR="$DSI_STATE_DIR/runs/$DSI_RUN_ID"
    mkdir -p "$DSI_RUN_DIR/backup"
    {
        printf 'run_id=%s\n' "$DSI_RUN_ID"
        printf 'started=%s\n' "$(_state_ts)"
        printf 'pid=%s\n' "$$"
        printf 'version=%s\n' "$DSI_VERSION"
        printf 'command=%s\n' "$cmdline"
        printf 'user=%s\n' "${SUDO_USER:-${USER:-$(id -un 2>/dev/null || echo unknown)}}"
    } >"$DSI_RUN_DIR/meta"
    printf 'running\n' >"$DSI_RUN_DIR/status"
    : >"$DSI_RUN_DIR/journal.tsv"
    export DSI_RUN_ID DSI_RUN_DIR
    DSI_LOG_FILE="$DSI_LOG_DIR/dsi-$DSI_RUN_ID.log"
    export DSI_LOG_FILE
    : >"$DSI_LOG_FILE"
    chmod 0600 "$DSI_LOG_FILE" 2>/dev/null || true
}

# state_end_run success|failed|interrupted
state_end_run() {
    local status=$1
    [[ -n $DSI_RUN_DIR && -d $DSI_RUN_DIR ]] || return 0
    printf '%s\n' "$status" >"$DSI_RUN_DIR/status"
    printf 'finished=%s\n' "$(_state_ts)" >>"$DSI_RUN_DIR/meta"
}

# Append a journal record for the current run.
state_journal() {
    local action=$1 target=$2 detail=${3:-}
    [[ -n $DSI_RUN_DIR ]] || return 0
    printf '%s\t%s\t%s\t%s\t%s\n' "$(_state_ts)" "$DSI_MODULE" "$action" "$target" "$detail" \
        >>"$DSI_RUN_DIR/journal.tsv"
}

# List runs (oldest first): "<id> <status>"
state_list_runs() {
    local d id st
    [[ -d $DSI_STATE_DIR/runs ]] || return 0
    # Glob without a trailing slash so "ID" sorts before "ID.1" (same second).
    for d in "$DSI_STATE_DIR"/runs/*; do
        [[ -d $d ]] || continue
        id=$(basename "$d")
        st=$(cat "$d/status" 2>/dev/null || echo unknown)
        printf '%s %s\n' "$id" "$st"
    done
}

# state_run_reverted_modules RUN_ID — modules of a run that a rollback has
# already reverted, one per line. Runs rolled back before this was recorded
# per module count as entirely reverted.
state_run_reverted_modules() {
    local dir=$DSI_STATE_DIR/runs/$1
    if [[ -f $dir/rolled-back-modules ]]; then
        sort -u "$dir/rolled-back-modules"
    elif [[ $(cat "$dir/status" 2>/dev/null) == rolled-back && -f $dir/journal.tsv ]]; then
        cut -f2 "$dir/journal.tsv" | sort -u
    fi
}

# state_last_revertible_run — the newest run that still has something to
# revert: not entirely rolled back, and not itself a rollback.
state_last_revertible_run() {
    local id st last=''
    while read -r id st; do
        [[ $st == rolled-back || $st == running ]] && continue
        grep -q '^command=dsi rollback' "$DSI_STATE_DIR/runs/$id/meta" 2>/dev/null && continue
        last=$id
    done < <(state_list_runs)
    printf '%s\n' "$last"
}

# Runs left in "running" state whose process no longer exists.
state_incomplete_runs() {
    local id st pid
    while read -r id st; do
        [[ $st == running ]] || continue
        pid=$(sed -n 's/^pid=//p' "$DSI_STATE_DIR/runs/$id/meta" 2>/dev/null)
        if [[ -z $pid ]] || ! kill -0 "$pid" 2>/dev/null; then
            printf '%s\n' "$id"
        fi
    done < <(state_list_runs)
}

_fs_backup_path() { printf '%s/backup%s' "$DSI_RUN_DIR" "$1"; }

# Copy PATH's current state into the run backup and (first time ever) the originals store.
fs_backup_before_change() {
    local path=$1 target bk orig
    [[ -n $DSI_RUN_DIR ]] || return 0
    target=$(dsi_path "$path")
    bk=$(_fs_backup_path "$path")
    if [[ ! -e $bk && ! -L $bk && ! -e $bk.dsi-absent ]]; then
        mkdir -p "$(dirname "$bk")"
        if [[ -e $target || -L $target ]]; then
            cp -a -- "$target" "$bk"
            state_journal backup "$path" present
        else
            : >"$bk.dsi-absent"
            state_journal backup "$path" absent
        fi
    fi
    orig="$DSI_STATE_DIR/originals$path"
    if [[ ! -e $orig && ! -L $orig && ! -e $orig.dsi-absent ]]; then
        mkdir -p "$(dirname "$orig")"
        if [[ -e $target || -L $target ]]; then
            cp -a -- "$target" "$orig"
            printf '%s\t%s\t%s\tpresent\n' "$path" "$DSI_MODULE" "$(_state_ts)" >>"$DSI_STATE_DIR/originals/index.tsv"
        else
            : >"$orig.dsi-absent"
            printf '%s\t%s\t%s\tabsent\n' "$path" "$DSI_MODULE" "$(_state_ts)" >>"$DSI_STATE_DIR/originals/index.tsv"
        fi
    fi
}

# Normalise an octal mode: 0644 -> 644
_fs_norm_mode() {
    local m=$1
    m=${m#0}
    m=${m#0}
    printf '%s' "${m:-0}"
}

# Resolve "user:group" to numeric "uid:gid" using the TARGET root's account
# databases (so alternate roots do not depend on the host's users).
_fs_resolve_owner() {
    local owner=$1 u g uid gid
    u=${owner%%:*}
    g=${owner#*:}
    [[ $owner == *:* ]] || g=$u
    if [[ $u =~ ^[0-9]+$ ]]; then uid=$u; else
        uid=$(awk -F: -v n="$u" '$1 == n {print $3; exit}' "$(dsi_path /etc/passwd)" 2>/dev/null)
    fi
    if [[ $g =~ ^[0-9]+$ ]]; then gid=$g; else
        gid=$(awk -F: -v n="$g" '$1 == n {print $3; exit}' "$(dsi_path /etc/group)" 2>/dev/null)
    fi
    # root is uid/gid 0 even when the target has no account databases yet.
    [[ -z $uid && $u == root ]] && uid=0
    [[ -z $gid && $g == root ]] && gid=0
    [[ -n $uid && -n $gid ]] || return 1
    printf '%s:%s' "$uid" "$gid"
}

_fs_meta_matches() {
    local f=$1 mode=$2 owner=$3 cur_mode want
    cur_mode=$(stat -c '%a' -- "$f")
    [[ $(_fs_norm_mode "$cur_mode") == "$(_fs_norm_mode "$mode")" ]] || return 1
    if is_root; then
        want=$(_fs_resolve_owner "$owner") || return 1
        [[ $(stat -c '%u:%g' -- "$f") == "$want" ]] || return 1
    fi
    return 0
}

_fs_apply_meta() {
    local f=$1 mode=$2 owner=$3 num
    chmod "$mode" -- "$f"
    if is_root; then
        if num=$(_fs_resolve_owner "$owner"); then
            chown "$num" -- "$f"
        else
            log_warn "owner $owner does not exist in the target system; leaving $(basename "$f") owned by root"
        fi
    fi
}

# mkdir -p with journalling of each created directory.
_fs_mkdir_p() {
    local path=$1 mode=${2:-0755} cur="" part
    local IFS='/'
    for part in $path; do
        [[ -z $part ]] && continue
        cur="$cur/$part"
        if [[ ! -d $(dsi_path "$cur") ]]; then
            if [[ -e $(dsi_path "$cur") ]]; then
                log_error "cannot create directory $cur: a non-directory exists"
                return 1
            fi
            mkdir -m "$mode" -- "$(dsi_path "$cur")"
            state_journal mkdir "$cur" ''
        fi
    done
}

# ensure_dir PATH [MODE] [OWNER]
ensure_dir() {
    local path=$1 mode=${2:-0755} owner=${3:-root:root} target
    target=$(dsi_path "$path")
    DSI_LAST_CHANGED=0
    if [[ -d $target ]]; then
        if ! _fs_meta_matches "$target" "$mode" "$owner"; then
            if is_dry_run; then
                log_dry "set mode $mode owner $owner on $path"
            else
                # Journal the previous metadata so rollback/remove can restore it.
                state_journal dir_meta "$path" "$(stat -c '%a %u:%g' -- "$target")"
                _fs_apply_meta "$target" "$mode" "$owner"
                log_change "permissions $path ($mode $owner)"
            fi
            mark_changed
        fi
        return 0
    fi
    if is_dry_run; then
        log_dry "create directory $path"
        mark_changed
        return 0
    fi
    _fs_mkdir_p "$path" "$mode"
    _fs_apply_meta "$target" "$mode" "$owner"
    log_change "created directory $path"
    mark_changed
}

# ensure_file PATH [MODE] [OWNER] < content
# Idempotent, atomic. Sets DSI_LAST_CHANGED=1 when the file changes.
ensure_file() {
    local path=$1 mode=${2:-0644} owner=${3:-root:root}
    local target desired what dir newtmp
    target=$(dsi_path "$path")
    desired=$(mktemp "$(dsi_tmpdir)/desired.XXXXXX")
    cat >"$desired"
    DSI_LAST_CHANGED=0
    if [[ -L $target ]]; then
        rm -f -- "$desired"
        log_error "refusing to replace symlink $path with a regular file"
        return 1
    fi
    if [[ -e $target && ! -f $target ]]; then
        rm -f -- "$desired"
        log_error "refusing to replace non-regular file $path"
        return 1
    fi
    if [[ -f $target ]] && cmp -s -- "$desired" "$target" && _fs_meta_matches "$target" "$mode" "$owner"; then
        log_debug "unchanged: $path"
        rm -f -- "$desired"
        return 0
    fi
    what=update
    [[ -e $target ]] || what=create
    if is_dry_run; then
        log_dry "$what $path (mode $mode)"
        if [[ $DSI_VERBOSE == 1 ]]; then
            local cur=$target
            [[ -f $cur ]] || cur=/dev/null
            diff -u -- "$cur" "$desired" 2>/dev/null | sed 's/^/      /' >&2 || true
        fi
        rm -f -- "$desired"
        mark_changed
        return 0
    fi
    fs_backup_before_change "$path"
    dir=$(dirname "$path")
    _fs_mkdir_p "$dir" 0755
    newtmp=$(mktemp "$(dsi_path "$dir")/.dsi-new.XXXXXX")
    cat -- "$desired" >"$newtmp"
    _fs_apply_meta "$newtmp" "$mode" "$owner"
    sync -- "$newtmp" 2>/dev/null || true
    mv -f -- "$newtmp" "$target"
    rm -f -- "$desired"
    state_journal write "$path" "$what"
    log_change "$what $path"
    mark_changed
}

# ensure_absent PATH — remove a file or symlink if present (backed up first).
ensure_absent() {
    local path=$1 target
    target=$(dsi_path "$path")
    DSI_LAST_CHANGED=0
    [[ -e $target || -L $target ]] || return 0
    if [[ -d $target && ! -L $target ]]; then
        log_error "refusing to remove directory $path"
        return 1
    fi
    if is_dry_run; then
        log_dry "remove $path"
        mark_changed
        return 0
    fi
    fs_backup_before_change "$path"
    rm -f -- "$target"
    state_journal remove "$path" ''
    log_change "removed $path"
    mark_changed
}

# ensure_symlink LINK DEST  (DEST is the literal link text)
ensure_symlink() {
    local link=$1 dest=$2 target
    target=$(dsi_path "$link")
    DSI_LAST_CHANGED=0
    if [[ -L $target && $(readlink -- "$target") == "$dest" ]]; then
        return 0
    fi
    if [[ -e $target && ! -L $target ]]; then
        log_error "refusing to replace non-symlink $link"
        return 1
    fi
    if is_dry_run; then
        log_dry "symlink $link -> $dest"
        mark_changed
        return 0
    fi
    fs_backup_before_change "$link"
    _fs_mkdir_p "$(dirname "$link")" 0755
    ln -sfn -- "$dest" "$target"
    state_journal symlink "$link" "$dest"
    log_change "symlink $link -> $dest"
    mark_changed
}

# fs_follow_symlink PATH — print the logical path (inside the target root)
# that PATH resolves to, so edits of e.g. /etc/default/locale -> ../locale.conf
# go to the real file instead of replacing the link.
fs_follow_symlink() {
    local path=$1 hops=0 t link
    while :; do
        t=$(dsi_path "$path")
        if [[ ! -L $t ]]; then
            printf '%s' "$path"
            return 0
        fi
        if ((++hops > 10)); then
            log_error "too many levels of symbolic links at $1"
            return 1
        fi
        link=$(readlink -- "$t")
        [[ $link == /* ]] || link="$(dirname -- "$path")/$link"
        path=$(realpath -m -s -- "$link")
    done
}

# ensure_block PATH NAME [MODE] [OWNER] < block-content
# Manage a marked block inside a file that DSI does not own (e.g. /etc/hosts).
# An existing file keeps its mode.
ensure_block() {
    local path=$1 name=$2 mode=${3:-0644} owner=${4:-root:root} target begin end block line in_block=0 found=0
    path=$(fs_follow_symlink "$path") || return 1
    target=$(dsi_path "$path")
    begin="# BEGIN DSI $name (managed by debian-server-installer; do not edit inside)"
    end="# END DSI $name"
    block=$(cat)
    local out
    out=$(mktemp "$(dsi_tmpdir)/block.XXXXXX")
    if [[ -f $target ]]; then
        mode=$(stat -c '%a' -- "$target")
        while IFS= read -r line || [[ -n $line ]]; do
            if [[ $in_block == 0 && $line == "# BEGIN DSI $name "* ]]; then
                in_block=1
                found=1
                printf '%s\n%s\n%s\n' "$begin" "$block" "$end" >>"$out"
                continue
            fi
            if [[ $in_block == 1 ]]; then
                [[ $line == "$end" ]] && in_block=0
                continue
            fi
            printf '%s\n' "$line" >>"$out"
        done <"$target"
        if [[ $in_block == 1 ]]; then
            rm -f -- "$out"
            log_error "unterminated DSI block '$name' in $path; fix manually"
            return 1
        fi
    fi
    if [[ $found == 0 ]]; then
        printf '%s\n%s\n%s\n' "$begin" "$block" "$end" >>"$out"
    fi
    local rc=0
    ensure_file "$path" "$mode" "$owner" <"$out" || rc=$?
    rm -f -- "$out"
    return "$rc"
}

# ensure_kv PATH KEY VALUE [MODE]
# Set an active KEY=VALUE line in a shell-style file. The first active KEY=
# line is replaced, later duplicates are dropped, commented lines are kept.
ensure_kv() {
    local path=$1 key=$2 value=$3 mode=${4:-0644} target line done=0 out
    path=$(fs_follow_symlink "$path") || return 1
    target=$(dsi_path "$path")
    out=$(mktemp "$(dsi_tmpdir)/kv.XXXXXX")
    if [[ -f $target ]]; then
        mode=$(stat -c '%a' -- "$target")
        while IFS= read -r line || [[ -n $line ]]; do
            if [[ $line =~ ^[[:space:]]*${key}= ]]; then
                if [[ $done == 0 ]]; then
                    printf '%s=%s\n' "$key" "$value" >>"$out"
                    done=1
                fi
                continue
            fi
            printf '%s\n' "$line" >>"$out"
        done <"$target"
    fi
    [[ $done == 1 ]] || printf '%s=%s\n' "$key" "$value" >>"$out"
    local rc=0
    ensure_file "$path" "$mode" root:root <"$out" || rc=$?
    rm -f -- "$out"
    return "$rc"
}

# ensure_block_absent PATH NAME
ensure_block_absent() {
    local path=$1 name=$2 target line in_block=0 found=0 mode out
    path=$(fs_follow_symlink "$path") || return 1
    target=$(dsi_path "$path")
    [[ -f $target ]] || return 0
    out=$(mktemp "$(dsi_tmpdir)/block.XXXXXX")
    mode=$(stat -c '%a' -- "$target")
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $in_block == 0 && $line == "# BEGIN DSI $name "* ]]; then
            in_block=1
            found=1
            continue
        fi
        if [[ $in_block == 1 ]]; then
            [[ $line == "# END DSI $name" ]] && in_block=0
            continue
        fi
        printf '%s\n' "$line" >>"$out"
    done <"$target"
    if [[ $found == 1 ]]; then
        ensure_file "$path" "$mode" root:root <"$out"
    fi
    rm -f -- "$out"
}

# fs_restore_dir_meta PATH "MODE UID:GID" — put back a directory's recorded
# mode and owner (journal action dir_meta).
fs_restore_dir_meta() {
    local path=$1 meta=$2 target mode own
    target=$(dsi_path "$path")
    [[ -d $target && ! -L $target ]] || return 0
    mode=${meta%% *}
    own=${meta#* }
    [[ $mode =~ ^[0-7]{3,4}$ && $own =~ ^[0-9]+:[0-9]+$ ]] || {
        log_warn "invalid recorded metadata for $path: '$meta'"
        return 1
    }
    [[ $(stat -c '%a %u:%g' -- "$target") == "$mode $own" ]] && return 0
    if is_dry_run; then
        log_dry "restore mode $mode owner $own on $path"
        return 0
    fi
    chmod "$mode" -- "$target"
    if is_root; then chown "$own" -- "$target"; fi
    log_change "restored permissions $path ($mode $own)"
}

# Restore PATH to the state captured in SRC (a backup copy or an .dsi-absent marker).
fs_restore_from() {
    local path=$1 src=$2 mode owner
    if [[ -e $src.dsi-absent ]]; then
        ensure_absent "$path"
        return
    fi
    if [[ -L $src ]]; then
        local t
        t=$(dsi_path "$path")
        if [[ -e $t && ! -L $t ]]; then
            ensure_absent "$path"
        fi
        ensure_symlink "$path" "$(readlink -- "$src")"
        return
    fi
    if [[ -f $src ]]; then
        # A symlink now occupies the path (e.g. /etc/localtime): remove it first.
        if [[ -L $(dsi_path "$path") ]]; then
            ensure_absent "$path" || return 1
        fi
        mode=$(stat -c '%a' -- "$src")
        owner=$(stat -c '%U:%G' -- "$src")
        ensure_file "$path" "$mode" "$owner" <"$src"
        return
    fi
    log_warn "no usable backup for $path at $src"
    return 1
}

# Restore PATH to its pre-DSI state from the originals store.
fs_restore_original() {
    local path=$1 orig="$DSI_STATE_DIR/originals$1"
    if [[ -e $orig || -L $orig || -e $orig.dsi-absent ]]; then
        fs_restore_from "$path" "$orig"
    else
        log_debug "no original recorded for $path"
        return 0
    fi
}

# Paths whose originals were first recorded by MODULE.
state_original_paths_for_module() {
    local module=$1 idx="$DSI_STATE_DIR/originals/index.tsv" p m _
    [[ -f $idx ]] || return 0
    while IFS=$'\t' read -r p m _ _; do
        [[ $m == "$module" ]] && printf '%s\n' "$p"
    done <"$idx"
}

# All journal lines for MODULE across runs, oldest run first.
state_journal_for_module() {
    local module=$1 d
    [[ -d $DSI_STATE_DIR/runs ]] || return 0
    for d in "$DSI_STATE_DIR"/runs/*; do
        [[ -f $d/journal.tsv ]] || continue
        awk -F'\t' -v m="$module" '$2 == m' "$d/journal.tsv"
    done
}
