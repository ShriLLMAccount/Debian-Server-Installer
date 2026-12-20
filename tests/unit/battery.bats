#!/usr/bin/env bats
# Tests of modules/battery through the real `dsi` command line, on a
# simulated MacBookPro11,5 (tests/fixtures/sysfs_fixtures.py) under an
# alternate root. Nothing is written to a real SMC: under --root the module
# never runs the SMC wrapper.

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    R=$BATS_TEST_TMPDIR/root
    export TMPDIR=$BATS_TEST_TMPDIR NO_COLOR=1 DSI_SYSFS_ROOT=$BATS_TEST_TMPDIR/hw
    export DSI_REMOTE_SESSION=no
    mkdir -p "$R/etc" "$DSI_SYSFS_ROOT"
    python3 -I "$REPO/tests/fixtures/sysfs_fixtures.py" macbookpro11-5 "$DSI_SYSFS_ROOT" >/dev/null
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"$R/etc/os-release"
}

bat() {
    "$REPO/bin/dsi" --root "$R" --yes -p macbookpro11-5 -s BASE_HOSTNAME=mbp -s BASE_ADMIN_USER=alice "$@"
}

SMC_UNIT=etc/systemd/system/dsi-apple-smc-charge-limit.service
SMC_WANTS=etc/systemd/system/multi-user.target.wants/dsi-apple-smc-charge-limit.service
SMC_CONF=etc/dsi/apple-smc-charge-limit.conf

@test "without the SMC opt-in the module skips and installs nothing" {
    run bat apply battery
    [[ $status == 0 ]]
    [[ $output == *"Direct SMC writes are opt-in"* ]]
    [[ $output == *"battery      skipped"* ]]
    [[ ! -e $R/$SMC_UNIT && ! -e $R/$SMC_CONF ]]
}

@test "with the opt-in the boot service is installed, enabled and its config is private" {
    command -v gcc >/dev/null || skip "gcc not installed (the SMC helper is built from source)"
    run bat -s BATTERY_APPLE_SMC_ENABLE=true apply battery
    [[ $status == 0 ]]
    [[ -f $R/$SMC_UNIT && -L $R/$SMC_WANTS ]]
    [[ $(stat -c %a "$R/$SMC_CONF") == 600 ]]
    grep -qx 'LIMIT=60' "$R/$SMC_CONF"
    [[ -x $R/usr/local/lib/dsi/macbook-charge-limit ]]
}

@test "withdrawing the SMC opt-in turns the boot service off without an SMC write" {
    command -v gcc >/dev/null || skip "gcc not installed (the SMC helper is built from source)"
    bat -s BATTERY_APPLE_SMC_ENABLE=true apply battery >/dev/null 2>&1
    [[ -L $R/$SMC_WANTS ]]
    run bat -s BATTERY_APPLE_SMC_ENABLE=false verify battery # opt-in withdrawn, not yet applied
    [[ $status != 0 && $output == *"installed although BATTERY_APPLE_SMC_ENABLE=false"* ]]
    run bat -s BATTERY_APPLE_SMC_ENABLE=false apply battery
    [[ $status == 0 ]]
    [[ ! -e $R/$SMC_UNIT && ! -e $R/$SMC_WANTS && ! -e $R/$SMC_CONF ]]
    [[ $output == *"boot services turned off (BATTERY_APPLE_SMC_ENABLE=false)"* ]]
    [[ $output == *"keeps its current charge limit"* ]]
    # the helper stays: `dsi remove battery` needs it to restore the original
    [[ -x $R/usr/local/lib/dsi/dsi-apple-smc-charge-limit ]]
    run bat -s BATTERY_APPLE_SMC_ENABLE=false verify battery
    [[ $status == 0 ]]
    run bat -s BATTERY_APPLE_SMC_ENABLE=false apply battery
    [[ $output == *"battery      skipped"* ]] # nothing left to turn off
}

@test "BATTERY_METHOD=none also turns an earlier SMC service off" {
    command -v gcc >/dev/null || skip "gcc not installed (the SMC helper is built from source)"
    bat -s BATTERY_APPLE_SMC_ENABLE=true apply battery >/dev/null 2>&1
    run bat -s BATTERY_APPLE_SMC_ENABLE=true -s BATTERY_METHOD=none apply battery
    [[ $status == 0 ]]
    [[ ! -e $R/$SMC_UNIT && ! -e $R/$SMC_WANTS ]]
    [[ $output == *"boot services turned off (BATTERY_METHOD=none)"* ]]
}
