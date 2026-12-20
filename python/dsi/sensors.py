"""Hardware sensor discovery through sysfs (hwmon, power_supply, thermal).

Every reading carries its source so that reports never present a fallback
(for example the hottest core) as if it were a package sensor.
"""

from __future__ import annotations

import glob
import os
import re
from dataclasses import asdict, dataclass

from .common import read_int, read_text, sys_path, sysfs_root

# Plausibility windows (degrees Celsius). Values outside are treated as invalid
# (driver sentinels such as -128, 0 or 255 are common on broken sensors).
CPU_TEMP_RANGE = (5.0, 125.0)
GPU_TEMP_RANGE = (5.0, 125.0)
BATTERY_TEMP_RANGE = (-20.0, 90.0)
FAN_RPM_MAX = 20000

GPU_CHIPS = ("amdgpu", "radeon", "nouveau", "i915", "xe")
APPLE_BATTERY_LABELS = re.compile(r"^TB[0-9]T$")


@dataclass
class Reading:
    chip: str
    label: str
    value: float
    source: str

    def to_dict(self) -> dict:
        return asdict(self)


def _hwmon_dirs() -> list[tuple[str, str]]:
    """Return (chip_name, attribute_dir) for every hwmon device.

    Legacy drivers such as applesmc keep their attributes (and name) under
    hwmonN/device/ instead of hwmonN/.
    """
    out = []
    for hw in sorted(glob.glob(sys_path("/sys/class/hwmon/hwmon*")), key=_natural_key):
        name = read_text(os.path.join(hw, "name"))
        attr_dir = hw
        if not glob.glob(os.path.join(hw, "temp*_input")) and not glob.glob(os.path.join(hw, "fan*_input")):
            dev = os.path.join(hw, "device")
            if glob.glob(os.path.join(dev, "temp*_input")) or glob.glob(os.path.join(dev, "fan*_input")):
                attr_dir = dev
                name = name or read_text(os.path.join(dev, "name"))
        out.append((name or os.path.basename(hw), attr_dir))
    return out


def _strip_root(path: str) -> str:
    root = sysfs_root()
    return path[len(root) :] if root and path.startswith(root) else path


def _natural_key(path: str) -> list:
    return [int(t) if t.isdigit() else t for t in re.split(r"(\d+)", path)]


def _in_range(value: float, rng: tuple[float, float]) -> bool:
    return rng[0] <= value <= rng[1]


def all_temperatures() -> list[Reading]:
    """Every hwmon temperature input (unvalidated, millidegrees -> degrees)."""
    readings = []
    for chip, d in _hwmon_dirs():
        for inp in sorted(glob.glob(os.path.join(d, "temp*_input")), key=_natural_key):
            raw = read_int(inp)
            if raw is None:
                continue
            idx = os.path.basename(inp)[: -len("_input")]
            label = (read_text(os.path.join(d, idx + "_label")) or idx).strip()
            readings.append(Reading(chip, label, raw / 1000.0, _strip_root(inp)))
    return readings


def cpu_package_temp(temps: list[Reading] | None = None) -> Reading | None:
    """Best available CPU temperature, in order of preference:

    coretemp "Package id N" (max over packages), k10temp/zenpower Tdie or
    Tctl, thermal zone x86_pkg_temp, then the hottest coretemp core (flagged
    as core-max because, e.g., Arrandale has no package sensor).
    """
    temps = all_temperatures() if temps is None else temps
    valid = [t for t in temps if _in_range(t.value, CPU_TEMP_RANGE)]
    pkg = [t for t in valid if t.chip == "coretemp" and t.label.startswith("Package id")]
    if pkg:
        best = max(pkg, key=lambda t: t.value)
        return Reading(best.chip, best.label, best.value, "package")
    for label in ("Tdie", "Tctl"):
        amd = [t for t in valid if t.chip in ("k10temp", "zenpower") and t.label == label]
        if amd:
            best = max(amd, key=lambda t: t.value)
            return Reading(best.chip, best.label, best.value, "package")
    for zone in sorted(glob.glob(sys_path("/sys/class/thermal/thermal_zone*")), key=_natural_key):
        if read_text(os.path.join(zone, "type")) == "x86_pkg_temp":
            raw = read_int(os.path.join(zone, "temp"))
            if raw is not None and _in_range(raw / 1000.0, CPU_TEMP_RANGE):
                return Reading("thermal", "x86_pkg_temp", raw / 1000.0, "package")
    cores = [t for t in valid if t.chip == "coretemp" and t.label.startswith("Core")]
    if cores:
        best = max(cores, key=lambda t: t.value)
        return Reading(best.chip, best.label, best.value, "core-max")
    return None


