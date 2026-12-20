#!/usr/bin/env python3
"""Generate simulated /sys and /proc trees for hardware-detection tests.

These fixtures model the interfaces described in
docs/research/hardware-interfaces.md. They are simulations: values were
chosen to be realistic for each machine, but they were NOT captured from the
physical hardware. Correct them from real `dsi detect --json` output and
sysfs listings when available (docs/HARDWARE_VALIDATION_REQUIRED.md).

Usage:
    sysfs_fixtures.py MACHINE DEST_DIR
    sysfs_fixtures.py --list
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

LOCKDOWN_NONE = "[none] integrity confidentiality"


def _cpuinfo(vendor: str, model: str, count: int, flags: str) -> str:
    blocks = []
    for i in range(count):
        blocks.append(f"processor\t: {i}\nvendor_id\t: {vendor}\nmodel name\t: {model}\n" f"flags\t\t: {flags}\n")
    return "\n".join(blocks) + "\n"


MEMINFO = (
    "MemTotal:       16303512 kB\nMemFree:        14000000 kB\n"
    "MemAvailable:   15000000 kB\nBuffers:          100000 kB\n"
    "Cached:          800000 kB\nSwapTotal:       8000000 kB\n"
    "SwapFree:        7900000 kB\n"
)


def _rapl(files: dict, domains: list[tuple[str, str, int]]) -> None:
    for dirname, name, max_range in domains:
        base = f"sys/class/powercap/{dirname}"
        files[f"{base}/name"] = name
        files[f"{base}/energy_uj"] = "123456789"
        files[f"{base}/max_energy_range_uj"] = str(max_range)


def _pci(
    files: dict,
    links: dict,
    slot: str,
    vendor: str,
    device: str,
    cls: str,
    driver: str | None = None,
    boot_vga: str | None = None,
    runtime: str = "active",
) -> None:
    base = f"sys/bus/pci/devices/{slot}"
    files[f"{base}/vendor"] = vendor
    files[f"{base}/device"] = device
    files[f"{base}/class"] = cls
    files[f"{base}/power/runtime_status"] = runtime
    files[f"{base}/power/control"] = "auto" if runtime == "suspended" else "on"
    if boot_vga is not None:
        files[f"{base}/boot_vga"] = boot_vga
    if driver:
        files[f"sys/bus/pci/drivers/{driver}/.keep"] = ""
        links[f"{base}/driver"] = f"../../drivers/{driver}"


def _battery(
    files: dict, name: str, capacity: int, status: str, thresholds: bool = False, temp_decidegc: int | None = None
) -> None:
    base = f"sys/class/power_supply/{name}"
    files[f"{base}/type"] = "Battery"
    files[f"{base}/present"] = "1"
    files[f"{base}/capacity"] = str(capacity)
    files[f"{base}/status"] = status
    if thresholds:
        files[f"{base}/charge_control_end_threshold"] = "100"
        files[f"{base}/charge_control_start_threshold"] = "0"
    if temp_decidegc is not None:
        files[f"{base}/temp"] = str(temp_decidegc)


def _ac(files: dict, name: str, online: int = 1) -> None:
    files[f"sys/class/power_supply/{name}/type"] = "Mains"
    files[f"sys/class/power_supply/{name}/online"] = str(online)


def _common(files: dict, vendor: str, product: str, chassis: str, efi: bool) -> None:
    dmi = "sys/class/dmi/id"
    files[f"{dmi}/sys_vendor"] = vendor
    files[f"{dmi}/product_name"] = product
    files[f"{dmi}/product_version"] = "1.0"
    files[f"{dmi}/board_name"] = "fixture-board"
    files[f"{dmi}/bios_version"] = "fixture-bios"
    files[f"{dmi}/chassis_type"] = chassis
    files["sys/kernel/security/lockdown"] = LOCKDOWN_NONE
    files["proc/meminfo"] = MEMINFO
    files["proc/uptime"] = "123456.78 400000.00"
    if efi:
        files["sys/firmware/efi/.keep"] = ""


def macbookpro11_5() -> tuple[dict, dict]:
    f: dict = {}
    links: dict = {}
    _common(f, "Apple Inc.", "MacBookPro11,5", "10", efi=True)
    f["sys/class/dmi/id/board_name"] = "Mac-06F11F11946D27C5"
    f["proc/cpuinfo"] = _cpuinfo(
        "GenuineIntel",
        "Intel(R) Core(TM) i7-4870HQ CPU @ 2.50GHz",
        8,
        "fpu vme msr pae constant_tsc est tm2 ssse3 sse4_1 sse4_2 aes avx avx2 rapl",
    )
    cpu = "sys/devices/system/cpu"
    f[f"{cpu}/cpu0/cpufreq/scaling_driver"] = "intel_pstate"
    f[f"{cpu}/cpu0/cpufreq/scaling_governor"] = "powersave"
    f[f"{cpu}/cpu0/cpufreq/scaling_available_governors"] = "performance powersave"
    f[f"{cpu}/intel_pstate/no_turbo"] = "0"
    f[f"{cpu}/intel_pstate/status"] = "active"
    _rapl(
        f,
        [
            ("intel-rapl:0", "package-0", 262143328850),
            ("intel-rapl:0:0", "core", 262143328850),
            ("intel-rapl:0:1", "uncore", 262143328850),
        ],
    )
    hw = "sys/class/hwmon"
    f[f"{hw}/hwmon0/name"] = "acpitz"
    f[f"{hw}/hwmon0/temp1_input"] = "47000"
    f[f"{hw}/hwmon1/name"] = "coretemp"
    f[f"{hw}/hwmon1/temp1_label"] = "Package id 0"
    f[f"{hw}/hwmon1/temp1_input"] = "48000"
    f[f"{hw}/hwmon1/temp1_crit"] = "100000"  # TjMax of the i7-4870HQ
    for i in range(4):
        f[f"{hw}/hwmon1/temp{i + 2}_label"] = f"Core {i}"
        f[f"{hw}/hwmon1/temp{i + 2}_input"] = str(45000 + i * 1000)
    # applesmc uses the legacy hwmon API: attributes live under device/.
    smc = "sys/devices/platform/applesmc.768"
    f[f"{smc}/name"] = "applesmc"
    fans = [(1, "Left side  ", 2000, 6156), (2, "Right side ", 2000, 5700)]
    for idx, label, fmin, fmax in fans:
        f[f"{smc}/fan{idx}_label"] = label
        f[f"{smc}/fan{idx}_input"] = str(fmin + 4)
        f[f"{smc}/fan{idx}_min"] = str(fmin)
        f[f"{smc}/fan{idx}_max"] = str(fmax)
        f[f"{smc}/fan{idx}_output"] = str(fmin)
        f[f"{smc}/fan{idx}_manual"] = "0"
    temps = [("TB0T", 30000), ("TB1T", 29000), ("TB2T", 28000), ("TC0P", 50000), ("TG0D", 48000)]
    for i, (label, val) in enumerate(temps, start=1):
        f[f"{smc}/temp{i}_label"] = label
        f[f"{smc}/temp{i}_input"] = str(val)
    f[f"{smc}/key_count"] = "5"
    links[f"{hw}/hwmon2/device"] = "../../../devices/platform/applesmc.768"
    f[f"{hw}/hwmon3/name"] = "radeon"
    f[f"{hw}/hwmon3/temp1_input"] = "52000"
    _ac(f, "ADP1", 1)
    _battery(f, "BAT0", 87, "Charging")
    _pci(f, links, "0000:00:02.0", "0x8086", "0x0d26", "0x030000", "i915", boot_vga="0")
    _pci(f, links, "0000:01:00.0", "0x1002", "0x6821", "0x030000", "radeon", boot_vga="1")
    _pci(f, links, "0000:04:00.0", "0x14e4", "0x43ba", "0x028000", "brcmfmac")
    drm = "sys/class/drm"
    f[f"{drm}/card0-eDP-1/status"] = "connected"
    f[f"{drm}/card1-DP-1/status"] = "disconnected"
    f[f"{drm}/card1-HDMI-A-1/status"] = "disconnected"
    f["sys/kernel/debug/vgaswitcheroo/switch"] = "0:IGD: :Off:0000:00:02.0\n1:DIS:+:Pwr:0000:01:00.0"
    return f, links


def hp_8440p() -> tuple[dict, dict]:
    f: dict = {}
    links: dict = {}
    _common(f, "Hewlett-Packard", "HP EliteBook 8440p", "10", efi=False)
    f["proc/cpuinfo"] = _cpuinfo(
        "GenuineIntel",
        "Intel(R) Core(TM) i5 CPU       M 540  @ 2.53GHz",
        4,
        "fpu vme msr pae constant_tsc est tm2 ssse3 sse4_1 sse4_2 aes ida",
    )
    cpu = "sys/devices/system/cpu"
    f[f"{cpu}/cpu0/cpufreq/scaling_driver"] = "acpi-cpufreq"
    f[f"{cpu}/cpu0/cpufreq/scaling_governor"] = "schedutil"
    f[f"{cpu}/cpu0/cpufreq/scaling_available_governors"] = (
        "conservative ondemand userspace powersave performance schedutil"
    )
    f[f"{cpu}/cpufreq/boost"] = "1"
    hw = "sys/class/hwmon"
    f[f"{hw}/hwmon0/name"] = "acpitz"
    f[f"{hw}/hwmon0/temp1_input"] = "50000"
    # Arrandale coretemp: per-core sensors only, no package sensor.
    f[f"{hw}/hwmon1/name"] = "coretemp"
    f[f"{hw}/hwmon1/temp2_label"] = "Core 0"
    f[f"{hw}/hwmon1/temp2_input"] = "52000"
    f[f"{hw}/hwmon1/temp2_crit"] = "105000"  # Arrandale TjMax
    f[f"{hw}/hwmon1/temp3_label"] = "Core 2"
    f[f"{hw}/hwmon1/temp3_input"] = "54000"
    _ac(f, "AC", 1)
    _battery(f, "BAT0", 95, "Full")
    _pci(f, links, "0000:00:02.0", "0x8086", "0x0046", "0x030000", "i915", boot_vga="1")
    _pci(f, links, "0000:00:19.0", "0x8086", "0x10ea", "0x020000", "e1000e")
    _pci(f, links, "0000:44:00.0", "0x8086", "0x4239", "0x028000", "iwlwifi")
    drm = "sys/class/drm"
    f[f"{drm}/card0-LVDS-1/status"] = "connected"
    f[f"{drm}/card0-VGA-1/status"] = "disconnected"
    f[f"{drm}/card0-DP-1/status"] = "disconnected"
    return f, links


def acer_aspire_v7() -> tuple[dict, dict]:
    f: dict = {}
    links: dict = {}
    _common(f, "Acer", "Aspire V7-482PG", "10", efi=True)
    f["proc/cpuinfo"] = _cpuinfo(
        "GenuineIntel",
        "Intel(R) Core(TM) i5-4200U CPU @ 1.60GHz",
        4,
        "fpu vme msr pae constant_tsc est tm2 ssse3 sse4_1 sse4_2 aes avx avx2 rapl",
    )
    cpu = "sys/devices/system/cpu"
    f[f"{cpu}/cpu0/cpufreq/scaling_driver"] = "intel_pstate"
    f[f"{cpu}/cpu0/cpufreq/scaling_governor"] = "powersave"
    f[f"{cpu}/cpu0/cpufreq/scaling_available_governors"] = "performance powersave"
    f[f"{cpu}/intel_pstate/no_turbo"] = "0"
    _rapl(
        f,
        [
            ("intel-rapl:0", "package-0", 262143328850),
            ("intel-rapl:0:0", "core", 262143328850),
            ("intel-rapl:0:1", "uncore", 262143328850),
        ],
    )
    hw = "sys/class/hwmon"
    f[f"{hw}/hwmon0/name"] = "acpitz"
    f[f"{hw}/hwmon0/temp1_input"] = "45000"
    f[f"{hw}/hwmon1/name"] = "coretemp"
    f[f"{hw}/hwmon1/temp1_label"] = "Package id 0"
    f[f"{hw}/hwmon1/temp1_input"] = "46000"
    f[f"{hw}/hwmon1/temp2_label"] = "Core 0"
    f[f"{hw}/hwmon1/temp2_input"] = "45000"
    f[f"{hw}/hwmon1/temp3_label"] = "Core 1"
    f[f"{hw}/hwmon1/temp3_input"] = "44000"
    _ac(f, "ACAD", 1)
    _battery(f, "BAT1", 76, "Charging")
    _pci(f, links, "0000:00:02.0", "0x8086", "0x0a16", "0x030000", "i915", boot_vga="1")
    _pci(f, links, "0000:01:00.0", "0x10de", "0x0fe4", "0x030200", "nouveau", runtime="suspended")
    _pci(f, links, "0000:02:00.0", "0x168c", "0x0036", "0x028000", "ath9k")
    f["sys/class/drm/card0-eDP-1/status"] = "connected"
    f["sys/class/drm/card0-HDMI-A-1/status"] = "disconnected"
    return f, links


def qemu_vm() -> tuple[dict, dict]:
    f: dict = {}
    links: dict = {}
    _common(f, "QEMU", "Standard PC (Q35 + ICH9, 2009)", "1", efi=False)
    f["proc/cpuinfo"] = _cpuinfo("AuthenticAMD", "QEMU Virtual CPU version 2.5+", 2, "fpu vme msr pae hypervisor")
    _pci(f, links, "0000:00:01.0", "0x1234", "0x1111", "0x030000", "bochs-drm", boot_vga="1")
    _pci(f, links, "0000:00:02.0", "0x1af4", "0x1000", "0x020000", "virtio-pci")
    return f, links


def thinkpad_amd() -> tuple[dict, dict]:
    f: dict = {}
    links: dict = {}
    _common(f, "LENOVO", "21A0CTO1WW", "10", efi=True)
    f["proc/cpuinfo"] = _cpuinfo(
        "AuthenticAMD", "AMD Ryzen 7 PRO 5850U with Radeon Graphics", 16, "fpu vme msr pae constant_tsc rapl cpb"
    )
    cpu = "sys/devices/system/cpu"
    f[f"{cpu}/cpu0/cpufreq/scaling_driver"] = "amd-pstate-epp"
    f[f"{cpu}/cpu0/cpufreq/scaling_governor"] = "powersave"
    f[f"{cpu}/cpu0/cpufreq/scaling_available_governors"] = "performance powersave"
    f[f"{cpu}/cpu0/cpufreq/energy_performance_preference"] = "balance_performance"
    f[f"{cpu}/cpufreq/boost"] = "1"
    _rapl(f, [("intel-rapl:0", "package-0", 65532610987)])
    hw = "sys/class/hwmon"
    f[f"{hw}/hwmon0/name"] = "k10temp"
    f[f"{hw}/hwmon0/temp1_label"] = "Tctl"
    f[f"{hw}/hwmon0/temp1_input"] = "55000"
    f[f"{hw}/hwmon1/name"] = "thinkpad"
    f[f"{hw}/hwmon1/fan1_input"] = "2300"
    f[f"{hw}/hwmon2/name"] = "amdgpu"
    f[f"{hw}/hwmon2/temp1_input"] = "50000"
    _ac(f, "AC", 1)
    _battery(f, "BAT0", 70, "Charging", thresholds=True, temp_decidegc=301)
    _pci(f, links, "0000:04:00.0", "0x1002", "0x1638", "0x030000", "amdgpu", boot_vga="1")
    _pci(f, links, "0000:02:00.0", "0x10ec", "0x8168", "0x020000", "r8169")
    _pci(f, links, "0000:03:00.0", "0x8086", "0x2723", "0x028000", "iwlwifi")
    f["sys/class/drm/card0-eDP-1/status"] = "connected"
    return f, links


MACHINES = {
    "macbookpro11-5": macbookpro11_5,
    "hp-8440p": hp_8440p,
    "acer-aspire-v7": acer_aspire_v7,
    "qemu-vm": qemu_vm,
    "thinkpad-amd": thinkpad_amd,
}


def build(machine: str, dest: str | os.PathLike) -> Path:
    """Materialise MACHINE's fixture tree under DEST and return DEST."""
    files, links = MACHINES[machine]()
    root = Path(dest)
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        if p.name == ".keep":
            p.touch()
            continue
        p.write_text(content if content.endswith("\n") or content == "" else content + "\n")
    for rel, target in links.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        if p.is_symlink() or p.exists():
            p.unlink()
        p.symlink_to(target)
    return root


def main(argv: list[str]) -> int:
    if len(argv) == 2 and argv[1] == "--list":
        print("\n".join(MACHINES))
        return 0
    if len(argv) != 3 or argv[1] not in MACHINES:
        print(__doc__, file=sys.stderr)
        return 2
    build(argv[1], argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
