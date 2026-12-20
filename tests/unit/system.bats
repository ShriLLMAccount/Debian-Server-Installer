#!/usr/bin/env bats
# Unit tests for the systemd helpers in lib/system.sh, against a fake
# `systemctl` on PATH (no real systemd is touched).

load ../helpers/common
load ../helpers/lib

setup() {
    dsi_lib_load
    DSI_ROOT='' # the helpers act only on a live system
    export DSI_SYSTEMD_RUN_DIR=$BATS_TEST_TMPDIR/run-systemd
    mkdir -p "$DSI_SYSTEMD_RUN_DIR" "$BATS_TEST_TMPDIR/bin"
    PATH=$BATS_TEST_TMPDIR/bin:$PATH
    CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
}

# fake_systemctl BODY — BODY runs for start/stop/restart/reload-or-restart
fake_systemctl() {
    cat >"$BATS_TEST_TMPDIR/bin/systemctl" <<FAKE
#!/bin/bash
echo "\$*" >>"$CALLS"
case \$1 in
    is-active) exit 3 ;;
    is-enabled) echo enabled; exit 0 ;;
    start | stop | restart | reload-or-restart) $1 ;;
esac
FAKE
    chmod +x "$BATS_TEST_TMPDIR/bin/systemctl"
}

@test "a start job that never finishes is abandoned after the time limit, not waited for" {
    fake_systemctl 'exec sleep 30'
    DSI_SVC_JOB_TIMEOUT=1
    SECONDS=0
    run svc_restart tlp.service --start
    [[ $status == 0 ]]
    ((SECONDS < 10))
    [[ $output == *"did not finish within 1s; the job stays queued"* ]]
    grep -qx 'restart tlp.service' "$CALLS"
}

@test "svc_enable --now reports a queued start and carries on" {
    fake_systemctl 'exec sleep 30'
    DSI_SVC_JOB_TIMEOUT=1
    run svc_enable tlp.service --now
    [[ $status == 0 && $output == *"start tlp.service did not finish"* ]]
}

@test "a failing job still fails" {
    fake_systemctl 'exit 1'
    run svc_restart ssh.service --start
    [[ $status != 0 ]]
    run svc_enable ssh.service --now
    [[ $status != 0 ]]
}

@test "the first-boot unit does not hold up multi-user.target" {
    u=$REPO/services/dsi-firstboot.service
    # multi-user.target wants it; without DefaultDependencies=no the target
    # would be ordered after it, and starting tlp.service (ordered after
    # multi-user.target) from first boot would deadlock.
    grep -qx 'DefaultDependencies=no' "$u"
    grep -qx 'WantedBy=multi-user.target' "$u"
    refute_grep -E '^Before=.*multi-user\.target' "$u"
    grep -Eq '^After=.*basic\.target' "$u"
    grep -Eq '^After=.*network-online\.target' "$u"
    grep -qx 'Conflicts=shutdown.target' "$u"
    grep -qx 'Before=shutdown.target' "$u"
}
