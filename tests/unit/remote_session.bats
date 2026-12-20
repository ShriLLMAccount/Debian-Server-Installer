#!/usr/bin/env bats
# Remote (SSH) session detection: lib/common.sh is_remote_session.
# Tier: unit (fake /proc trees and a stub loginctl; nothing real is probed
# except where a test says so).

load ../helpers/common
load ../helpers/lib

setup() {
    DSI_REMOTE_SESSION_TEST=auto dsi_lib_load
    unset DSI_REMOTE_SESSION SSH_CONNECTION SSH_CLIENT SSH_TTY
    export DSI_PROC_ROOT=$BATS_TEST_TMPDIR/fakeproc
    mkdir -p "$DSI_PROC_ROOT/proc" "$BATS_TEST_TMPDIR/bin"
    export PATH=$BATS_TEST_TMPDIR/bin:$PATH
}

# fake_proc PID PPID COMM [CGROUP]
fake_proc() {
    local d=$DSI_PROC_ROOT/proc/$1
    mkdir -p "$d"
    printf '%s\n' "$3" >"$d/comm"
    printf 'Name:\t%s\nState:\tS (sleeping)\nPPid:\t%s\n' "$3" "$2" >"$d/status"
    printf '0::%s\n' "${4:-/user.slice/user-1000.slice/user@1000.service/app.slice}" >"$d/cgroup"
}

stub_loginctl() { # stub_loginctl SESSION REMOTE
    cat >"$BATS_TEST_TMPDIR/bin/loginctl" <<STUB
#!/bin/sh
[ "\$1 \$2 \$3 \$4 \$5" = "show-session $1 -p Remote --value" ] && echo $2 && exit 0
exit 1
STUB
    chmod +x "$BATS_TEST_TMPDIR/bin/loginctl"
}

@test "SSH environment variables mean remote" {
    SSH_CONNECTION='192.0.2.1 50000 192.0.2.2 22' run is_remote_session
    [ "$status" -eq 0 ]
    SSH_TTY=/dev/pts/0 run is_remote_session
    [ "$status" -eq 0 ]
}

@test "DSI_REMOTE_SESSION overrides detection both ways" {
    DSI_REMOTE_SESSION=yes run is_remote_session
    [ "$status" -eq 0 ]
    DSI_REMOTE_SESSION=no SSH_CONNECTION='192.0.2.1 50000 192.0.2.2 22' run is_remote_session
    [ "$status" -eq 1 ]
}

@test "sudo over SSH (no SSH_* variables): an sshd-session ancestor means remote" {
    fake_proc 900 800 dsi
    fake_proc 800 700 sudo
    fake_proc 700 600 bash
    fake_proc 600 500 sshd-session
    fake_proc 500 1 sshd
    run _dsi_sshd_ancestor 900
    [ "$status" -eq 0 ]
}

@test "older OpenSSH process name sshd is recognised" {
    fake_proc 900 700 sudo
    fake_proc 700 650 bash
    fake_proc 650 1 sshd
    run _dsi_sshd_ancestor 900
    [ "$status" -eq 0 ]
}

@test "a local console login has no sshd ancestor" {
    fake_proc 900 800 sudo
    fake_proc 800 700 bash
    fake_proc 700 1 login
    run _dsi_sshd_ancestor 900
    [ "$status" -eq 1 ]
}

@test "a process named like sshd but further away than the chain is not followed past PID 1" {
    fake_proc 900 1 dsi
    fake_proc 1 0 sshd
    run _dsi_sshd_ancestor 900
    [ "$status" -eq 1 ]
}

@test "missing or malformed /proc entries end the walk safely" {
    fake_proc 900 800 sudo
    run _dsi_sshd_ancestor 900
    [ "$status" -eq 1 ]
    mkdir -p "$DSI_PROC_ROOT/proc/950"
    printf 'bash\n' >"$DSI_PROC_ROOT/proc/950/comm"
    printf 'PPid:\tnot-a-number\n' >"$DSI_PROC_ROOT/proc/950/status"
    run _dsi_sshd_ancestor 950
    [ "$status" -eq 1 ]
}

@test "a parent loop does not hang" {
    fake_proc 900 901 bash
    fake_proc 901 900 bash
    run timeout 10 bash -c "source '$REPO/lib/common.sh'; DSI_PROC_ROOT='$DSI_PROC_ROOT' _dsi_sshd_ancestor 900"
    [ "$status" -eq 1 ]
}

@test "tmux started over SSH: logind reports the session as remote" {
    fake_proc 900 400 bash /user.slice/user-1000.slice/session-7.scope
    fake_proc 400 1 tmux /user.slice/user-1000.slice/session-7.scope
    stub_loginctl 7 yes
    run _dsi_logind_session_remote 900
    [ "$status" -eq 0 ]
}

@test "a local logind session is not remote" {
    fake_proc 900 1 bash /user.slice/user-1000.slice/session-3.scope
    stub_loginctl 3 no
    run _dsi_logind_session_remote 900
    [ "$status" -eq 1 ]
}

@test "no session scope (system service such as first boot) is not remote" {
    fake_proc 900 1 dsi /system.slice/dsi-firstboot.service
    stub_loginctl 7 yes
    run _dsi_logind_session_remote 900
    [ "$status" -eq 1 ]
}

@test "is_remote_session uses the ancestor check for the current process" {
    # The fake tree describes this shell's own PID ($BASHPID), so call the
    # function directly rather than through bats' run (another process).
    fake_proc "$BASHPID" 600 bash
    fake_proc 600 1 sshd-session
    is_remote_session
}

@test "is_remote_session is false for a local console process" {
    fake_proc "$BASHPID" 700 bash
    fake_proc 700 1 login
    if is_remote_session; then false; fi
}
