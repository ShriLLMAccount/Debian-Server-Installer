#!/usr/bin/env bats
# Tests of the module runner through the real `dsi` command line, using fake
# modules in a temporary copy of the tree and an alternate root (--root).
# Covers: ordering, skip/fail/keep-going, change reporting through pipes,
# idempotency, dry-run, rollback, remove, verify, locking and interrupted runs.

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    H=$BATS_TEST_TMPDIR/home
    R=$BATS_TEST_TMPDIR/root
    export TMPDIR=$BATS_TEST_TMPDIR NO_COLOR=1 DSI_SYSFS_ROOT=$BATS_TEST_TMPDIR/hw
    unset SSH_CONNECTION SSH_CLIENT SSH_TTY
    export DSI_REMOTE_SESSION=no # deterministic when the tests run over SSH
    mkdir -p "$H/bin" "$H/modules" "$R/etc" "$DSI_SYSFS_ROOT"
    cp "$REPO/bin/dsi" "$H/bin/dsi"
    for d in lib configuration profiles services scripts python; do ln -s "$REPO/$d" "$H/$d"; done
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"$R/etc/os-release"
    printf 'pristine base\n' >"$R/etc/fake-base"

    fake base 'MODULE_ENABLE_KEY=BASE_ENABLE
module_supported() { return 0; }
module_apply() { printf "managed by dsi\n" | ensure_file /etc/fake-base; }
module_verify() { grep -q "managed by dsi" "$(dsi_path /etc/fake-base)"; }'
    fake networking 'module_supported() { log_skip "no network hardware (test)"; return 1; }
module_apply() { touch "$(dsi_path /etc/should-not-exist)"; }
module_verify() { return 0; }'
    fake ssh 'MODULE_ENABLE_KEY=SSH_ENABLE
MODULE_REMOTE_RISK=1
module_supported() { return 0; }
module_apply() { { echo "PasswordAuthentication no"; } | ensure_file /etc/ssh/sshd_config.d/dsi.conf; }
module_verify() { [[ -f $(dsi_path /etc/ssh/sshd_config.d/dsi.conf) ]]; }'
    fake firewall 'module_supported() { return 0; }
module_apply() { printf "x\n" | ensure_file /etc/fake-fw; false; echo "never reached" >&2; }
module_verify() { return 1; }'
    fake updates 'module_supported() { return 0; }
module_apply() { return 0; }'
    fake headless 'module_supported() { return 0; }
module_apply() { return 0; }
module_verify() { return 0; }'
}

# fake NAME BODY — create modules/NAME/module.sh
fake() {
    mkdir -p "$H/modules/$1"
    printf 'MODULE_DESCRIPTION="fake %s"\n%s\n' "$1" "$2" >"$H/modules/$1/module.sh"
}

dsi() { "$H/bin/dsi" --root "$R" --yes "$@"; }

@test "apply: canonical order, skip, change reporting through pipes, stop at the first failure" {
    run dsi apply
    [[ $status != 0 ]]
    [[ $output == *"base         ok (changed)"* ]]
    [[ $output == *"networking   skipped"* ]]
    [[ $output == *"ssh          ok (changed)"* ]] # piped ensure_file must count as a change
    [[ $output == *"firewall     failed"* ]]
    [[ $output != *"updates "* ]]   # stopped after the failure
    [[ $output != *"never reached"* ]] # modules run with errexit
    [[ $output == *"not installed"* ]] # missing real modules are reported
    [[ ! -e $R/etc/should-not-exist ]]
    [[ $(cat "$R/etc/fake-base") == "managed by dsi" ]]
    run dsi runs
    [[ $output == *failed* ]]
}

@test "apply --keep-going continues and reports modules missing required functions" {
    run dsi --keep-going apply
    [[ $status != 0 ]]
    [[ $output == *"firewall     failed"* ]]
    [[ $output == *"does not define module_verify"* ]]
    [[ $output == *"updates      failed"* ]]
    [[ $output == *"headless     ok"* ]]
}

@test "a second apply of a converged module changes nothing" {
    dsi apply base
    run dsi apply base
    [[ $status == 0 ]]
    [[ $output == *"base         ok"* && $output != *"(changed)"* ]]
}

