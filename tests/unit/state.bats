#!/usr/bin/env bats
# Unit tests for lib/state.sh: idempotent file operations, the run journal,
# backups, the originals store, symlink handling and run rollback.
# Everything happens under a per-test DSI_ROOT.

load ../helpers/common
load ../helpers/lib

setup() {
    dsi_lib_load
    DSI_MODULE=testmod # not a real module: rollback runs no reconcile hook
    R=$DSI_ROOT
}

begin() { state_begin_run "bats $BATS_TEST_NAME" 2>/dev/null; }

@test "ensure_file creates atomically with mode, journals and records the original as absent" {
    begin
    printf 'hello\n' | ensure_file /etc/dsi/test.conf 0640
    [[ $DSI_LAST_CHANGED == 1 ]]
    [[ $(cat "$R/etc/dsi/test.conf") == hello ]]
    [[ $(stat -c %a "$R/etc/dsi/test.conf") == 640 ]]
    grep -qP '\twrite\t/etc/dsi/test.conf\tcreate$' "$DSI_RUN_DIR/journal.tsv"
    [[ -e $DSI_RUN_DIR/backup/etc/dsi/test.conf.dsi-absent ]]
    grep -qP '^/etc/dsi/test.conf\ttestmod\t.*\tabsent$' "$DSI_STATE_DIR/originals/index.tsv"
    run ls -A "$R/etc/dsi"
    [[ $output == test.conf ]] # no leftover temporary files
}

@test "ensure_file is idempotent: same content and mode change nothing" {
    begin
    printf 'x\n' | ensure_file /etc/a 0644
    n=$(journal_lines)
    printf 'x\n' | ensure_file /etc/a 0644
    [[ $DSI_LAST_CHANGED == 0 ]]
    [[ $(journal_lines) == "$n" ]]
    printf 'x\n' | ensure_file /etc/a 0600 # mode differs -> change
    [[ $DSI_LAST_CHANGED == 1 && $(stat -c %a "$R/etc/a") == 600 ]]
}

@test "backups hold the pre-run state; originals keep the first pre-DSI state forever" {
    printf 'pristine\n' >"$R/etc/hosts"
    begin
    printf 'one\n' | ensure_file /etc/hosts
    printf 'two\n' | ensure_file /etc/hosts
    [[ $(cat "$DSI_RUN_DIR/backup/etc/hosts") == pristine ]]
    state_end_run success
    begin
    printf 'three\n' | ensure_file /etc/hosts
    [[ $(cat "$DSI_RUN_DIR/backup/etc/hosts") == two ]]
    [[ $(cat "$DSI_STATE_DIR/originals/etc/hosts") == pristine ]]
    [[ $(grep -c '^/etc/hosts' "$DSI_STATE_DIR/originals/index.tsv") == 1 ]]
}

@test "dry-run changes nothing and writes no journal" {
    DSI_DRY_RUN=1
    begin
    [[ $DSI_RUN_ID == dry-run && -z $DSI_RUN_DIR ]]
    printf 'x\n' | ensure_file /etc/new 2>/dev/null
    [[ $DSI_LAST_CHANGED == 1 ]]
    [[ ! -e $R/etc/new && ! -e $DSI_STATE_DIR ]]
}

@test "ensure_file refuses to replace a symlink or a directory" {
    begin
    ln -s /etc/other "$R/etc/link"
    mkdir "$R/etc/dir"
    run ensure_file /etc/link <<<"x"
    [[ $status != 0 && $output == *"refusing to replace symlink"* ]]
    run ensure_file /etc/dir <<<"x"
    [[ $status != 0 ]]
    [[ -L $R/etc/link && -d $R/etc/dir ]]
}

@test "ensure_block inserts, updates and removes only its own block" {
    printf '127.0.0.1 localhost\n# keep me\n' >"$R/etc/hosts"
    chmod 0604 "$R/etc/hosts"
    begin
    printf '10.0.0.1 a\n' | ensure_block /etc/hosts test
    printf '10.0.0.2 b\n' | ensure_block /etc/hosts test
    [[ $(grep -c 'BEGIN DSI test' "$R/etc/hosts") == 1 ]]
    grep -qx '10.0.0.2 b' "$R/etc/hosts"
    refute_grep '10.0.0.1' "$R/etc/hosts"
    grep -qx '# keep me' "$R/etc/hosts"
    [[ $(stat -c %a "$R/etc/hosts") == 604 ]] # existing mode kept
    printf '10.0.0.2 b\n' | ensure_block /etc/hosts test
    [[ $DSI_LAST_CHANGED == 0 ]]
    ensure_block_absent /etc/hosts test
    [[ $(cat "$R/etc/hosts") == $'127.0.0.1 localhost\n# keep me' ]]
}

@test "ensure_block refuses a file with an unterminated block" {
    printf '# BEGIN DSI test (managed by debian-server-installer; do not edit inside)\nx\n' >"$R/etc/f"
    begin
    run ensure_block /etc/f test <<<"y"
    [[ $status != 0 && $output == *unterminated* ]]
}

