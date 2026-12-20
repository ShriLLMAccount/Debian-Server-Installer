#!/usr/bin/env bats
# ssh module: service handling after rollback/remove (module_reconcile).
# Service helpers are stubbed; the real systemd path is exercised in the
# QEMU tier.

load ../helpers/common
load ../helpers/lib

setup() {
    dsi_lib_load
    OPT_CONFIG='' OPT_NO_SYSTEM_CONFIG=1 OPT_PROFILE=generic-x86_64 OPT_KEEP_GOING=0
    OPT_SETS=(BASE_HOSTNAME=h BASE_ADMIN_USER=u)
    load_configuration
    # shellcheck source=/dev/null
    source "$REPO/modules/ssh/module.sh"
    CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    SOCKET_STATE=disabled SOCKET_ACTIVE=no CONFIG_OK=yes
    is_live_system() { return 0; }
    _ssh_test_config() { [[ $CONFIG_OK == yes ]]; }
    svc_daemon_reload() { echo daemon-reload >>"$CALLS"; }
    svc_state() { [[ $1 == ssh.socket ]] && printf '%s' "$SOCKET_STATE" || printf 'enabled'; }
    svc_is_active() { [[ $1 == ssh.socket ]] && [[ $SOCKET_ACTIVE == yes ]] || [[ $1 == ssh.service ]]; }
    svc_restart() { echo "restart $1" >>"$CALLS"; }
    svc_reload_or_restart() { echo "reload-or-restart $1" >>"$CALLS"; }
}

@test "reconcile without socket activation reloads ssh.service only" {
    module_reconcile
    grep -qx 'reload-or-restart ssh.service' "$CALLS"
    refute_grep 'ssh.socket' "$CALLS"
}

@test "reconcile with an active ssh.socket restarts it so a restored port applies" {
    SOCKET_STATE=enabled SOCKET_ACTIVE=yes
    module_reconcile
    grep -qx 'daemon-reload' "$CALLS"
    grep -qx 'restart ssh.socket' "$CALLS"
    grep -qx 'reload-or-restart ssh.service' "$CALLS"
    # daemon-reload must come before the socket restart
    [[ $(grep -n daemon-reload "$CALLS" | cut -d: -f1) -lt $(grep -n 'restart ssh.socket' "$CALLS" | cut -d: -f1) ]]
}

@test "reconcile with an enabled but inactive socket still asks for the restart" {
    SOCKET_STATE=enabled SOCKET_ACTIVE=no
    module_reconcile
    grep -qx 'restart ssh.socket' "$CALLS"
}

@test "reconcile touches no service when sshd -t fails" {
    CONFIG_OK=no
    run module_reconcile
    [[ $status -ne 0 ]]
    [[ $output == *"sshd -t fails after rollback"* ]]
    [[ ! -s $CALLS ]]
}