def cpu_critical_temp(temps: list[Reading] | None = None) -> float | None:
    """The CPU's own critical temperature (hwmon ``temp*_crit``, coretemp's
    TjMax) for the sensor group cpu_package_temp() would use, or None.

    The lowest value is returned when there are several packages or cores.
    """
    temps = all_temperatures() if temps is None else temps
    valid = [t for t in temps if _in_range(t.value, CPU_TEMP_RANGE) and t.source.endswith("_input")]
    groups = [
        [t for t in valid if t.chip == "coretemp" and t.label.startswith("Package id")],
        [t for t in valid if t.chip in ("k10temp", "zenpower") and t.label in ("Tdie", "Tctl")],
        [t for t in valid if t.chip == "coretemp" and t.label.startswith("Core")],
    ]
    for group in groups:
        crits = []
        for t in group:
            raw = read_int(sys_path(t.source[: -len("_input")] + "_crit"))
            if raw is not None and _in_range(raw / 1000.0, CPU_TEMP_RANGE):
                crits.append(raw / 1000.0)
        if crits:
            return min(crits)
        if group:
            return None
    return None


def gpu_temps(temps: list[Reading] | None = None) -> list[Reading]:
    temps = all_temperatures() if temps is None else temps
    return [t for t in temps if t.chip in GPU_CHIPS and _in_range(t.value, GPU_TEMP_RANGE)]


def batteries() -> list[str]:
    out = []
    for p in sorted(glob.glob(sys_path("/sys/class/power_supply/*")), key=_natural_key):
        if read_text(os.path.join(p, "type")) != "Battery":
            continue
        if read_text(os.path.join(p, "scope")) == "Device":
            continue
        out.append(os.path.basename(p))
    return out


def battery_info(name: str) -> dict:
    base = sys_path(f"/sys/class/power_supply/{name}")
    info: dict = {"name": name}
    info["capacity_pct"] = read_int(os.path.join(base, "capacity"))
    info["status"] = read_text(os.path.join(base, "status"))
    raw_temp = read_int(os.path.join(base, "temp"))  # tenths of a degree (ABI)
    info["temp_c"] = raw_temp / 10.0 if raw_temp is not None else None
    for key in ("charge_control_end_threshold", "charge_control_start_threshold", "cycle_count"):
        value = read_int(os.path.join(base, key))
        if value is not None:
            info[key] = value
    return info


def battery_temp(selector: str = "auto", temps: list[Reading] | None = None) -> Reading | None:
    """Battery temperature according to a selector.

    auto           power_supply temp if present, else the hottest Apple TBnT
    none           no battery sensor (returns None)
    label:TB0T     an hwmon temperature with that label (any chip)
    chip:NAME:LBL  an hwmon temperature on a specific chip
    """
    if selector == "none":
        return None
    temps = all_temperatures() if temps is None else temps
    if selector.startswith("label:"):
        want = selector[len("label:") :]
        cands = [t for t in temps if t.label == want]
    elif selector.startswith("chip:"):
        parts = selector.split(":", 2)
        if len(parts) != 3:
            return None
        cands = [t for t in temps if t.chip == parts[1] and t.label == parts[2]]
    else:
        for bat in batteries():
            info = battery_info(bat)
            if info["temp_c"] is not None and _in_range(info["temp_c"], BATTERY_TEMP_RANGE):
                return Reading("power_supply", bat, info["temp_c"], "power_supply")
        cands = [t for t in temps if t.chip == "applesmc" and APPLE_BATTERY_LABELS.match(t.label)]
    cands = [t for t in cands if _in_range(t.value, BATTERY_TEMP_RANGE)]
    if not cands:
        return None
    best = max(cands, key=lambda t: t.value)
    return Reading(best.chip, best.label, best.value, "hwmon")


def fans() -> list[dict]:
    out = []
    for chip, d in _hwmon_dirs():
        for inp in sorted(glob.glob(os.path.join(d, "fan*_input")), key=_natural_key):
            rpm = read_int(inp)
            idx = os.path.basename(inp)[: -len("_input")]
            label = (read_text(os.path.join(d, idx + "_label")) or idx).strip()
            entry = {"chip": chip, "fan": idx, "label": label, "rpm": rpm}
            for extra in ("min", "max", "manual"):
                value = read_int(os.path.join(d, f"{idx}_{extra}"))
                if value is not None:
                    entry[extra] = value
            entry["valid"] = rpm is not None and 0 <= rpm <= FAN_RPM_MAX
            out.append(entry)
    return out


def ac_online() -> bool | None:
    """True/False for Mains adapters; None when the machine reports none."""
    seen = False
    for p in glob.glob(sys_path("/sys/class/power_supply/*")):
        if read_text(os.path.join(p, "type")) != "Mains":
            continue
        seen = True
        if read_int(os.path.join(p, "online")) == 1:
            return True
    return False if seen else None