@test "ensure_kv replaces the first active key, drops duplicates, keeps comments" {
    printf '# LANG=C\nLANG=C\nX=1\n  LANG=fr_FR.UTF-8\n' >"$R/etc/locale.conf"
    begin
    ensure_kv /etc/locale.conf LANG en_US.UTF-8
    [[ $(cat "$R/etc/locale.conf") == $'# LANG=C\nLANG=en_US.UTF-8\nX=1' ]]
    ensure_kv /etc/locale.conf NEW yes
    [[ $(tail -n1 "$R/etc/locale.conf") == NEW=yes ]]
    ensure_kv /etc/locale.conf NEW yes
    [[ $DSI_LAST_CHANGED == 0 ]]
}

@test "edits through a symlink change the target and keep the link" {
    mkdir -p "$R/etc/default"
    printf 'LANG=C\n' >"$R/etc/locale.conf"
    ln -s ../locale.conf "$R/etc/default/locale"
    begin
    ensure_kv /etc/default/locale LANG en_US.UTF-8
    [[ -L $R/etc/default/locale ]]
    [[ $(cat "$R/etc/locale.conf") == LANG=en_US.UTF-8 ]]
    ln -s loop2 "$R/etc/loop1"
    ln -s loop1 "$R/etc/loop2"
    run ensure_kv /etc/loop1 A b
    [[ $status != 0 && $output == *"too many levels"* ]]
}

@test "symlinks resolve inside the target root, never on the host" {
    mkdir -p "$R/etc/default"
    ln -s /etc/real "$R/etc/default/abs"
    begin
    ensure_kv /etc/default/abs K v
    [[ $(cat "$R/etc/real") == K=v ]]
}

@test "ensure_symlink and ensure_absent are idempotent and journalled" {
    begin
    ensure_symlink /etc/localtime /usr/share/zoneinfo/Etc/UTC
    [[ $(readlink "$R/etc/localtime") == /usr/share/zoneinfo/Etc/UTC ]]
    ensure_symlink /etc/localtime /usr/share/zoneinfo/Etc/UTC
    [[ $DSI_LAST_CHANGED == 0 ]]
    ensure_absent /etc/localtime
    [[ ! -e $R/etc/localtime && ! -L $R/etc/localtime ]]
    ensure_absent /etc/localtime
    [[ $DSI_LAST_CHANGED == 0 ]]
    printf 'f\n' >"$R/etc/plain"
    run ensure_symlink /etc/plain /x
    [[ $status != 0 ]]
}

@test "rollback restores every file of a run exactly and removes what it created" {
    printf 'orig hosts\n' >"$R/etc/hosts"
    printf 'LANG=C\n' >"$R/etc/locale.conf"
    ln -s /usr/share/zoneinfo/Europe/Berlin "$R/etc/localtime"
    cp -a "$R/etc" "$BATS_TEST_TMPDIR/before"
    begin
    run1=$DSI_RUN_ID
    printf 'x\n' | ensure_block /etc/hosts net
    ensure_kv /etc/locale.conf LANG en_US.UTF-8
    printf 'new\n' | ensure_file /etc/dsi/sub/new.conf 0600
    ensure_absent /etc/localtime
    printf 'regular\n' | ensure_file /etc/localtime
    state_end_run success
    begin
    [[ $DSI_RUN_ID != "$run1" ]]
    state_rollback_run "$run1" 2>/dev/null
    state_end_run success
    diff -r --no-dereference "$BATS_TEST_TMPDIR/before" "$R/etc"
    [[ $(readlink "$R/etc/localtime") == /usr/share/zoneinfo/Europe/Berlin ]]
    [[ ! -e $R/etc/dsi ]] # created directories removed when empty
    [[ $(cat "$DSI_STATE_DIR/runs/$run1/status") == rolled-back ]]
}

@test "partial rollback: the rest stays revertible and no module is reverted twice" {
    printf 'a0\n' >"$R/etc/a"
    printf 'b0\n' >"$R/etc/b"
    begin
    run1=$DSI_RUN_ID
    DSI_MODULE=moda
    printf 'a1\n' | ensure_file /etc/a
    DSI_MODULE=modb
    printf 'b1\n' | ensure_file /etc/b
    printf 'cut-off' >>"$DSI_RUN_DIR/journal.tsv" # last line of an interrupted write
    state_end_run success
    state_begin_run "dsi rollback $run1 moda" 2>/dev/null
    state_rollback_run "$run1" moda 2>/dev/null
    state_end_run success
    [[ $(cat "$R/etc/a") == a0 && $(cat "$R/etc/b") == b1 ]]
    [[ $(cat "$DSI_STATE_DIR/runs/$run1/status") == partially-rolled-back ]]
    [[ $(state_last_revertible_run) == "$run1" ]] # never the rollback run itself
    printf 'a2\n' >"$R/etc/a"                    # a later change to moda's file
    state_begin_run "dsi rollback $run1" 2>/dev/null
    run state_rollback_run "$run1"
    [[ $status == 0 && $output == *"already rolled back earlier"*moda* ]]
    state_end_run success
    [[ $(cat "$R/etc/a") == a2 && $(cat "$R/etc/b") == b0 ]]
    [[ $(cat "$DSI_STATE_DIR/runs/$run1/status") == rolled-back ]]
    [[ -z $(state_last_revertible_run) ]]
}

