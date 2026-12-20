#!/usr/bin/env bash
# run-vm-tests.sh — QEMU tier (ADR-014): install Debian 13 from a remastered
# netinst ISO onto a DISPOSABLE virtual disk, boot it, and check first-boot
# provisioning, SSH, the firewall, the remote-session safety net and reboot
# persistence, under BIOS and/or UEFI firmware.
#
# Safety:
#   * The only disks given to QEMU are qcow2 files this script creates in its
#     work directory. No host block device is ever passed to QEMU.
#   * The test medium is built with --mode vm-test-destructive; its guard
#     (installer/d-i/dsi-vm-guard.sh) aborts unless the machine is a QEMU/KVM
#     guest whose virtio disk has the serial DSI_VM_DISK_SERIAL from
#     installer/lib.sh, which this script sets on the disposable disk.
#   * Credentials are generated per run (ed25519 key, random sudo password)
#     in the work directory and deleted at the end unless --keep is given.
#   * Network: QEMU user-mode networking. The guest reaches Debian through
#     tests/virtual-machine/mirror-relay.py on the host's loopback (GET only,
#     deb.debian.org only; APT verifies all signatures). SSH is forwarded
#     from 127.0.0.1 only.
#
# Needs: qemu-system-x86_64, qemu-img, OVMF (UEFI), xorriso, cpio, ssh,
# ssh-keygen, openssl, python3, and an official Debian 13 amd64 netinst ISO.
# Without /dev/kvm the guest is emulated (TCG): expect 1-3 hours per firmware.
set -Eeuo pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd)
export LC_ALL=C
# The disposable-disk serial the installer guard expects (one definition).
VM_DISK_SERIAL=$(sed -n 's/^DSI_VM_DISK_SERIAL=\([A-Za-z0-9-]*\)$/\1/p' "$REPO/installer/lib.sh")
if [[ -z $VM_DISK_SERIAL || ${#VM_DISK_SERIAL} -gt 20 ]]; then
    echo "run-vm-tests: DSI_VM_DISK_SERIAL in installer/lib.sh must be 1-20 characters (virtio-blk limit)" >&2
    exit 2
fi

usage() {
    cat <<EOF
Usage: $0 --iso DEBIAN-13-NETINST.iso [options]
  --iso FILE             official Debian 13 amd64 netinst ISO (required)
  --sha256sums FILE      Debian SHA256SUMS to verify the ISO (recommended)
  --firmware LIST        bios,uefi (default) | bios | uefi
  --profile NAME         hardware profile for the guest (default generic-x86_64)
  --work DIR             work directory (default tests/virtual-machine/work)
  --relay-port N         host port of the mirror relay (default 3142)
  --no-relay             do not start the relay (guest needs its own route to
                         deb.debian.org; INSTALL_HTTP_PROXY left empty)
  --proxy URL            use this APT proxy instead of the relay (e.g. a local
                         apt-cacher-ng at http://10.0.2.2:3142)
  --memory MB            guest memory (default 2048)
  --cpus N               guest CPUs (default 2)
  --install-timeout MIN  installation time limit (default 240)
  --boot-timeout MIN     time limit for boot + first-boot provisioning (default 120)
  --keep                 keep disks, logs and generated credentials
  --check                only check prerequisites
EOF
}

ISO='' SUMS='' FIRMWARES=bios,uefi PROFILE=generic-x86_64 WORK=$REPO/tests/virtual-machine/work
RELAY_PORT=3142 USE_RELAY=1 PROXY='' MEM=2048 CPUS=2 INSTALL_TIMEOUT=240 BOOT_TIMEOUT=120 KEEP=0 CHECK_ONLY=0
while (($# > 0)); do
    case $1 in
        --iso) ISO=${2:?}; shift 2 ;;
        --sha256sums) SUMS=${2:?}; shift 2 ;;
        --firmware) FIRMWARES=${2:?}; shift 2 ;;
        --profile) PROFILE=${2:?}; shift 2 ;;
        --work) WORK=${2:?}; shift 2 ;;
        --relay-port) RELAY_PORT=${2:?}; shift 2 ;;
        --no-relay) USE_RELAY=0; shift ;;
        --proxy) PROXY=${2:?}; USE_RELAY=0; shift 2 ;;
        --memory) MEM=${2:?}; shift 2 ;;
        --cpus) CPUS=${2:?}; shift 2 ;;
        --install-timeout) INSTALL_TIMEOUT=${2:?}; shift 2 ;;
        --boot-timeout) BOOT_TIMEOUT=${2:?}; shift 2 ;;
        --keep) KEEP=1; shift ;;
        --check) CHECK_ONLY=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; echo "unknown option $1" >&2; exit 2 ;;
    esac
