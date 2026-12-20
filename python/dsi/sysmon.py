"""Monitoring snapshots: temperatures, fans, battery, memory, disks, SMART,
uptime and the latest RAPL minute record. Appends one JSON object per line
to DATA_DIR/sysmon-YYYY-MM-DD.jsonl and prunes old files.
"""

from __future__ import annotations

import csv
import datetime as dt
import glob
import json
import os
import shutil
import subprocess

from . import sensors
from .common import append_lines, cfg_bool, cfg_int, log, parse_config, proc_path, read_text, sys_path, utc_now
from .rapl_logger import FILE_PREFIX as RAPL_PREFIX

REAL_FS = {"ext2", "ext3", "ext4", "xfs", "btrfs", "vfat", "f2fs", "jfs", "zfs", "reiserfs", "exfat", "ntfs3"}


def meminfo() -> dict:
    out = {}
    text = read_text(proc_path("/proc/meminfo")) or ""
    for line in text.splitlines():
        key, _, rest = line.partition(":")
        parts = rest.split()
        if parts and parts[0].isdigit():
            out[key] = int(parts[0]) * 1024
    total, avail = out.get("MemTotal"), out.get("MemAvailable")
    swap_t, swap_f = out.get("SwapTotal"), out.get("SwapFree")
    return {
        "mem_total_b": total,
        "mem_available_b": avail,
        "mem_used_pct": round(100.0 * (total - avail) / total, 1) if total and avail is not None else None,
        "swap_total_b": swap_t,
        "swap_used_b": (swap_t - swap_f) if swap_t is not None and swap_f is not None else None,
        "swap_used_pct": round(100.0 * (swap_t - swap_f) / swap_t, 1) if swap_t and swap_f is not None else None,
    }


def uptime_s() -> float | None:
    text = read_text(proc_path("/proc/uptime"))
    try:
        return float(text.split()[0]) if text else None
    except (ValueError, IndexError):
        return None


def loadavg() -> list[float] | None:
    text = read_text(proc_path("/proc/loadavg"))
    try:
        return [float(x) for x in text.split()[:3]] if text else None
    except ValueError:
        return None


def filesystems() -> list[dict]:
    out, seen = [], set()
    text = read_text(proc_path("/proc/mounts")) or ""
    for line in text.splitlines():
        parts = line.split()
        if len(parts) < 3 or parts[2] not in REAL_FS:
            continue
        dev, mnt = parts[0], parts[1].replace("\\040", " ")
        if dev in seen:
            continue
        seen.add(dev)
        try:
            st = os.statvfs(mnt)
        except OSError:
            continue
        total = st.f_blocks * st.f_frsize
        free = st.f_bavail * st.f_frsize
        out.append(
            {
                "mount": mnt,
                "device": dev,
                "fstype": parts[2],
                "total_b": total,
                "avail_b": free,
                "used_pct": round(100.0 * (total - free) / total, 1) if total else None,
            }
        )
    return out


def smart_disks() -> list[str]:
    disks = []
    for d in sorted(glob.glob(sys_path("/sys/block/*"))):
        name = os.path.basename(d)
        if not (name.startswith(("sd", "hd")) or (name.startswith("nvme") and "n" in name[4:])):
            continue
        if read_text(os.path.join(d, "removable")) == "1":
            continue
        disks.append(name)
    return disks


def smart_health(enabled: bool) -> list[dict]:
    if not enabled:
        return []
    smartctl = shutil.which("smartctl") or ("/usr/sbin/smartctl" if os.path.exists("/usr/sbin/smartctl") else None)
    if not smartctl:
        return []
    out = []
    for disk in smart_disks():
        entry: dict = {"disk": disk}
        try:
            proc = subprocess.run(
                [smartctl, "-H", "-A", "-j", f"/dev/{disk}"], capture_output=True, text=True, timeout=30, check=False
            )
            data = json.loads(proc.stdout or "{}")
            entry["passed"] = data.get("smart_status", {}).get("passed")
            entry["temperature_c"] = data.get("temperature", {}).get("current")
            entry["power_on_hours"] = data.get("power_on_time", {}).get("hours")
            entry["smartctl_exit"] = proc.returncode
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            entry["error"] = str(exc)
        out.append(entry)
    return out


