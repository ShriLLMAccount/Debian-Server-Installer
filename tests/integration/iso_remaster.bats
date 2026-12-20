#!/usr/bin/env bats
# Integration tests for installer/build-iso.sh, installer/generate-preseed.sh,
# installer/d-i/dsi-vm-guard.sh and the refusal paths of installer/write-usb.sh.
#
# Tier: container/host integration. A synthetic Debian-like ISO (real boot
# records, dummy kernel) is remastered; nothing is booted and no block device
# is written. Booting real media is covered by tests/virtual-machine.

setup_file() {
    for t in xorriso cpio ssh-keygen; do
        command -v "$t" >/dev/null || skip "$t not installed"
    done
    [[ -f /usr/lib/ISOLINUX/isolinux.bin || -f /usr/lib/syslinux/isolinux.bin ]] || skip "isolinux not installed"
    export REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    export D=$BATS_FILE_TMPDIR
    "$REPO/tests/integration/make-fake-debian-iso.sh" "$D/debian.iso"
    (cd "$D" && sha256sum debian.iso >SHA256SUMS)
    ssh-keygen -q -t ed25519 -N '' -C test@dsi -f "$D/key"
    cat >"$D/dsi.conf" <<'EOF'
DSI_PROFILE=macbookpro11-5
BASE_HOSTNAME=mbp-server
BASE_ADMIN_USER=alice
INSTALL_USER_FULLNAME="Alice Admin"
TAILSCALE_ENABLE=true
EOF
    "$REPO/installer/build-iso.sh" --iso "$D/debian.iso" --output "$D/dsi.iso" -c "$D/dsi.conf" \
        --authorized-keys "$D/key.pub" --sha256sums "$D/SHA256SUMS" >"$D/build-int.log" 2>&1
    "$REPO/installer/build-iso.sh" --iso "$D/debian.iso" --output "$D/dsi-vm-test.iso" \
        -s DSI_PROFILE=generic-x86_64 -s BASE_HOSTNAME=vmtest -s BASE_ADMIN_USER=tester \
        --authorized-keys "$D/key.pub" --mode vm-test-destructive --i-understand-this-erases-disks \
        --sha256sums "$D/SHA256SUMS" >"$D/build-vm.log" 2>&1
    for n in dsi dsi-vm-test; do
        mkdir -p "$D/$n"
        xorriso -osirrox on -indev "$D/$n.iso" -extract / "$D/$n" >/dev/null 2>&1
        chmod -R u+w "$D/$n"
        mkdir -p "$D/$n-initrd"
        (cd "$D/$n-initrd" && gzip -dc "$D/$n/install.amd/initrd-dsi.gz" | cpio --quiet -id)
    done
}

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    D=$BATS_FILE_TMPDIR
    B=$REPO/installer/build-iso.sh
}

# ---- interactive medium ---------------------------------------------------

# copy_tree DEST — the working tree's tracked files (as modified), no .git
copy_tree() {
    mkdir -p "$1"
    (cd "$REPO" && git ls-files -z -c | xargs -0 cp --parents -t "$1" 2>/dev/null) || true
}

# build_from TREE ISO — build an interactive medium from another DSI tree
build_from() {
    "$1/installer/build-iso.sh" --iso "$D/debian.iso" --output "$2" --sha256sums "$D/SHA256SUMS" \
        -s DSI_PROFILE=generic-x86_64 -s BASE_HOSTNAME=snap -s BASE_ADMIN_USER=tester \
        --authorized-keys "$D/key.pub" >"$2.log" 2>&1
}

@test "only tracked files reach the medium; untracked files are reported, not copied" {
    command -v git >/dev/null || skip "git not installed"
    t=$BATS_TEST_TMPDIR/tree
    copy_tree "$t"
    git -C "$t" init -q
    git -C "$t" add -A
    git -C "$t" -c user.name=t -c user.email=t@example.invalid commit -qm snapshot
    echo "not for the medium" >"$t/secret-notes.txt"    # untracked, not ignored
    mkdir -p "$t/modules/base" && echo x >"$t/modules/base/stray.sh"
    build_from "$t" "$BATS_TEST_TMPDIR/snap.iso"
    grep -q "2 untracked file(s)" "$BATS_TEST_TMPDIR/snap.iso.log"
    run xorriso -osirrox on -indev "$BATS_TEST_TMPDIR/snap.iso" -find /dsi/repo -type f
    [[ $output == *"/dsi/repo/bin/dsi"* ]]
    [[ $output != *"secret-notes.txt"* ]]
    [[ $output != *"stray.sh"* ]]
}

