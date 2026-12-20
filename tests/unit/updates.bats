#!/usr/bin/env bats
# modules/updates through the real `dsi` under an alternate root; the
# effective APT configuration is read back with the real apt-config parser,
# next to the origin list that Debian 13's unattended-upgrades (2.12) ships.

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    R=$BATS_TEST_TMPDIR/root
    export TMPDIR=$BATS_TEST_TMPDIR NO_COLOR=1 DSI_SYSFS_ROOT=$BATS_TEST_TMPDIR/hw DSI_REMOTE_SESSION=no
    mkdir -p "$R/etc" "$DSI_SYSFS_ROOT" "$BATS_TEST_TMPDIR/parts"
    printf 'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\n' >"$R/etc/os-release"
    # The Origins-Pattern entries active in Debian's /etc/apt/apt.conf.d/50unattended-upgrades
    cat >"$BATS_TEST_TMPDIR/parts/50unattended-upgrades" <<'DEB'
Unattended-Upgrade::Origins-Pattern {
        "origin=Debian,codename=${distro_codename},label=Debian";
        "origin=Debian,codename=${distro_codename},label=Debian-Security";
        "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
DEB
    printf 'Dir::Etc::Parts "%s/parts";\nDir::Etc::main "/dev/null";\n' "$BATS_TEST_TMPDIR" >"$BATS_TEST_TMPDIR/apt.conf"
}

apply_updates() {
    "$REPO/bin/dsi" --root "$R" --yes -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob "$@" apply updates >/dev/null 2>&1
    cp "$R/etc/apt/apt.conf.d/52dsi-unattended-upgrades" "$BATS_TEST_TMPDIR/parts/"
}

effective() { APT_CONFIG=$BATS_TEST_TMPDIR/apt.conf apt-config dump; }

@test "only security origins remain effective, and kernels are excluded" {
    command -v apt-config >/dev/null || skip "apt-config not installed"
    apply_updates
    run effective
    [[ $status == 0 ]]
    [[ $output == *'Origins-Pattern:: "origin=Debian,codename=${distro_codename}-security,label=Debian-Security"'* ]]
    [[ $output == *'Origins-Pattern:: "origin=Debian,codename=${distro_codename},label=Debian-Security"'* ]]
    [[ $output != *'label=Debian";'* ]] # Debian's main-archive (point release) origin is gone
    [[ $(grep -c 'Origins-Pattern::' <<<"$output") == 2 ]]
    [[ $output == *'Package-Blacklist:: "^linux-image-"'* ]]
    [[ $output == *'APT::Periodic::Unattended-Upgrade "1"'* ]]
    [[ $output == *'Unattended-Upgrade::Automatic-Reboot "false"'* ]]
}

@test "kernel exclusion can be turned off; unattended upgrades can be turned off" {
    command -v apt-config >/dev/null || skip "apt-config not installed"
    apply_updates -s UPDATES_EXCLUDE_KERNEL=false -s UPDATES_UNATTENDED_SECURITY=false
    run effective
    [[ $output != *'^linux-image-'* ]]
    [[ $output == *'APT::Periodic::Unattended-Upgrade "0"'* ]]
}