def latest_rapl(data_dir: str) -> list[dict]:
    files = sorted(glob.glob(os.path.join(data_dir, f"{RAPL_PREFIX}*.csv")))
    if not files:
        return []
    rows: dict[str, dict] = {}
    try:
        with open(files[-1], newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                rows[row.get("domain", "?")] = row
    except OSError:
        return []
    return [
        {"domain": r.get("domain"), "label": r.get("label"), "minute_utc": r.get("minute_utc"), "avg_w": r.get("avg_w")}
        for r in rows.values()
    ]


def snapshot(cfg: dict[str, str]) -> dict:
    temps = sensors.all_temperatures()
    cpu = sensors.cpu_package_temp(temps)
    bat_temp = sensors.battery_temp("auto", temps)
    return {
        "time_utc": utc_now().strftime("%Y-%m-%dT%H:%M:%SZ"),
        "uptime_s": uptime_s(),
        "loadavg": loadavg(),
        "cpu_temp": cpu.to_dict() if cpu else None,
        "gpu_temps": [t.to_dict() for t in sensors.gpu_temps(temps)],
        "temperatures": [t.to_dict() for t in temps],
        "fans": sensors.fans(),
        "ac_online": sensors.ac_online(),
        "batteries": [sensors.battery_info(b) for b in sensors.batteries()],
        "battery_temp": bat_temp.to_dict() if bat_temp else None,
        "memory": meminfo(),
        "filesystems": filesystems(),
        "smart": smart_health(cfg_bool(cfg, "SMART", True)),
        "rapl_latest": latest_rapl(cfg.get("RAPL_DATA_DIR", "/var/lib/dsi/rapl")),
        "rapl_note": "RAPL values are CPU energy estimates, not wall power",
    }


def prune(data_dir: str, retention_days: int) -> None:
    cutoff = utc_now().date() - dt.timedelta(days=retention_days)
    for path in glob.glob(os.path.join(data_dir, "sysmon-*.jsonl")):
        stem = os.path.basename(path)[len("sysmon-") : -len(".jsonl")]
        try:
            if dt.date.fromisoformat(stem) < cutoff:
                os.unlink(path)
        except ValueError:
            continue


def append_snapshot(data_dir: str, snap: dict) -> str:
    os.makedirs(data_dir, mode=0o750, exist_ok=True)
    path = os.path.join(data_dir, f"sysmon-{snap['time_utc'][:10]}.jsonl")
    line = (json.dumps(snap, separators=(",", ":"), sort_keys=True) + "\n").encode("utf-8")
    append_lines(path, line)  # the whole line or nothing: no torn JSON lines
    return path


def _fmt_bytes(n: int | None) -> str:
    if n is None:
        return "?"
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if abs(n) < 1024 or unit == "TiB":
            return f"{n:.1f} {unit}" if unit != "B" else f"{n} B"
        n /= 1024
    return str(n)


def render(snap: dict) -> str:
    lines = [
        f"time (UTC): {snap['time_utc']}   uptime: {(snap['uptime_s'] or 0) / 3600:.1f} h   load: {snap['loadavg']}"
    ]
    cpu = snap["cpu_temp"]
    lines.append(
        f"CPU: {cpu['value']:.1f} C ({cpu['chip']} {cpu['label']}, {cpu['source']})" if cpu else "CPU: no sensor"
    )
    for g in snap["gpu_temps"]:
        lines.append(f"GPU: {g['value']:.1f} C ({g['chip']})")
    for f in snap["fans"]:
        lines.append(f"fan {f['chip']}/{f['label']}: {f['rpm']} RPM" + ("" if f["valid"] else " (invalid)"))
    for b in snap["batteries"]:
        lines.append(
            f"battery {b['name']}: {b.get('capacity_pct')}% {b.get('status')} temp={b.get('temp_c')} C"
            + (f" stop={b['charge_control_end_threshold']}%" if "charge_control_end_threshold" in b else "")
        )
    if snap["battery_temp"]:
        bt = snap["battery_temp"]
        lines.append(f"battery temperature: {bt['value']:.1f} C ({bt['chip']} {bt['label']})")
    lines.append(f"AC online: {snap['ac_online']}")
    m = snap["memory"]
    lines.append(
        f"memory: {m['mem_used_pct']}% used of {_fmt_bytes(m['mem_total_b'])}; "
        f"swap {m['swap_used_pct']}% of {_fmt_bytes(m['swap_total_b'])}"
    )
    for fs in snap["filesystems"]:
        lines.append(f"disk {fs['mount']}: {fs['used_pct']}% used, {_fmt_bytes(fs['avail_b'])} free ({fs['fstype']})")
    for s in snap["smart"]:
        lines.append(f"SMART {s['disk']}: passed={s.get('passed')} temp={s.get('temperature_c')} C")
    for r in snap["rapl_latest"]:
        lines.append(f"RAPL {r['label']}: {r['avg_w']} W at {r['minute_utc']} (CPU energy, not wall power)")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    import argparse

    ap = argparse.ArgumentParser(prog="dsi-sysmon", description="Local monitoring snapshots")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("snapshot", "show"):
        p = sub.add_parser(name)
        p.add_argument("--config", default="/etc/dsi/monitoring.conf")
        p.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)
    cfg = parse_config(args.config)
    snap = snapshot(cfg)
    if args.cmd == "show":
        print(json.dumps(snap, indent=2) if args.json else render(snap))
        return 0
    data_dir = cfg.get("DATA_DIR", "/var/lib/dsi/monitoring")
    try:
        path = append_snapshot(data_dir, snap)
        prune(data_dir, cfg_int(cfg, "RETENTION_DAYS", 30, 1, 3650))
    except OSError as exc:
        log(f"dsi-sysmon: snapshot not recorded: {exc}")
        return 1
    log(f"dsi-sysmon: snapshot appended to {path}")
    return 0