@test "run ids started in the same second list in start order" {
    # PIDs grow across a digit boundary: as plain text "1003" sorts before "998".
    a=$(_state_run_base 998) b=$(_state_run_base 1003) c=$(_state_run_base 4194304)
    [[ $a =~ ^[0-9]{8}T[0-9]{6}Z-0000998$ && $b == *-0001003 && $c == *-4194304 ]]
    if [[ ${a%-*} == "${b%-*}" ]]; then # same second (not across a second boundary)
        [[ $a < $b ]]
    fi
    mkdir -p "$DSI_STATE_DIR/runs/${a%-*}-0000998" "$DSI_STATE_DIR/runs/${a%-*}-0001003" \
        "$DSI_STATE_DIR/runs/${a%-*}-0001003.1"
    run state_list_runs
    [[ ${lines[0]} == *-0000998\ * && ${lines[1]} == *-0001003\ * && ${lines[2]} == *-0001003.1\ * ]]
    begin
    [[ $DSI_RUN_ID =~ ^[0-9]{8}T[0-9]{6}Z-[0-9]{7}(\.[0-9]+)?$ ]]
}

@test "rollback refuses the current run and unknown runs" {
    begin
    run state_rollback_run "$DSI_RUN_ID"
    [[ $status != 0 && $output == *"current run"* ]]
    run state_rollback_run 19990101T000000Z-1
    [[ $status != 0 && $output == *"no journal"* ]]
}

@test "rollback with a module filter only touches that module's changes" {
    printf 'a\n' >"$R/etc/a"
    printf 'b\n' >"$R/etc/b"
    begin
    run1=$DSI_RUN_ID
    DSI_MODULE=moda
    printf 'A\n' | ensure_file /etc/a
    DSI_MODULE=modb
    printf 'B\n' | ensure_file /etc/b
    state_end_run success
    begin
    state_rollback_run "$run1" moda 2>/dev/null
    [[ $(cat "$R/etc/a") == a && $(cat "$R/etc/b") == B ]]
}

@test "fs_restore_original returns a path to its pre-DSI state after several runs" {
    printf 'pristine\n' >"$R/etc/motd"
    for v in 1 2 3; do
        begin
        printf '%s\n' "$v" | ensure_file /etc/motd
        state_end_run success
    done
    begin
    fs_restore_original /etc/motd
    [[ $(cat "$R/etc/motd") == pristine ]]
    printf 'x\n' | ensure_file /etc/created-by-dsi
    state_end_run success
    begin
    fs_restore_original /etc/created-by-dsi
    [[ ! -e $R/etc/created-by-dsi ]]
}

@test "run ids are unique even within one second and process" {
    begin
    a=$DSI_RUN_ID
    state_end_run success
    begin
    b=$DSI_RUN_ID
    [[ $a != "$b" ]]
    run state_list_runs
    [[ ${lines[0]} == "$a success" && ${lines[1]} == "$b running" ]]
}

@test "incomplete runs are detected when their process is gone" {
    begin
    sed -i 's/^pid=.*/pid=999999/' "$DSI_RUN_DIR/meta"
    run state_incomplete_runs
    [[ $output == "$DSI_RUN_ID" ]]
}

@test "owners are resolved from the target root's account database" {
    [[ $EUID == 0 ]] || skip "needs root to chown"
    printf 'root:x:0:0::/root:/bin/sh\nalice:x:4321:4321::/home/alice:/bin/sh\n' >"$R/etc/passwd"
    printf 'root:x:0:\nalice:x:4321:\n' >"$R/etc/group"
    begin
    printf 'k\n' | ensure_file /home/alice/.ssh/authorized_keys 0600 alice:alice
    [[ $(stat -c %u:%g "$R/home/alice/.ssh/authorized_keys") == 4321:4321 ]]
}

@test "directory permission changes are journalled and reverted by rollback" {
    mkdir -m 0750 "$R/etc/dsi"
    begin
    run1=$DSI_RUN_ID
    ensure_dir /etc/dsi 0755
    [[ $(stat -c %a "$R/etc/dsi") == 755 ]]
    grep -qP '\tdir_meta\t/etc/dsi\t750 ' "$DSI_RUN_DIR/journal.tsv"
    state_end_run success
    begin
    state_rollback_run "$run1" 2>/dev/null
    [[ $(stat -c %a "$R/etc/dsi") == 750 ]]
}
