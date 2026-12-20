#!/usr/bin/env bats
# Tests of modules/headless through the real `dsi` command line under an
# alternate root (systemctl --root masks and unmasks unit files there; no
# running systemd is needed or touched).

load ../helpers/common

setup() {
    command -v systemctl >/dev/null || skip "systemctl not installed"
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    R=$BATS_TEST_TMPDIR/root
    export TMPDIR=$BATS_TEST_TMPDIR NO_COLOR=1 DSI_SYSFS_ROOT=$BATS_TEST_TMPDIR/hw
    export DSI_REMOTE_SESSION=no
    mkdir -p "$R/etc" "$DSI_SYSFS_ROOT"
    python3 -I "$REPO/tests/fixtures/sysfs_fixtures.py" qemu-vm "$DSI_SYSFS_ROOT" >/dev/null
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"$R/etc/os-release"
}

hl() {
    "$REPO/bin/dsi" --root "$R" --yes -p generic-x86_64 -s BASE_HOSTNAME=srv -s BASE_ADMIN_USER=alice "$@"
}

state() { systemctl --root="$R" is-enabled "$1" 2>/dev/null || true; }

@test "sleep targets DSI masked are unmasked when sleep is allowed again" {
    hl -s HEADLESS_DISABLE_SLEEP=true apply headless >/dev/null 2>&1
    [[ $(state suspend.target) == masked && $(state hibernate.target) == masked ]]
    run hl -s HEADLESS_DISABLE_SLEEP=false apply headless
    [[ $status == 0 ]]
    [[ $output == *"unmasked suspend.target"* ]]
    [[ $(state suspend.target) != masked && $(state hibernate.target) != masked ]]
}

@test "a sleep target the admin masked before DSI is left masked" {
    systemctl --root="$R" mask suspend.target >/dev/null 2>&1
    hl -s HEADLESS_DISABLE_SLEEP=true apply headless >/dev/null 2>&1
    run hl -s HEADLESS_DISABLE_SLEEP=false apply headless
    [[ $status == 0 ]]
    [[ $output == *"suspend.target is masked but not by DSI"* ]]
    [[ $(state suspend.target) == masked ]]
    [[ $(state hibernate.target) != masked ]] # DSI's own mask is undone
}

@test "a mask the admin set after DSI's mask was rolled back is left masked" {
    hl -s HEADLESS_DISABLE_SLEEP=true apply headless >/dev/null 2>&1
    hl rollback --last >/dev/null 2>&1
    [[ $(state suspend.target) != masked ]]
    systemctl --root="$R" mask suspend.target >/dev/null 2>&1 # the admin's own
    run hl -s HEADLESS_DISABLE_SLEEP=false apply headless
    [[ $status == 0 ]]
    [[ $output == *"suspend.target is masked but not by DSI"* ]]
    [[ $(state suspend.target) == masked ]]
}