done # (one-line cases kept for readability of the option table)

say() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() {
    say "ERROR: $*"
    exit 2
}

# ------------------------------------------------------------- validation --
for n in "$RELAY_PORT" "$MEM" "$CPUS" "$INSTALL_TIMEOUT" "$BOOT_TIMEOUT"; do
    [[ $n =~ ^[1-9][0-9]{0,5}$ ]] || die "numeric option expected, got '$n'"
done
((RELAY_PORT <= 65535)) || die "--relay-port out of range"
[[ $FIRMWARES =~ ^(bios|uefi)(,(bios|uefi))?$ ]] || die "--firmware must be bios, uefi or bios,uefi"
[[ $PROFILE =~ ^[a-z0-9][a-z0-9_-]{0,63}$ && -d $REPO/profiles/$PROFILE ]] || die "unknown profile '$PROFILE'"
[[ -z $PROXY || $PROXY =~ ^http://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?$ ]] || die "--proxy must be http://host[:port]"
case $WORK in
    / | /bin* | /boot* | /dev* | /etc* | /lib* | /proc* | /run* | /sbin* | /sys* | /usr*) die "refusing work directory '$WORK'" ;;
esac

missing=()
for t in qemu-system-x86_64 qemu-img ssh ssh-keygen openssl python3 xorriso cpio timeout; do
    command -v "$t" >/dev/null || missing+=("$t")
done
OVMF_CODE='' OVMF_VARS=''
for d in /usr/share/OVMF /usr/share/ovmf /usr/share/edk2/ovmf /usr/share/qemu; do
    for c in OVMF_CODE_4M.fd OVMF_CODE.fd; do
        [[ -z $OVMF_CODE && -f $d/$c ]] && OVMF_CODE=$d/$c && OVMF_VARS=$d/${c/CODE/VARS}
    done
done
[[ $FIRMWARES != *uefi* || (-f $OVMF_CODE && -f $OVMF_VARS) ]] || missing+=("ovmf")
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    ACCEL=(-accel kvm -cpu host)
    ACCEL_NAME=kvm
else
    ACCEL=(-accel "tcg,thread=multi" -cpu max)
    ACCEL_NAME="tcg (no /dev/kvm: emulated, slow)"
fi
if ((${#missing[@]} > 0)); then
    die "missing prerequisites: ${missing[*]} (Debian: apt-get install qemu-system-x86 qemu-utils ovmf xorriso cpio openssh-client openssl)"
fi
say "prerequisites ok; acceleration: $ACCEL_NAME; OVMF: ${OVMF_CODE:-n/a}"
((CHECK_ONLY == 1)) && exit 0
[[ -n $ISO ]] || {
    usage >&2
    die "--iso is required"
}
[[ -f $ISO ]] || die "ISO '$ISO' not found"

mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
RESULTS=$WORK/results.tsv
: >"$RESULTS"
QEMU_PIDS=() RELAY_PID=''

cleanup() {
    local p
    for p in "${QEMU_PIDS[@]}"; do kill "$p" 2>/dev/null || true; done
    if [[ -n $RELAY_PID ]]; then kill "$RELAY_PID" 2>/dev/null || true; fi
    if ((KEEP == 0)); then
        rm -f "$WORK"/*/disk.qcow2 "$WORK"/*/vars.fd "$WORK/id_ed25519" "$WORK/sudo-password" "$WORK"/dsi-vm-test*.iso
    else
        say "kept (contains test credentials): $WORK"
    fi
}
trap cleanup EXIT

record() { # record FIRMWARE CHECK pass|fail|skip [DETAIL]
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" >>"$RESULTS"
    say "$1: $3: $2${4:+ ($4)}"
}

free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# ------------------------------------------------------- credentials, relay --
rm -f "$WORK/id_ed25519" "$WORK/id_ed25519.pub"
ssh-keygen -q -t ed25519 -N '' -C dsi-vm-test -f "$WORK/id_ed25519"
umask 077
openssl rand -hex 16 >"$WORK/sudo-password"
umask 022
HASH=$(openssl passwd -6 -stdin <"$WORK/sudo-password")

if ((USE_RELAY == 1)); then
    python3 -I "$REPO/tests/virtual-machine/mirror-relay.py" --port "$RELAY_PORT" \
        --cache "$WORK/mirror-cache" --log "$WORK/relay.log" 2>>"$WORK/relay.err" &
    RELAY_PID=$!
    sleep 1
    kill -0 "$RELAY_PID" 2>/dev/null || die "mirror relay did not start (see $WORK/relay.err)"
    PROXY=http://10.0.2.2:$RELAY_PORT
    say "mirror relay on 127.0.0.1:$RELAY_PORT (guest: $PROXY)"
fi

# ------------------------------------------------------------- test medium --
TEST_ISO=$WORK/dsi-vm-test.iso
build=("$REPO/installer/build-iso.sh" --iso "$ISO" --output "$TEST_ISO" --force
    --mode vm-test-destructive --i-understand-this-erases-disks
    --authorized-keys "$WORK/id_ed25519.pub" -p "$PROFILE"
    -s BASE_HOSTNAME=dsi-vm -s BASE_ADMIN_USER=dsitest
    -s "INSTALL_USER_PASSWORD_HASH=$HASH" -s "INSTALL_HTTP_PROXY=$PROXY")
if [[ -n $SUMS ]]; then
    build+=(--sha256sums "$SUMS")
else
    say "WARNING: no --sha256sums given; the input ISO is not verified"
    build+=(--no-verify)
fi
say "building the VM test medium"
"${build[@]}" >"$WORK/build-iso.log" 2>&1 || {
    tail -20 "$WORK/build-iso.log" >&2
    die "build-iso.sh failed (see $WORK/build-iso.log)"
}

# ------------------------------------------------------------------ guest --
qemu_base() { # qemu_base FIRMWARE DIR SSHPORT
    local fw=$1 dir=$2 port=$3
    # shellcheck disable=SC2054  # commas are part of QEMU option values
    Q=(qemu-system-x86_64 -machine q35 -m "$MEM" -smp "$CPUS" "${ACCEL[@]}"
        -display none -serial "file:$dir/serial-$STAGE.log"
        -monitor "unix:$dir/monitor-$STAGE.sock,server=on,wait=off"
        -drive "file=$dir/disk.qcow2,format=qcow2,if=none,id=hd0,cache=unsafe"
        -device "virtio-blk-pci,drive=hd0,serial=$VM_DISK_SERIAL,bootindex=2"
        -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22"
        -device virtio-net-pci,netdev=n0 -device virtio-rng-pci)
    if [[ $fw == uefi ]]; then
        Q+=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
            -drive "if=pflash,format=raw,file=$dir/vars.fd")
    fi
}

# monitor SOCKET COMMAND — send one command to a QEMU human monitor socket.
monitor() {
    python3 -I - "$1" "$2" <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.settimeout(10)
s.connect(sys.argv[1])
time.sleep(0.3)
s.sendall(sys.argv[2].encode() + b"\n")
time.sleep(1.5)
s.close()
PY
}

# installer_progress SERIAL_LOG -> amount of installer output, ignoring
# escape sequences and the status line that d-i's screen session redraws
# every minute (its clock would otherwise look like progress).
installer_progress() {
    sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\x1b[()][0B]//g' "$1" | tr -d '\r' |
        sed -E 's/\[[^][]*\(1\*installer\)[^]]*\]\[[^]]*[0-9]{1,2}:[0-9]{2} *\]//g' | wc -c
}

# installer_waiting SERIAL_LOG -> 0 if the installer shows a newt dialog and
# has printed nothing else for 5 minutes. State between calls: _IW_SIZE and
# _IW_SINCE (reset by run_until).
_IW_SIZE=-1 _IW_SINCE=0
installer_waiting() {
    local f=$1 size
    [[ -f $f ]] || return 1
    size=$(installer_progress "$f")
    if [[ $size != "$_IW_SIZE" ]]; then
        _IW_SIZE=$size _IW_SINCE=$SECONDS
        return 1
    fi
    ((SECONDS - _IW_SINCE >= 300)) && tail -c 8000 "$f" | grep -q '<Tab> moves'
}

# dialog_title SERIAL_LOG -> the last "[!!] Title" / "[!] Title" line.
dialog_title() {
    tail -c 20000 "$1" | sed 's/\x1b\[[0-9;]*[A-Za-z]/\n/g; s/\x1b[()][0B]//g' |
        grep -o '\[!!*\] [^|]*' | tail -n1 | sed 's/[[:space:]]*$//'
}

# run_until SECONDS SOCKET SCREENSHOT QEMU... — run QEMU in the foreground of
# this script until it exits; at the deadline save a screenshot (the guest's
# VGA screen often shows why a stage hangs) and stop it. Exit 124 on timeout.
run_until() {
    local limit=$1 sock=$2 shot=$3 pid end
    shift 3
    "$@" &
    pid=$!
    QEMU_PIDS+=("$pid")
    end=$((SECONDS + limit))
    _IW_SIZE=-1 _IW_SINCE=$SECONDS
    while kill -0 "$pid" 2>/dev/null; do
        # An unattended install that shows a dialog and stays on it is
        # waiting for an answer the preseed did not give: stop early.
        if [[ -n ${WATCH_DIALOG:-} ]] && installer_waiting "$WATCH_DIALOG"; then
            DIALOG_TITLE=$(dialog_title "$WATCH_DIALOG")
            monitor "$sock" quit 2>/dev/null || kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            say "installer is waiting for input: $DIALOG_TITLE"
            return 125
        fi
        if ((SECONDS >= end)); then
            monitor "$sock" "screendump $shot -f png" 2>/dev/null || true
            monitor "$sock" quit 2>/dev/null || kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            say "timeout; screenshot: $shot"
            return 124
        fi
        sleep 5
    done
    wait "$pid"
}

SSH_OPTS=()
# Arguments form the remote command line (expanded on the client on purpose).
# shellcheck disable=SC2029
vssh() { ssh "${SSH_OPTS[@]}" dsitest@127.0.0.1 "$@"; }
vsudo() { # vsudo 'SHELL COMMAND' — run as root in the guest (password on stdin)
    vssh "sudo -S -p '' sh -c $(printf '%q' "$*")" <"$WORK/sudo-password"
}

wait_ssh() { # wait_ssh MINUTES
    local end=$((SECONDS + $1 * 60))
    while ((SECONDS < end)); do
        vssh true 2>/dev/null </dev/null && return 0
        sleep 10
    done
    return 1
}

wait_ssh_down() {
    local end=$((SECONDS + 300))
    while ((SECONDS < end)); do
        vssh true 2>/dev/null </dev/null || return 0
        sleep 3
    done
    return 1
}

wait_firstboot() { # wait_firstboot MINUTES
    local end=$((SECONDS + $1 * 60))
    while ((SECONDS < end)); do
        vsudo test -e /var/lib/dsi/firstboot.done 2>/dev/null && return 0
        sleep 20
    done
    return 1
}

check() { # check FIRMWARE NAME CMD...
    local fw=$1 name=$2
    shift 2
    if "$@" >>"$WORK/$fw/checks.log" 2>&1; then record "$fw" "$name" pass; else record "$fw" "$name" fail; fi
}

guest_checks() { # guest_checks FIRMWARE
    local fw=$1 out
    check "$fw" "admin key login over SSH" vssh true
    if [[ $fw == uefi ]]; then
        check "$fw" "booted with UEFI firmware" vssh test -d /sys/firmware/efi
    else
        check "$fw" "booted with BIOS firmware" vssh test ! -d /sys/firmware/efi
    fi
    check "$fw" "Debian 13 installed" vssh "grep -qx 'VERSION_ID=\"13\"' /etc/os-release"
    check "$fw" "root file system on the disposable virtio disk" vssh "findmnt -no SOURCE / | grep -q '^/dev/vda'"
    check "$fw" "sudo with the generated password" vsudo true
    if wait_firstboot "$BOOT_TIMEOUT"; then
        out=$(vsudo cat /var/lib/dsi/firstboot.done 2>&1 || true)
        if [[ $out == success* ]]; then record "$fw" "first-boot provisioning succeeded" pass "$out"; else
            record "$fw" "first-boot provisioning succeeded" fail "$out"
            vsudo journalctl -u dsi-firstboot --no-pager >"$WORK/$fw/firstboot-journal.log" 2>&1 || true
        fi
    else
        record "$fw" "first-boot provisioning finished" fail "timeout after ${BOOT_TIMEOUT} min"
    fi
    vsudo journalctl -u dsi-firstboot --no-pager >"$WORK/$fw/firstboot-journal.log" 2>&1 || true
    out=$(vssh 'timeout 600 systemctl is-system-running --wait' 2>&1 || true)
    if [[ $out == running ]]; then record "$fw" "systemd reports running" pass; else
        record "$fw" "systemd reports running" fail "$out: $(vssh 'systemctl --failed --no-legend --plain' 2>&1 | tr '\n' ' ')"
    fi
    check "$fw" "dsi verify passes" vsudo dsi verify
    check "$fw" "sshd: password authentication off" vsudo "sshd -T | grep -qx 'passwordauthentication no'"
    check "$fw" "sshd: root login off" vsudo "sshd -T | grep -qx 'permitrootlogin no'"
    out=$(ssh "${SSH_OPTS[@]}" -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive \
        dsitest@127.0.0.1 true 2>&1 </dev/null || true)
    if [[ $out == *"Permission denied (publickey)"* ]]; then record "$fw" "server offers public key authentication only" pass; else
        record "$fw" "server offers public key authentication only" fail "$out"
    fi
    check "$fw" "firewall table inet dsi_filter loaded" vsudo "nft list table inet dsi_filter | grep -q 'tcp dport 22'"
    check "$fw" "firewall input policy drop" vsudo "nft list chain inet dsi_filter input | grep -q 'policy drop'"
    check "$fw" "Tailscale not joined (not installed or not up)" vssh '! command -v tailscale >/dev/null || ! tailscale status >/dev/null 2>&1'
    # sudo journals this very command line, which contains the pattern: skip sudo's lines.
    check "$fw" "no stress test running or logged" vsudo "! pgrep -x stress-ng && [ -z \"\$(ls -A /var/lib/dsi/thermal 2>/dev/null)\" ] && ! journalctl -b --no-pager | grep -v ' sudo\\[' | grep -q 'stress-ng:'"
    check "$fw" "DSI logs written" vsudo "ls /var/log/dsi/ | grep -q '^dsi-.*\\.log$'"
}

safety_net_checks() { # safety_net_checks FIRMWARE — the real systemd-run path
    local fw=$1 out
    out=$(vsudo dsi --yes apply 2>&1 || echo "rc=$?")
    printf '%s\n' "$out" >"$WORK/$fw/reapply.log"
    if [[ $out != *"rc="* && $out != *"(changed)"* ]]; then record "$fw" "re-apply over SSH changes nothing" pass; else
        record "$fw" "re-apply over SSH changes nothing" fail "see $fw/reapply.log"
    fi
    out=$(vsudo dsi --yes -s FIREWALL_ALLOW_TCP_PORTS=8080 -s FIREWALL_CONFIRM_TIMEOUT=30 apply firewall 2>&1 || true)
    printf '%s\n' "$out" >"$WORK/$fw/revert.log"
    if [[ $out == *"reverted automatically in 30s"* ]]; then record "$fw" "remote firewall change arms the revert (sudo over SSH)" pass; else
        record "$fw" "remote firewall change arms the revert (sudo over SSH)" fail "see $fw/revert.log"
    fi
    check "$fw" "changed firewall active" vsudo "nft list table inet dsi_filter | grep -q 8080"
    check "$fw" "revert timer scheduled with systemd-run" vsudo "systemctl list-timers --all --no-legend | grep -q dsi-revert"
    sleep 60
    check "$fw" "unconfirmed change reverted after the timeout" vsudo "! nft list table inet dsi_filter | grep -q 8080"
    check "$fw" "SSH still reachable after the revert" vssh true
    vsudo dsi --yes -s FIREWALL_ALLOW_TCP_PORTS=8080 -s FIREWALL_CONFIRM_TIMEOUT=30 apply firewall >/dev/null 2>&1 || true
    check "$fw" "dsi confirm from a new SSH connection" vsudo dsi confirm
    sleep 60
    check "$fw" "confirmed change kept" vsudo "nft list table inet dsi_filter | grep -q 8080"
    vsudo dsi --yes apply firewall >/dev/null 2>&1 || true
    vsudo dsi confirm >/dev/null 2>&1 || true
    check "$fw" "configured firewall restored" vsudo "! nft list table inet dsi_filter | grep -q 8080"
}

reboot_checks() { # reboot_checks FIRMWARE
    local fw=$1 boot1 boot2
    boot1=$(vssh cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)
    vsudo systemctl reboot >/dev/null 2>&1 || true
    wait_ssh_down || true
    if ! wait_ssh 30; then
        record "$fw" "SSH back after reboot" fail "timeout"
        return 1
    fi
    boot2=$(vssh cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)
    if [[ -n $boot2 && $boot1 != "$boot2" ]]; then record "$fw" "SSH back after reboot" pass; else
        record "$fw" "SSH back after reboot" fail "boot id unchanged"
    fi
    check "$fw" "firewall loaded at boot" vsudo "nft list table inet dsi_filter | grep -q 'tcp dport 22'"
    check "$fw" "first-boot provisioning not repeated" \
        vssh "test \"\$(systemctl show dsi-firstboot.service -p ConditionResult --value)\" = no"
    check "$fw" "dsi verify passes after reboot" vsudo dsi verify
    check "$fw" "headless lid policy persisted" vsudo "systemd-analyze cat-config systemd/logind.conf | grep -q '^HandleLidSwitch=ignore'"
    check "$fw" "systemd reports running after reboot" vssh "test \"\$(timeout 600 systemctl is-system-running --wait)\" = running"
}

run_firmware() { # run_firmware FIRMWARE
    local fw=$1 dir=$WORK/$1 port rc
    rm -rf "$dir"
    mkdir -p "$dir"
    port=$(free_port)
    SSH_OPTS=(-i "$WORK/id_ed25519" -p "$port" -o BatchMode=yes -o ConnectTimeout=10
        -o ServerAliveInterval=15 -o StrictHostKeyChecking=accept-new
        -o "UserKnownHostsFile=$dir/known_hosts" -o LogLevel=ERROR)
    qemu-img create -q -f qcow2 "$dir/disk.qcow2" 16G
    [[ $fw == uefi ]] && cp "$OVMF_VARS" "$dir/vars.fd"

    STAGE=install
    qemu_base "$fw" "$dir" "$port"
    Q+=(-drive "file=$TEST_ISO,media=cdrom,if=none,id=cd0,readonly=on"
        -device "ide-cd,drive=cd0,bus=ide.0,bootindex=1" -no-reboot)
    say "$fw: installing (limit ${INSTALL_TIMEOUT} min; serial log $dir/serial-install.log)"
    rc=0 DIALOG_TITLE=''
    WATCH_DIALOG=$dir/serial-install.log run_until "$((INSTALL_TIMEOUT * 60))" "$dir/monitor-install.sock" \
        "$dir/screen-install-timeout.png" "${Q[@]}" || rc=$?
    if ((rc == 125)); then
        record "$fw" "unattended installation finished" fail "installer asked: ${DIALOG_TITLE:-unknown question} (preseed gap)"
        return 1
    fi
    # Refusals are echoed to the console (ttyS0); "checks passed" lines go to
    # the installer's syslog, checked after boot.
    if grep 'DSI VM GUARD:' "$dir/serial-install.log" | grep -vq 'checks passed'; then
        record "$fw" "VM guard allowed the disposable disk" fail "$(grep 'DSI VM GUARD' "$dir/serial-install.log" | tail -n2 | tr '\n' ' ')"
        return 1
    fi
    if ((rc != 0)); then
        record "$fw" "unattended installation finished" fail "qemu exit $rc (124 = timeout)"
        return 1
    fi
    record "$fw" "unattended installation finished" pass

    STAGE=boot
    qemu_base "$fw" "$dir" "$port"
    "${Q[@]}" &
    QEMU_PIDS+=("$!")
    say "$fw: booting the installed system (SSH on 127.0.0.1:$port)"
    if ! wait_ssh "$BOOT_TIMEOUT"; then
        monitor "$dir/monitor-boot.sock" "screendump $dir/screen-boot-timeout.png -f png" 2>/dev/null || true
        record "$fw" "installed system reachable over SSH" fail "timeout; see $dir/serial-boot.log, $dir/screen-boot-timeout.png"
        return 1
    fi
    record "$fw" "installed system reachable over SSH" pass
    check "$fw" "VM guard ran before the installer (early stage)" \
        vsudo "grep -q 'DSI VM GUARD: early checks passed' /var/log/installer/syslog"
    check "$fw" "VM guard ran before partitioning (partman stage)" \
        vsudo "grep -q 'DSI VM GUARD: partman checks passed' /var/log/installer/syslog"
    vsudo cat /var/log/installer/syslog >"$dir/installer-syslog.log" 2>/dev/null || true
    guest_checks "$fw"
    safety_net_checks "$fw"
    reboot_checks "$fw" || true
    vsudo journalctl -b -1 --no-pager >"$dir/journal-previous-boot.log" 2>&1 || true
    vsudo systemctl poweroff >/dev/null 2>&1 || true
    local p=${QEMU_PIDS[-1]} i
    for ((i = 0; i < 120; i++)); do
        kill -0 "$p" 2>/dev/null || break
        sleep 2
    done
    kill "$p" 2>/dev/null || true
}

IFS=, read -r -a fws <<<"$FIRMWARES"
for fw in "${fws[@]}"; do
    run_firmware "$fw" || say "$fw: stopped after a failed stage"
done

pass=$(grep -c $'\tpass\t' "$RESULTS" || true)
fail=$(grep -c $'\tfail\t' "$RESULTS" || true)
say "results: $pass passed, $fail failed ($RESULTS)"
((fail == 0 && pass > 0))
