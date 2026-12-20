"""RAPL (Running Average Power Limit) energy counters via the powercap sysfs.

These counters measure *CPU* energy as estimated by the processor (package,
cores, uncore/iGPU, DRAM, psys). They are not wall (AC adapter) power, and no
attempt is made to convert them into wall power.

Counter semantics (Documentation/power/powercap/powercap.rst): energy_uj is a
monotonically increasing micro-joule counter that wraps to 0 after reaching
max_energy_range_uj.
"""

from __future__ import annotations

import glob
import os
import re
from dataclasses import dataclass

from .common import read_int, read_text, sys_path

ZONE_RE = re.compile(r"^(intel-rapl(?:-mmio)?):(\d+(?::\d+)*)$")


@dataclass(frozen=True)
class Domain:
    zone: str  # e.g. intel-rapl:0:1 (stable identifier)
    label: str  # e.g. package-0/uncore
    path: str  # directory holding energy_uj
    max_range_uj: int


class ReadError(Exception):
    """A counter could not be read (sensor disappeared or unreadable)."""


def discover() -> list[Domain]:
    """Return the RAPL domains that expose a readable energy counter."""
    names: dict[str, str] = {}
    candidates = []
    for path in glob.glob(sys_path("/sys/class/powercap/*")):
        zone = os.path.basename(path)
        m = ZONE_RE.match(zone)
        if not m:
            continue
        name = read_text(os.path.join(path, "name")) or zone
        names[zone] = name
        candidates.append((zone, path, m))
    domains = []
    for zone, path, m in candidates:
        if not os.path.exists(os.path.join(path, "energy_uj")):
            continue
        max_range = read_int(os.path.join(path, "max_energy_range_uj"))
        if max_range is None or max_range <= 0:
            continue
        kind, idx = m.group(1), m.group(2)
        parts = idx.split(":")
        label = names[zone]
        if len(parts) > 1:
            parent = f"{kind}:{':'.join(parts[:-1])}"
            label = f"{names.get(parent, parent)}/{label}"
        if kind == "intel-rapl-mmio":
            label += "(mmio)"
        domains.append(Domain(zone, label, path, max_range))
    domains.sort(key=lambda d: [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", d.zone)])
    return domains


def read_energy(domain: Domain) -> int:
    value = read_int(os.path.join(domain.path, "energy_uj"))
    if value is None:
        raise ReadError(f"{domain.zone}: energy_uj unreadable")
    if value < 0 or value > domain.max_range_uj:
        raise ReadError(f"{domain.zone}: energy_uj {value} outside 0..{domain.max_range_uj}")
    return value


@dataclass
class Interval:
    """Energy over one sampling interval for one domain."""

    energy_uj: int
    elapsed_s: float
    valid: bool
    reason: str = ""

    @property
    def watts(self) -> float:
        if not self.valid or self.elapsed_s <= 0:
            return 0.0
        return self.energy_uj / 1e6 / self.elapsed_s


def energy_delta(prev_uj: int, cur_uj: int, max_range_uj: int) -> tuple[int, bool]:
    """Energy between two readings. Returns (delta_uj, wrapped).

    A reading lower than the previous one is interpreted as exactly one wrap.
    Whether a wrap interpretation is plausible is decided by interval().
    """
    if cur_uj >= prev_uj:
        return cur_uj - prev_uj, False
    return (max_range_uj - prev_uj) + cur_uj, True


def interval(
    prev_uj: int,
    cur_uj: int,
    elapsed_s: float,
    max_range_uj: int,
    max_plausible_w: float,
) -> Interval:
    """Validate one interval.

    Invalid when: elapsed time is not positive; the counter could have wrapped
    more than once in the elapsed time at the plausible maximum power (so the
    number of wraps is ambiguous); or the implied average power exceeds the
    plausible maximum (typical after a counter reset, e.g. driver reload).
    """
    if elapsed_s <= 0:
        return Interval(0, elapsed_s, False, "non-positive elapsed time")
    if max_plausible_w * elapsed_s * 1e6 >= max_range_uj:
        return Interval(0, elapsed_s, False, "interval too long: counter wrap count ambiguous")
    delta, wrapped = energy_delta(prev_uj, cur_uj, max_range_uj)
    watts = delta / 1e6 / elapsed_s
    if watts > max_plausible_w:
        why = "implausible power after apparent wrap (counter reset?)" if wrapped else "implausible power"
        return Interval(0, elapsed_s, False, f"{why}: {watts:.1f} W")
    return Interval(delta, elapsed_s, True)