@test "a tracked symlink is copied as a link, never its target; a deleted tracked file is skipped" {
    command -v git >/dev/null || skip "git not installed"
    t=$BATS_TEST_TMPDIR/tree-link
    copy_tree "$t"
    echo "DSI-OUTSIDE-MARKER-7f3a" >"$BATS_TEST_TMPDIR/outside-secret"
    ln -s "$BATS_TEST_TMPDIR/outside-secret" "$t/docs/outside-link"
    git -C "$t" init -q
    git -C "$t" add -A
    git -C "$t" -c user.name=t -c user.email=t@example.invalid commit -qm snapshot
    rm "$t/CHANGELOG.md"                                 # tracked, deleted in the working tree
    build_from "$t" "$BATS_TEST_TMPDIR/link.iso"
    run xorriso -osirrox on -indev "$BATS_TEST_TMPDIR/link.iso" -find /dsi/repo/docs -name outside-link -type l
    [[ $output == *"/dsi/repo/docs/outside-link"* ]]
    run grep -c DSI-OUTSIDE-MARKER-7f3a "$BATS_TEST_TMPDIR/link.iso"
    [[ $output == 0 ]]
    grep -qx 'git_uncommitted_changes=yes' "$BATS_TEST_TMPDIR/link.iso.BUILD-INFO"
}

@test "without git metadata only the known parts of the tree are copied" {
    t=$BATS_TEST_TMPDIR/tree-nogit
    copy_tree "$t"
    echo "not for the medium" >"$t/secret-notes.txt"
    mkdir -p "$t/private" && echo x >"$t/private/key"
    build_from "$t" "$BATS_TEST_TMPDIR/nogit.iso"
    run xorriso -osirrox on -indev "$BATS_TEST_TMPDIR/nogit.iso" -find /dsi/repo -type f
    [[ $output == *"/dsi/repo/bin/dsi"* ]]
    [[ $output == *"/dsi/repo/modules/"* ]]
    [[ $output != *"secret-notes.txt"* ]]
    [[ $output != *"/dsi/repo/private"* ]]
    [[ $output != *"/dsi/repo/tests"* ]]
}

@test "interactive build: checksums, build info and sha256 file" {
    (cd "$D/dsi" && md5sum --quiet -c md5sum.txt)
    grep -qx 'mode=interactive' "$D/dsi.iso.BUILD-INFO"
    (cd "$D" && sha256sum -c dsi.iso.sha256)
}

@test "interactive build keeps both BIOS and UEFI El Torito boot images" {
    run xorriso -indev "$D/dsi.iso" -report_el_torito plain
    [[ $output == *"BIOS"* ]]
    [[ $output == *"UEFI"* ]]
}

@test "interactive build keeps the original initrd byte-identical" {
    xorriso -osirrox on -indev "$D/debian.iso" -extract /install.amd/initrd.gz "$BATS_TEST_TMPDIR/orig.gz" \
        >/dev/null 2>&1
    cmp "$D/dsi/install.amd/initrd.gz" "$BATS_TEST_TMPDIR/orig.gz"
}

@test "GRUB: DSI entry is first and default, loads both initrds" {
    g=$D/dsi/boot/grub/grub.cfg
    grep -qx 'set default=0' "$g"
    first=$(grep -m1 '^menuentry' "$g")
    [[ $first == *DSI* ]]
    grep -Eq '^\s*initrd\s+/install.amd/initrd.gz /install.amd/initrd-dsi.gz$' "$g"
    refute_grep 'set timeout=3' "$g"
}

