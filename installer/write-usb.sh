#!/usr/bin/env bash
# write-usb.sh IMAGE DEVICE — write a DSI installation ISO to a USB stick.
#
# This erases DEVICE. It refuses unless DEVICE is an unmounted, removable/USB
# whole disk that is not the running system's disk and is large enough, the
# image is not a VM-test medium, and the operator types the device name to
# confirm on an interactive terminal. There is deliberately no --yes option.
#
#   --dry-run               run every check, print the plan, write nothing
#   --allow-non-removable   accept a non-removable disk (e.g. some SD readers);
#                           the typed confirmation is still required
set -Eeuo pipefail
export LC_ALL=C

die() {
    printf 'write-usb: ERROR: %s\n' "$*" >&2
    exit 1
}
info() { printf 'write-usb: %s\n' "$*" >&2; }

DRY=0 ALLOW_NONREMOVABLE=0 args=()
while (($# > 0)); do
    case $1 in
        --dry-run) DRY=1 ;;
        --allow-non-removable) ALLOW_NONREMOVABLE=1 ;;
        -h | --help)
            sed -n '2,13p' "$0"
            exit 0
            ;;
        -*) die "unknown option $1" ;;
        *) args+=("$1") ;;
    esac
    shift
done
((${#args[@]} == 2)) || die "usage: $0 [--dry-run] [--allow-non-removable] IMAGE DEVICE"
img=${args[0]} dev_arg=${args[1]}

[[ -f $img && -r $img ]] || die "image '$img' is not a readable regular file"
case ${img##*/} in *vm-test*) die "'$img' is a VM test medium (erases disks without asking); refusing" ;; esac
if [[ -r $img.BUILD-INFO ]] && grep -q '^mode=vm-test-destructive$' "$img.BUILD-INFO"; then
    die "'$img' was built in vm-test-destructive mode; refusing"
fi
# The name and the sidecar can be lost when an image is copied or renamed;
# the BUILD-INFO inside the image cannot, so this check is never skipped.
command -v xorriso >/dev/null 2>&1 ||
    die "xorriso is needed to check the build info inside '$img' (apt install xorriso)"
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
if xorriso -osirrox on -indev "$img" -extract /dsi/BUILD-INFO "$tmp" >/dev/null 2>&1; then
    grep -q '^mode=vm-test-destructive$' "$tmp" && die "'$img' contains a vm-test-destructive build; refusing"
else
    info "warning: $img has no /dsi/BUILD-INFO (not built by build-iso.sh?)"
fi

case $dev_arg in
    /dev/sd[a-z] | /dev/sd[a-z][a-z] | /dev/nvme[0-9]*n[0-9]* | /dev/mmcblk[0-9]* | /dev/disk/by-id/* | /dev/disk/by-path/*) ;;
    *) die "'$dev_arg' is not a whole-disk device path (/dev/sdX, /dev/disk/by-id/usb-...)" ;;
esac
[[ $dev_arg != *-part[0-9]* && ! $dev_arg =~ ^/dev/sd[a-z]+[0-9]+$ && ! $dev_arg =~ p[0-9]+$ ]] ||
    die "'$dev_arg' is a partition; give the whole disk"
dev=$(readlink -f -- "$dev_arg")
[[ -b $dev ]] || die "$dev is not a block device"
name=${dev##*/}
[[ $(lsblk -dno TYPE "$dev" 2>/dev/null) == disk ]] || die "$dev is not a whole disk"

# Never the disk holding the running system, and nothing mounted or swapped.
for mp in / /boot /boot/efi /usr /var /home; do
    src=$(findmnt -no SOURCE "$mp" 2>/dev/null || true)
    src=${src%%\[*} # btrfs: /dev/sda2[/@root]
    [[ $src == /dev/* ]] || continue
    parent=$(lsblk -no PKNAME "$src" 2>/dev/null | head -n1 || true)
    if [[ ${src##*/} == "$name" || $parent == "$name" ]] || lsblk -nro NAME "$dev" | grep -qxF "${src##*/}"; then
        die "$dev holds the running system ($mp); refusing"
    fi
done
if lsblk -nro MOUNTPOINT "$dev" | grep -q .; then
    die "$dev (or one of its partitions) is mounted; unmount it first"
fi
while read -r swapdev _; do
    [[ $swapdev == /dev/* ]] || continue
    lsblk -nro NAME "$dev" | grep -qxF "${swapdev##*/}" && die "$dev has an active swap partition"
done </proc/swaps

removable=$(cat "/sys/block/$name/removable" 2>/dev/null || echo 0)
tran=$(lsblk -dno TRAN "$dev" 2>/dev/null || true)
if [[ $removable != 1 && $tran != usb && $ALLOW_NONREMOVABLE != 1 ]]; then
    die "$dev is neither removable nor USB (transport '${tran:-?}'); refusing (see --allow-non-removable)"
fi
img_size=$(stat -c %s "$img")
dev_size=$(blockdev --getsize64 "$dev")
((dev_size >= img_size)) || die "$dev ($dev_size bytes) is smaller than the image ($img_size bytes)"

lsblk -o NAME,SIZE,MODEL,SERIAL,TRAN,RM,MOUNTPOINT "$dev" >&2
info "image: $img ($img_size bytes)"
if [[ -r $img.BUILD-INFO ]]; then sed 's/^/write-usb:   /' "$img.BUILD-INFO" >&2; fi
if ((DRY)); then
    info "dry run: all checks passed; would write $img to $dev (ALL DATA ON $dev WOULD BE ERASED)"
    exit 0
fi
[[ $EUID == 0 ]] || die "must run as root to write $dev"
[[ -t 0 ]] || die "confirmation needs an interactive terminal; refusing"
printf '\nALL DATA ON %s (%s) WILL BE ERASED.\nType the device name "%s" to continue: ' \
    "$dev" "$(lsblk -dno MODEL "$dev" 2>/dev/null | xargs)" "$name" >&2
read -r answer
[[ $answer == "$name" ]] || die "confirmation did not match; nothing written"

info "writing..."
dd if="$img" of="$dev" bs=4M conv=fsync oflag=direct status=progress
sync
info "verifying..."
if cmp -n "$img_size" -- "$img" "$dev"; then
    info "done: $dev verified against $img"
else
    die "verification FAILED: $dev does not match $img"
fi