@test "plan is a dry run: no files, no state" {
    run dsi plan base ssh
    [[ $status == 0 ]]
    [[ $output == *"would change"* ]]
    [[ $(cat "$R/etc/fake-base") == "pristine base" ]]
    [[ ! -e $R/var/lib/dsi && ! -e $R/etc/ssh ]]
}

@test "disabled modules are not run; unknown modules are rejected" {
    run dsi -s SSH_ENABLE=false apply ssh
    [[ $status == 0 && $output == *"disabled (SSH_ENABLE=false)"* ]]
    [[ ! -e $R/etc/ssh ]]
    run dsi apply no-such-module
    [[ $status != 0 && $output == *"unknown module"* && $output != *success* ]]
    run dsi rollback --last --module base,nope
    [[ $status != 0 && $output == *"unknown module 'nope'"* ]]
}

@test "rollback --last restores the files changed by the last run" {
    dsi apply base ssh
    run dsi rollback --last
    [[ $status == 0 ]]
    [[ $(cat "$R/etc/fake-base") == "pristine base" ]]
    [[ ! -e $R/etc/ssh/sshd_config.d/dsi.conf ]]
    [[ ! -d $R/etc/ssh ]]
}

@test "remove restores the pre-DSI state across several runs" {
    dsi apply base
    printf 'managed by dsi, edited\n' >"$R/etc/fake-base"
    dsi apply base
    run dsi remove base
    [[ $status == 0 ]]
    [[ $(cat "$R/etc/fake-base") == "pristine base" ]]
}

@test "verify reports per-module results" {
    dsi apply base
    run dsi verify base headless
    [[ $status == 0 ]]
    printf 'tampered\n' >"$R/etc/fake-base"
    run dsi verify base
    [[ $status != 0 && $output == *"base: verification failed"* ]]
}

@test "a concurrent run is refused by the lock" {
    mkdir -p "$R/var/lib/dsi"
    exec {fd}>"$R/var/lib/dsi/dsi.lock"
    flock -n "$fd"
    run dsi apply base
    exec {fd}>&-
    [[ $status != 0 && $output == *"another dsi process is running"* ]]
}

@test "an interrupted earlier run is detected and marked" {
    dsi apply base
    id=$(ls "$R/var/lib/dsi/runs" | head -n1)
    printf 'running\n' >"$R/var/lib/dsi/runs/$id/status"
    sed -i 's/^pid=.*/pid=999999/' "$R/var/lib/dsi/runs/$id/meta"
    run dsi apply base
    [[ $output == *"incomplete earlier run(s): $id"* ]]
    [[ $(cat "$R/var/lib/dsi/runs/$id/status") == interrupted ]]
}

@test "apply refuses an unsupported OS unless explicitly allowed" {
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$R/etc/os-release"
    run dsi apply base
    [[ $status != 0 && $output == *"supports Debian 13"* ]]
    run dsi -s DSI_ALLOW_UNSUPPORTED_OS=true apply base
    [[ $status == 0 ]]
}

@test "first-boot mode records success and implies keep-going" {
    run dsi --unattended --firstboot apply
    [[ $output == *"headless     ok"* ]] # reached despite the firewall failure
    [[ ! -e $R/var/lib/dsi/firstboot.done ]]
    run dsi --unattended --firstboot apply base headless
    [[ $status == 0 ]]
    [[ -e $R/var/lib/dsi/firstboot.done ]]
}

@test "no temporary directories are left behind" {
    dsi apply base
    dsi plan base ssh
    run dsi plan
    run find "$BATS_TEST_TMPDIR" -maxdepth 1 -name 'dsi.*'
    [[ -z $output ]]
}

# A run awaiting confirmation, as an apply over SSH would leave it.
pending_run() {
    dsi apply base >/dev/null
    id=$(ls "$R/var/lib/dsi/runs" | tail -n1)
    echo dsi-revert-test >"$R/var/lib/dsi/runs/$id/revert-scheduled"
}

hold_lock() {
    mkdir -p "$R/var/lib/dsi"
    exec {lockfd}>"$R/var/lib/dsi/dsi.lock"
    flock -n "$lockfd"
}