@test "isolinux: dsi.cfg included first and is the only default" {
    grep -q 'include dsi.cfg' "$D/dsi/isolinux/isolinux.cfg"
    grep -q 'menu default' "$D/dsi/isolinux/dsi.cfg"
    grep -q 'initrd=/install.amd/initrd.gz,/install.amd/initrd-dsi.gz' "$D/dsi/isolinux/dsi.cfg"
    # No other file may set a default, a timeout or an automatic boot
    # (Debian's gtk.cfg "default installgui" and spkgtk.cfg "ontimeout"
    # would otherwise win over dsi.cfg).
    for f in "$D"/dsi/isolinux/*.cfg; do
        [[ ${f##*/} == isolinux.cfg || ${f##*/} == dsi.cfg ]] && continue
        refute_grep -E '^[[:space:]]*(menu[[:space:]]+default|default|timeout|ontimeout|menu[[:space:]]+autoboot)([[:space:]]|$)' "$f"
    done
    grep -q '# disabled by DSI: default installgui' "$D/dsi/isolinux/gtk.cfg"
    grep -q '# disabled by DSI: ontimeout' "$D/dsi/isolinux/spkgtk.cfg"
    grep -q 'label installspk' "$D/dsi/isolinux/spkgtk.cfg"
    # Interactive media wait for the operator.
    grep -qx 'timeout 0' "$D/dsi/isolinux/isolinux.cfg"
}

@test "interactive preseed never confirms partitioning and never sets a password" {
    p=$D/dsi-initrd/preseed.cfg
    [[ -f $p ]]
    refute_directive 'partman/confirm' "$p"
    refute_directive 'partman-auto/disk' "$p"
    refute_directive 'user-password' "$p"
    refute_directive 'early_command' "$p"
    [[ ! -e $D/dsi-initrd/dsi-vm-guard.sh ]]
    grep -q 'passwd/root-login boolean false' "$p"
    grep -q 'netcfg/get_hostname string mbp-server' "$p"
    grep -q 'passwd/username string alice' "$p"
    # Language, country and locale together, or the installer asks.
    grep -q 'debian-installer/language string en$' "$p"
    grep -q 'debian-installer/country string US$' "$p"
    grep -q 'debian-installer/locale string en_US.UTF-8$' "$p"
    grep -q 'preseed/late_command string sh /cdrom/dsi/repo/installer/d-i/late-command.sh' "$p"
    grep -q 'force-efi-extra-removable boolean true' "$p"
}

@test "/dsi payload: repo without tests or CI, keys and filtered config" {
    [[ -x $D/dsi/dsi/repo/bin/dsi ]]
    [[ -f $D/dsi/dsi/repo/installer/d-i/late-command.sh ]]
    [[ ! -e $D/dsi/dsi/repo/tests ]]
    [[ ! -e $D/dsi/dsi/repo/.github ]]
    cmp "$D/key.pub" "$D/dsi/dsi/authorized_keys"
    c=$D/dsi/dsi/dsi.conf
    grep -q '^BASE_HOSTNAME=mbp-server' "$c"
    grep -q '^DSI_PROFILE=' "$c"
    grep -qx 'BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE=/etc/dsi/admin_authorized_keys' "$c"
    refute_grep 'INSTALL_USER_PASSWORD_HASH' "$c"
}

@test "/dsi payload contains no private key material" {
    run grep -rlE '^-----BEGIN ([A-Z0-9]+ )?PRIVATE KEY-----' "$D/dsi/dsi"
    [[ $status -ne 0 ]]
}

# ---- VM test medium -------------------------------------------------------

@test "vm-test preseed: guarded partman confirmations on /dev/vda only" {
    p=$D/dsi-vm-test-initrd/preseed.cfg
    grep -q 'preseed/early_command string sh /dsi-vm-guard.sh early' "$p"
    grep -q 'partman/early_command string sh /dsi-vm-guard.sh partman' "$p"
    grep -q 'partman-auto/disk string /dev/vda' "$p"
    grep -q 'partman/confirm boolean true' "$p"
    grep -q 'grub-installer/bootdev string /dev/vda' "$p"
    grep -q 'apt-setup/cdrom/set-first boolean false' "$p"
    grep -q 'debian-installer/exit/poweroff boolean true' "$p"
    grep -qx 'mode=vm-test-destructive' "$D/dsi-vm-test.iso.BUILD-INFO"
}

@test "vm-test guard has the disposable serial substituted" {
    g=$D/dsi-vm-test-initrd/dsi-vm-guard.sh
    grep -q 'SERIAL_WANTED="DSI-DISPOSABLE-TEST"' "$g"
    refute_grep '@DSI_VM_DISK_SERIAL@' "$g"
    sh -n "$g"
}

