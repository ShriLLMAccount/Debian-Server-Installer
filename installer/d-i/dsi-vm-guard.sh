#!/bin/sh
# dsi-vm-guard.sh — runs INSIDE the Debian installer (busybox sh), only in
# media built with --mode vm-test-destructive. It aborts the installation
# unless the machine is a QEMU/KVM guest and, before partitioning, the target
# disk is a virtio disk carrying the disposable serial set by the test harness.
#
#   early    (preseed/early_command)  hypervisor check
#   partman  (partman/early_command)  hypervisor + /dev/vda serial check
#
# A failing early_command makes the installer stop with an error, so the
# partitioning confirmations preseeded for VM tests are never reached.

SERIAL_WANTED="@DSI_VM_DISK_SERIAL@"
stage=${1:-early}
# Test hook only: prefix for /sys, /proc and /dev (empty inside the installer).
R=${DSI_GUARD_ROOT:-}

fail() {
	echo "DSI VM GUARD: $*" >&2
	logger -t dsi-vm-guard "REFUSING: $*" 2>/dev/null || true
	# Make the reason visible on the console as well.
	echo "DSI VM GUARD: $*" >/dev/console 2>/dev/null || true
	exit 1
}

read1() { [ -r "$R$1" ] && head -n1 "$R$1" 2>/dev/null; }

vendor=$(read1 /sys/class/dmi/id/sys_vendor)
product=$(read1 /sys/class/dmi/id/product_name)
case "$vendor:$product" in
QEMU:* | *:Standard\ PC* | *:KVM*) ;;
*) fail "not a QEMU/KVM guest (vendor='$vendor' product='$product'); this medium erases disks and is for VM tests only" ;;
esac
if ! grep -qw hypervisor "$R/proc/cpuinfo" 2>/dev/null; then
	fail "CPU does not report a hypervisor"
fi

if [ "$stage" = partman ]; then
	if [ -z "$R" ]; then
		[ -b /dev/vda ] || fail "/dev/vda (virtio disk) not present"
	else
		[ -e "$R/dev/vda" ] || fail "/dev/vda (virtio disk) not present"
	fi
	serial=$(read1 /sys/block/vda/serial)
	[ "$serial" = "$SERIAL_WANTED" ] || fail "/dev/vda serial '$serial' is not the disposable test serial"
	# Refuse if any non-virtio whole disk exists: a physical disk must never be in reach.
	for dev in "$R"/sys/block/sd* "$R"/sys/block/nvme* "$R"/sys/block/hd* "$R"/sys/block/mmcblk*; do
		[ -e "$dev" ] || continue
		name=${dev##*/}
		case "$name" in *boot* | *rpmb*) continue ;; esac
		removable=$(read1 "/sys/block/$name/removable")
		# The installer medium itself may appear as a removable or CD device.
		[ "$removable" = 1 ] && continue
		fail "non-virtio disk /dev/$name present; refusing to continue"
	done
fi
echo "DSI VM GUARD: $stage checks passed (vendor='$vendor')" >&2
exit 0