@test "automatic revert waits for the lock and honours a confirmation made meanwhile" {
    pending_run
    hold_lock
    dsi rollback --run "$id" --module base --if-unconfirmed >"$BATS_TEST_TMPDIR/out" 2>&1 {lockfd}>&- &
    pid=$!
    sleep 1
    kill -0 "$pid" # still waiting for the lock
    [[ $(cat "$R/etc/fake-base") == "managed by dsi" ]]
    : >"$R/var/lib/dsi/runs/$id/confirmed"
    exec {lockfd}>&-
    wait "$pid"
    grep -q "was confirmed; nothing to revert" "$BATS_TEST_TMPDIR/out"
    [[ $(cat "$R/etc/fake-base") == "managed by dsi" ]]
}

@test "automatic revert runs once the lock is free when nobody confirmed" {
    pending_run
    hold_lock
    dsi rollback --run "$id" --module base --if-unconfirmed >"$BATS_TEST_TMPDIR/out" 2>&1 {lockfd}>&- &
    pid=$!
    sleep 1
    exec {lockfd}>&-
    wait "$pid"
    [[ $(cat "$R/etc/fake-base") == "pristine base" ]]
    [[ $(cat "$R/var/lib/dsi/runs/$id/status") == rolled-back ]]
}

@test "dsi confirm waits for a running dsi process instead of interrupting it" {
    pending_run
    hold_lock
    dsi confirm >"$BATS_TEST_TMPDIR/out" 2>&1 {lockfd}>&- &
    pid=$!
    sleep 1
    kill -0 "$pid"
    [[ ! -e $R/var/lib/dsi/runs/$id/confirmed ]]
    exec {lockfd}>&-
    wait "$pid"
    [[ -e $R/var/lib/dsi/runs/$id/confirmed ]]
    grep -q "automatic revert cancelled" "$BATS_TEST_TMPDIR/out"
}

@test "dsi confirm after the automatic revert says it came too late, once" {
    pending_run
    dsi rollback --run "$id" --if-unconfirmed >/dev/null
    run dsi confirm
    [[ $status == 0 && $output == *"was already reverted before this confirmation"* ]]
    run dsi confirm
    [[ $status == 0 && $output == *"nothing awaiting confirmation"* ]]
    [[ $output != *"already reverted"* ]]
}

# A run of base and ssh awaiting confirmation.
pending_run_ssh() {
    dsi apply base ssh >/dev/null
    id=$(ls "$R/var/lib/dsi/runs" | tail -n1)
    echo dsi-revert-test >"$R/var/lib/dsi/runs/$id/revert-scheduled"
}

@test "automatic revert still reverts ssh after another module of the run was rolled back by hand" {
    pending_run_ssh
    dsi rollback --run "$id" --module base >/dev/null
    [[ $(cat "$R/var/lib/dsi/runs/$id/status") == partially-rolled-back ]]
    [[ -f $R/etc/ssh/sshd_config.d/dsi.conf ]]
    run dsi --unattended rollback --run "$id" --module ssh --if-unconfirmed
    [[ $status == 0 ]]
    [[ ! -e $R/etc/ssh/sshd_config.d/dsi.conf ]]
    [[ $(cat "$R/var/lib/dsi/runs/$id/status") == rolled-back ]]
}

@test "after an automatic revert, confirm says it came too late and rollback --last finishes the same run" {
    pending_run_ssh
    dsi --unattended rollback --run "$id" --module ssh --if-unconfirmed >/dev/null
    [[ ! -e $R/etc/ssh/sshd_config.d/dsi.conf ]]
    [[ $(cat "$R/etc/fake-base") == "managed by dsi" ]]
    run dsi confirm
    [[ $output == *"was already reverted before this confirmation"* ]]
    run dsi rollback --last
    [[ $status == 0 && $output == *"rollback of $id complete"* ]]
    [[ $(cat "$R/etc/fake-base") == "pristine base" ]]
    run dsi rollback --last
    [[ $status != 0 && $output == *"no run left to roll back"* ]]
}

@test "rollback --run accepts every run id form that dsi creates, and nothing else" {
    run dsi rollback --run 19990101T000000Z-0000001.1 # same second and PID as another run
    [[ $status != 0 && $output != *"invalid run id"* && $output == *"no such run"* ]]
    for bad in '19990101T000000Z-1;x' '../19990101T000000Z-1' '19990101T000000Z-1.' '19990101T000000Z-1.1.1'; do
        run dsi rollback --run "$bad"
        [[ $status != 0 && $output == *"invalid run id"* ]]
    done
}