@test "disposable serial fits virtio-blk's 20-byte serial field" {
    # Found by a real Debian VM run: virtio-blk truncates serials to 20 bytes,
    # so a longer constant can never match inside the guest.
    serial=$(sed -n 's/^DSI_VM_DISK_SERIAL=//p' "$REPO/installer/lib.sh")
    [[ -n $serial && ${#serial} -le 20 ]]
    [[ $serial =~ ^[A-Za-z0-9-]+$ ]]
    # The harness takes the serial from installer/lib.sh, not a copy.
    grep -q 'serial=$VM_DISK_SERIAL' "$REPO/tests/virtual-machine/run-vm-tests.sh"
    refute_grep 'DSI-DISPOSABLE-TEST' "$REPO/tests/virtual-machine/run-vm-tests.sh"
}

@test "vm-test menus boot automatically on the serial console" {
    grep -qx 'set timeout=3' "$D/dsi-vm-test/boot/grub/grub.cfg"
    grep -q 'console=ttyS0,115200n8' "$D/dsi-vm-test/boot/grub/grub.cfg"
    grep -q 'priority=critical' "$D/dsi-vm-test/isolinux/dsi.cfg"
    # BIOS: boots the DSI entry after 3 s; nothing else can take over.
    grep -qx 'timeout 30' "$D/dsi-vm-test/isolinux/isolinux.cfg"
    for f in "$D"/dsi-vm-test/isolinux/*.cfg; do
        [[ ${f##*/} == isolinux.cfg || ${f##*/} == dsi.cfg ]] && continue
        refute_grep -E '^[[:space:]]*(menu[[:space:]]+default|default|timeout|ontimeout|menu[[:space:]]+autoboot)([[:space:]]|$)' "$f"
    done
}

# ---- build refusals -------------------------------------------------------

@test "refuses vm-test mode without the erase acknowledgement" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/x-vm-test.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --authorized-keys "$D/key.pub" --mode vm-test-destructive
    [[ $status -ne 0 ]]
    [[ $output == *i-understand-this-erases-disks* ]]
    [[ ! -e $BATS_TEST_TMPDIR/x-vm-test.iso ]]
}

@test "refuses a vm-test output name without 'vm-test'" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/x.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --authorized-keys "$D/key.pub" --mode vm-test-destructive \
        --i-understand-this-erases-disks
    [[ $status -ne 0 ]]
    [[ ! -e $BATS_TEST_TMPDIR/x.iso ]]
}

@test "refuses vm-test mode without authorized keys" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/x-vm-test.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --mode vm-test-destructive --i-understand-this-erases-disks --no-verify
    [[ $status -ne 0 ]]
    [[ $output == *"need --authorized-keys"* ]]
}

@test "refuses to write to a device path" {
    run "$B" --iso "$D/debian.iso" --output /dev/sdq -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob
    [[ $status -ne 0 ]]
}

@test "refuses to overwrite an existing output without --force" {
    run "$B" --iso "$D/debian.iso" --output "$D/dsi.iso" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob
    [[ $status -ne 0 ]]
    [[ $output == *exists* ]]
}

@test "refuses an input ISO whose checksum does not match" {
    echo "0000000000000000000000000000000000000000000000000000000000000000  debian.iso" >"$BATS_TEST_TMPDIR/SUMS"
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --sha256sums "$BATS_TEST_TMPDIR/SUMS"
    [[ $status -ne 0 ]]
    [[ $output == *"SHA-256 mismatch"* ]]
    [[ ! -e $BATS_TEST_TMPDIR/o.iso ]]
}

@test "refuses to build from an unverified ISO unless --no-verify is given" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob
    [[ $status -ne 0 ]]
    [[ $output == *--sha256sums* && $output == *--no-verify* ]]
    [[ ! -e $BATS_TEST_TMPDIR/o.iso ]]
}

@test "--no-verify builds with a warning and records the input as unverified" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob \
        --no-verify
    [[ $status -eq 0 ]]
    [[ $output == *"NOT verified"* ]]
    grep -qx 'input_iso_verified=no' "$BATS_TEST_TMPDIR/o.iso.BUILD-INFO"
}

