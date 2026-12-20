#!/usr/bin/env bats
# Tests of modules/networking (NETWORK_MANAGE=true) through the real `dsi`
# command line under an alternate root: which interfaces DSI may give its
# own ifupdown file. Packages are not installed under an alternate root.

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    R=$BATS_TEST_TMPDIR/root
    export TMPDIR=$BATS_TEST_TMPDIR NO_COLOR=1 DSI_SYSFS_ROOT=$BATS_TEST_TMPDIR/hw
    export DSI_REMOTE_SESSION=no
    mkdir -p "$R/etc/network/interfaces.d" "$DSI_SYSFS_ROOT"
    python3 -I "$REPO/tests/fixtures/sysfs_fixtures.py" qemu-vm "$DSI_SYSFS_ROOT" >/dev/null
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"$R/etc/os-release"
    printf 'source /etc/network/interfaces.d/*\n\nauto lo\niface lo inet loopback\n' >"$R/etc/network/interfaces"
}

net() {
    "$REPO/bin/dsi" --root "$R" --yes -p generic-x86_64 -s BASE_HOSTNAME=srv -s BASE_ADMIN_USER=alice \
        -s NETWORK_MANAGE=true -s NETWORK_INTERFACE=eth0 -s NETWORK_INSTALL_FIRMWARE=false "$@" apply networking
}

DROPIN=etc/network/interfaces.d/dsi-eth0

@test "an interface nobody configures gets DSI's DHCP file, once" {
    run net
    [[ $status == 0 ]]
    grep -qx 'iface eth0 inet dhcp' "$R/$DROPIN"
    run net
    [[ $status == 0 && $output == *"networking   ok"* && $output != *"(changed)"* ]]
}

@test "an interface the admin configured in interfaces.d is left alone" {
    printf 'auto eth0\niface eth0 inet static\n    address 192.0.2.10/24\n' >"$R/etc/network/interfaces.d/eth0"
    run net
    [[ $status == 0 ]]
    [[ $output == *"eth0 is already configured in /etc/network/interfaces.d/eth0"* ]]
    [[ ! -e $R/$DROPIN ]]
}

@test "an interface configured in the main file is left alone" {
    printf 'auto lo eth0\niface lo inet loopback\niface eth0 inet static\n    address 192.0.2.10/24\n' \
        >"$R/etc/network/interfaces"
    run net
    [[ $status == 0 && $output == *"eth0 is already configured in /etc/network/interfaces;"* ]]
    [[ ! -e $R/$DROPIN ]]
}

@test "a bridge port is left alone, and DSI's earlier file is removed" {
    net >/dev/null 2>&1
    [[ -f $R/$DROPIN ]]
    printf 'auto br0\niface br0 inet dhcp\n    bridge_ports eth0\n' >"$R/etc/network/interfaces.d/br0"
    run net
    [[ $status == 0 && $output == *"configured in /etc/network/interfaces.d/br0"* ]]
    [[ ! -e $R/$DROPIN ]]
}

@test "a similar name, a comment or a VLAN on top does not count" {
    printf '# eth0 was here\nauto eth01\niface eth01 inet dhcp\niface eth0.100 inet manual\n' \
        >"$R/etc/network/interfaces.d/other"
    run net
    [[ $status == 0 && -f $R/$DROPIN ]]
}

@test "warns when interfaces.d is not sourced" {
    printf 'auto lo\niface lo inet loopback\n' >"$R/etc/network/interfaces"
    run net
    [[ $status == 0 && $output == *"does not source /etc/network/interfaces.d/*"* ]]
}