@test "a verified build records the checksum check" {
    grep -qx 'input_iso_verified=sha256' "$D/dsi/dsi/BUILD-INFO"
    grep -qx 'input_iso_verified=sha256' "$D/dsi-vm-test/dsi/BUILD-INFO"
}

@test "refuses a private key passed as --authorized-keys" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --authorized-keys "$D/key" --no-verify
    [[ $status -ne 0 ]]
    [[ $output == *"no valid SSH public key"* ]]
    [[ ! -e $BATS_TEST_TMPDIR/o.iso ]]
}

@test "refuses invalid hostname and reserved user names" {
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s 'BASE_HOSTNAME=bad_host;rm' \
        -s BASE_ADMIN_USER=bob --no-verify
    [[ $status -ne 0 ]]
    [[ $output == *BASE_HOSTNAME* ]]
    run "$B" --iso "$D/debian.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=ok -s BASE_ADMIN_USER=root \
        --no-verify
    [[ $status -ne 0 ]]
    [[ $output == *BASE_ADMIN_USER* ]]
    [[ ! -e $BATS_TEST_TMPDIR/o.iso ]]
}

@test "refuses non-Debian-13 media unless --allow-other-release" {
    t=$BATS_TEST_TMPDIR/t
    mkdir -p "$t"
    xorriso -osirrox on -indev "$D/debian.iso" -extract / "$t" >/dev/null 2>&1
    chmod -R u+w "$t"
    echo 'Debian GNU/Linux 12.9.0 "Bookworm"' >"$t/.disk/info"
    xorriso -as mkisofs -quiet -R -J -o "$BATS_TEST_TMPDIR/old.iso" "$t" 2>/dev/null
    run "$B" --iso "$BATS_TEST_TMPDIR/old.iso" --output "$BATS_TEST_TMPDIR/o.iso" -s BASE_HOSTNAME=a \
        -s BASE_ADMIN_USER=bob --no-verify
    [[ $status -ne 0 ]]
    [[ $output == *"not Debian 13 media"* ]]
}

# ---- preseed generator ----------------------------------------------------

@test "generate-preseed refuses vm-test mode without acknowledgement" {
    run "$REPO/installer/generate-preseed.sh" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob --mode vm-test-destructive
    [[ $status -ne 0 ]]
}

@test "generate-preseed writes a crypted password only when one is configured" {
    # openssl passwd -6 -salt saltsalt test (a test-only hash of the word "test")
    h='$6$saltsalt$JcVDtuB6d1BHhCd5RPBh8g8xX/1CbY8EU2PN0MTaj2/Mypw4P./C6dN4j0HALhzBDTocyW1Jm.gYaTPjFGCV40'
    run "$REPO/installer/generate-preseed.sh" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob \
        -s "INSTALL_USER_PASSWORD_HASH=$h"
    [[ $status -eq 0 ]]
    [[ $output == *"passwd/user-password-crypted password $h"* ]]
    [[ $output == *"partman/confirm is NOT preseeded"* ]]
    refute_output_contains 'd-i partman/confirm'
}

@test "generate-preseed rejects a malformed proxy and mirror" {
    run "$REPO/installer/generate-preseed.sh" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob \
        -s 'INSTALL_HTTP_PROXY=http://user:pw@proxy:3128'
    [[ $status -ne 0 ]]
    run "$REPO/installer/generate-preseed.sh" -s BASE_HOSTNAME=a -s BASE_ADMIN_USER=bob \
        -s 'INSTALL_MIRROR_HOST=deb.debian.org;reboot'
    [[ $status -ne 0 ]]
}

# ---- VM guard (simulated /sys and /proc via DSI_GUARD_ROOT) ----------------

guard_root() {
    local r=$BATS_TEST_TMPDIR/g vendor=$1 product=$2
    mkdir -p "$r/sys/class/dmi/id" "$r/proc" "$r/sys/block/vda" "$r/dev"
    echo "$vendor" >"$r/sys/class/dmi/id/sys_vendor"
    echo "$product" >"$r/sys/class/dmi/id/product_name"
    printf 'flags\t\t: fpu vme hypervisor\n' >"$r/proc/cpuinfo"
    echo DSI-DISPOSABLE-TEST >"$r/sys/block/vda/serial"
    : >"$r/dev/vda"
    echo "$r"
}

@test "guard passes on a QEMU guest with the disposable virtio disk" {
    r=$(guard_root QEMU "Standard PC (Q35 + ICH9, 2009)")
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" partman
    [[ $status -eq 0 ]]
}

@test "guard refuses physical hardware (DMI)" {
    r=$(guard_root "Apple Inc." "MacBookPro11,5")
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" early
    [[ $status -eq 1 ]]
    [[ $output == *"not a QEMU/KVM guest"* ]]
}

@test "guard refuses when the CPU reports no hypervisor" {
    r=$(guard_root QEMU "Standard PC (i440FX + PIIX, 1996)")
    printf 'flags\t\t: fpu vme\n' >"$r/proc/cpuinfo"
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" early
    [[ $status -eq 1 ]]
}

@test "guard refuses a virtio disk without the disposable serial" {
    r=$(guard_root QEMU "Standard PC (Q35 + ICH9, 2009)")
    echo SOMETHING-ELSE >"$r/sys/block/vda/serial"
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" partman
    [[ $status -eq 1 ]]
    [[ $output == *"disposable test serial"* ]]
}

@test "guard refuses when any non-removable SATA/NVMe disk is visible" {
    r=$(guard_root QEMU "Standard PC (Q35 + ICH9, 2009)")
    mkdir -p "$r/sys/block/nvme0n1"
    echo 0 >"$r/sys/block/nvme0n1/removable"
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" partman
    [[ $status -eq 1 ]]
    [[ $output == *nvme0n1* ]]
}

@test "guard ignores the removable installer medium" {
    r=$(guard_root QEMU "Standard PC (Q35 + ICH9, 2009)")
    mkdir -p "$r/sys/block/sda"
    echo 1 >"$r/sys/block/sda/removable"
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" partman
    [[ $status -eq 0 ]]
}

@test "guard refuses when /dev/vda is missing" {
    r=$(guard_root QEMU "Standard PC (Q35 + ICH9, 2009)")
    rm "$r/dev/vda"
    DSI_GUARD_ROOT=$r run sh "$D/dsi-vm-test-initrd/dsi-vm-guard.sh" partman
    [[ $status -eq 1 ]]
}

# ---- write-usb refusals (no device is ever written) ------------------------

@test "write-usb refuses vm-test media by name, sidecar and embedded build info" {
    W=$REPO/installer/write-usb.sh
    run "$W" --dry-run "$D/dsi-vm-test.iso" /dev/sdq
    [[ $status -ne 0 && $output == *"VM test medium"* ]]
    cp "$D/dsi-vm-test.iso" "$BATS_TEST_TMPDIR/plain.iso"
    run "$W" --dry-run "$BATS_TEST_TMPDIR/plain.iso" /dev/sdq
    [[ $status -ne 0 && $output == *vm-test-destructive* ]]
}

@test "write-usb refuses when it cannot look inside the image (no xorriso)" {
    W=$REPO/installer/write-usb.sh
    mkdir "$BATS_TEST_TMPDIR/bin"
    ln -s "$(command -v bash)" "$BATS_TEST_TMPDIR/bin/bash" # and nothing else
    cp "$D/dsi-vm-test.iso" "$BATS_TEST_TMPDIR/renamed.iso" # name and sidecar lost
    run env PATH="$BATS_TEST_TMPDIR/bin" "$W" --dry-run "$BATS_TEST_TMPDIR/renamed.iso" /dev/sdq
    [[ $status -ne 0 && $output == *"xorriso is needed"* ]]
}

@test "write-usb refuses partitions, non-disk paths and missing devices" {
    W=$REPO/installer/write-usb.sh
    for dev in /dev/sda1 /dev/nvme0n1p2 /etc/passwd /dev/loop0 /dev/vda; do
        run "$W" --dry-run "$D/dsi.iso" "$dev"
        [[ $status -ne 0 ]]
    done
    run "$W" --dry-run "$D/dsi.iso" /dev/sdq
    [[ $status -ne 0 && $output == *"not a block device"* ]]
}

@test "write-usb has no option that skips the typed confirmation" {
    W=$REPO/installer/write-usb.sh
    run "$W" --yes "$D/dsi.iso" /dev/sdq
    [[ $status -ne 0 && $output == *"unknown option"* ]]
    run "$W" --force "$D/dsi.iso" /dev/sdq
    [[ $status -ne 0 ]]
}
