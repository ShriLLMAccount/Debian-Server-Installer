"""Thermal stress test built on stress-ng, with pre-flight checks and cut-offs.

Never started by provisioning: an operator runs `dsi-thermal-test`.

Pre-flight (refuses to start, exit 2): stress-ng missing; no valid CPU
temperature; CPU or battery already near its cut-off; CPU cut-off not 5 C
below the CPU's own critical temperature (when exposed); battery sensor
required but missing; AC required but not online (or not verifiable on a
machine with a battery); no confirmation.

During the run (stops the workload, exit 1): CPU >= cut-off; battery >=
cut-off; INVALID_LIMIT consecutive invalid/missing sensor readings; AC lost;
stress-ng exits early or reports failure; SIGINT/SIGTERM.

The workload runs in its own process group and is always terminated
(SIGTERM, then SIGKILL) in a finally block.
"""

from __future__ import annotations

import contextlib
import csv
import json
import os
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import asdict, dataclass, field
from typing import Protocol

from . import __version__, sensors
from .common import atomic_write, cfg_bool, cfg_int, iso_utc, log, parse_config

INVALID_LIMIT = 2  # consecutive bad readings before stopping
PREFLIGHT_CPU_MARGIN_C = 5.0
PREFLIGHT_BATTERY_MARGIN_C = 3.0
CRIT_MARGIN_C = 5.0  # the cut-off must stay this far below the CPU's own critical temperature
MAX_SAMPLE_S = 5

EXIT_OK, EXIT_STOPPED, EXIT_PREFLIGHT, EXIT_USAGE = 0, 1, 2, 3


@dataclass
class Sample:
    cpu_c: float | None
    cpu_source: str | None
    battery_c: float | None
    battery_label: str | None
    gpu_c: float | None
    fans: dict[str, int | None]
    ac: bool | None
    cpu_crit_c: float | None = None  # the CPU's own critical temperature (TjMax), when exposed


class SensorReader(Protocol):
    def __call__(self) -> Sample: ...


def read_sample(battery_selector: str) -> Sample:
    temps = sensors.all_temperatures()
    cpu = sensors.cpu_package_temp(temps)
    bat = sensors.battery_temp(battery_selector, temps) if sensors.batteries() else None
    gpus = sensors.gpu_temps(temps)
    fans = {f"{f['chip']}:{f['fan']}": (f["rpm"] if f["valid"] else None) for f in sensors.fans()}
    return Sample(
        cpu_c=cpu.value if cpu else None,
        cpu_source=f"{cpu.chip}:{cpu.label}:{cpu.source}" if cpu else None,
        battery_c=bat.value if bat else None,
        battery_label=f"{bat.chip}:{bat.label}" if bat else None,
        gpu_c=max((g.value for g in gpus), default=None),
        fans=fans,
        ac=sensors.ac_online(),
        cpu_crit_c=sensors.cpu_critical_temp(temps),
    )


@dataclass
class Options:
    duration_s: int = 600
    workers: int = 0  # 0 = number of CPUs
    load_pct: int = 100
    cpu_cutoff_c: float = 90.0
    battery_cutoff_c: float = 45.0
    require_ac: bool = True
    battery_sensor: str = "auto"
    sample_s: int = 2
    out_dir: str = "/var/lib/dsi/thermal"
    assume_yes: bool = False

    def validate(self) -> list[str]:
        errors = []
        if not 10 <= self.duration_s <= 86400:
            errors.append("duration must be 10 s .. 24 h")
        ncpu = os.cpu_count() or 1
        if not 1 <= self.workers <= 4 * ncpu:
            errors.append(f"workers must be 1..{4 * ncpu}")
        if not 1 <= self.load_pct <= 100:
            errors.append("load must be 1..100 %")
        if not 50 <= self.cpu_cutoff_c <= 105:
            errors.append("CPU cut-off must be 50..105 C")
        if not 30 <= self.battery_cutoff_c <= 60:
            errors.append("battery cut-off must be 30..60 C")
        # A CPU with Turbo can climb ~20 C within seconds; a longer interval
        # would let it pass the cut-off by that much before the next check.
        if not 1 <= self.sample_s <= MAX_SAMPLE_S:
            errors.append(f"sample interval must be 1..{MAX_SAMPLE_S} s")
        return errors


@dataclass
class Stats:
    values: list[float] = field(default_factory=list)

    def add(self, v: float | None) -> None:
        if v is not None:
            self.values.append(v)

    def summary(self) -> dict:
        if not self.values:
            return {"samples": 0, "max": None, "avg": None, "min": None}
        return {
            "samples": len(self.values),
            "max": round(max(self.values), 1),
            "avg": round(sum(self.values) / len(self.values), 1),
            "min": round(min(self.values), 1),
        }


class Workload(Protocol):
    def poll(self) -> int | None: ...
    def stop(self) -> int | None: ...


class StressNg:
    """stress-ng in its own process group."""

    def __init__(self, opts: Options, log_path: str):
        self.log = open(log_path, "w", encoding="utf-8")  # noqa: SIM115 (closed in stop)
        cmd = [
            "stress-ng",
            "--cpu", str(opts.workers),
            "--cpu-load", str(opts.load_pct),
            "--timeout", f"{opts.duration_s}s",
            "--verify",
            "--metrics-brief",
        ]  # fmt: skip
        self.proc = subprocess.Popen(cmd, stdout=self.log, stderr=subprocess.STDOUT, start_new_session=True)

    def poll(self) -> int | None:
        return self.proc.poll()

    def stop(self) -> int | None:
        try:
            if self.proc.poll() is None:
                os.killpg(self.proc.pid, signal.SIGTERM)
                try:
                    self.proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                    self.proc.wait(timeout=10)
            else:
                # The leader exited; make sure no worker survived it.
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(self.proc.pid, signal.SIGKILL)
        finally:
            self.log.close()
        return self.proc.returncode


@dataclass
class Result:
    outcome: str
    passed: bool
    reason: str
    exit_code: int
    summary: dict


def preflight(opts: Options, sample: Sample, has_battery: bool) -> list[str]:
    problems = []
    if sample.cpu_crit_c is not None and opts.cpu_cutoff_c > sample.cpu_crit_c - CRIT_MARGIN_C:
        # Above that point the CPU throttles itself and the DSI cut-off
        # would never trigger: the test would sit at the hardware limit.
        problems.append(
            f"CPU cut-off {opts.cpu_cutoff_c:.0f} C is not at least {CRIT_MARGIN_C:.0f} C below the CPU's "
            f"critical temperature ({sample.cpu_crit_c:.0f} C); lower the cut-off"
        )
    if sample.cpu_c is None:
        problems.append("no valid CPU temperature sensor")
    elif sample.cpu_c >= opts.cpu_cutoff_c - PREFLIGHT_CPU_MARGIN_C:
        problems.append(
            f"CPU already at {sample.cpu_c:.1f} C "
            f"(cut-off {opts.cpu_cutoff_c:.0f} C, margin {PREFLIGHT_CPU_MARGIN_C:.0f} C)"
        )
    if has_battery and opts.battery_sensor != "none":
        if sample.battery_c is None:
            problems.append(
                f"battery present but no valid battery temperature (selector '{opts.battery_sensor}');"
                " use --battery-sensor none to run without battery monitoring"
            )
        elif sample.battery_c >= opts.battery_cutoff_c - PREFLIGHT_BATTERY_MARGIN_C:
            problems.append(f"battery already at {sample.battery_c:.1f} C (cut-off {opts.battery_cutoff_c:.0f} C)")
    if opts.require_ac and has_battery:
        if sample.ac is None:
            problems.append("AC adapter state cannot be read; refusing (use --no-require-ac to override)")
        elif sample.ac is False:
            problems.append("not on AC power")
    return problems


def run_test(
    opts: Options,
    read: SensorReader,
    start_workload: Callable[[], Workload],
    *,
    has_battery: bool,
    monotonic: Callable[[], float] = time.monotonic,
    wall: Callable[[], float] = time.time,
    sleep: Callable[[float], None] = time.sleep,
    csv_path: str | None = None,
    stop_flag: Callable[[], bool] = lambda: False,
) -> Result:
    first = read()
    summary: dict = {
        "tool": "dsi-thermal-test",
        "version": __version__,
        "note": "temperatures in degrees Celsius; CPU sensor source recorded per run",
        "options": asdict(opts),
        "has_battery": has_battery,
        "preflight": asdict(first),
    }
    problems = preflight(opts, first, has_battery)
    if problems:
        summary.update(outcome="preflight_refused", passed=False, reasons=problems)
        return Result("preflight_refused", False, "; ".join(problems), EXIT_PREFLIGHT, summary)
    if first.cpu_source and first.cpu_source.endswith(":core-max"):
        summary["warning"] = "no CPU package sensor; using the hottest core temperature"
    monitor_battery = has_battery and opts.battery_sensor != "none"

    cpu, bat, gpu = Stats(), Stats(), Stats()
    fan_stats: dict[str, Stats] = {}
    outcome, reason = "completed", ""
    invalid_run = 0
    samples = 0
    ac_always = True
    started_wall, t0 = wall(), monotonic()
    writer = None
    fcsv = open(csv_path, "w", newline="", encoding="utf-8") if csv_path else None  # noqa: SIM115
    workload = None
    rc = None
    try:
        if fcsv:
            writer = csv.writer(fcsv)
            writer.writerow(["elapsed_s", "time_utc", "cpu_c", "battery_c", "gpu_c", "ac", "fans"])
        workload = start_workload()
        while True:
            sleep(opts.sample_s)
            elapsed = monotonic() - t0
            s = read()
            samples += 1
            cpu.add(s.cpu_c)
            bat.add(s.battery_c)
            gpu.add(s.gpu_c)
            for name, rpm in s.fans.items():
                fan_stats.setdefault(name, Stats()).add(rpm)
            if s.ac is not True:
                ac_always = False
            if writer:
                fans = ";".join(f"{k}={'' if v is None else v}" for k, v in sorted(s.fans.items()))
                writer.writerow(
                    [
                        f"{elapsed:.1f}",
                        iso_utc(wall()),
                        "" if s.cpu_c is None else f"{s.cpu_c:.1f}",
                        "" if s.battery_c is None else f"{s.battery_c:.1f}",
                        "" if s.gpu_c is None else f"{s.gpu_c:.1f}",
                        {True: "1", False: "0", None: ""}[s.ac],
                        fans,
                    ]
                )
                fcsv.flush()

            bad = s.cpu_c is None or (monitor_battery and s.battery_c is None)
            if opts.require_ac and has_battery and s.ac is None:
                bad = True
            invalid_run = invalid_run + 1 if bad else 0

            if s.cpu_c is not None and s.cpu_c >= opts.cpu_cutoff_c:
                outcome, reason = "cpu_cutoff", f"CPU reached {s.cpu_c:.1f} C (cut-off {opts.cpu_cutoff_c:.0f} C)"
                break
            if monitor_battery and s.battery_c is not None and s.battery_c >= opts.battery_cutoff_c:
                outcome = "battery_cutoff"
                reason = f"battery reached {s.battery_c:.1f} C (cut-off {opts.battery_cutoff_c:.0f} C)"
                break
            if opts.require_ac and has_battery and s.ac is False:
                outcome, reason = "ac_lost", "AC power was lost"
                break
            if invalid_run >= INVALID_LIMIT:
                outcome, reason = "sensor_invalid", f"{invalid_run} consecutive invalid sensor readings"
                break
            if stop_flag():
                outcome, reason = "interrupted", "stopped by signal"
                break
            rc = workload.poll()
            if rc is not None:
                if rc != 0:
                    outcome, reason = "workload_failed", f"stress-ng exited with status {rc}"
                elif elapsed < opts.duration_s - max(opts.sample_s, 5):
                    outcome, reason = "workload_exited", f"stress-ng exited early after {elapsed:.0f} s"
                break
            if elapsed >= opts.duration_s + 30:
                outcome, reason = "workload_timeout", "stress-ng did not finish within duration + 30 s"
                break
    except KeyboardInterrupt:
        outcome, reason = "interrupted", "interrupted"
    finally:
        if workload is not None:
            stop_rc = workload.stop()
            rc = rc if rc is not None else stop_rc
        if fcsv:
            fcsv.close()

    passed = outcome == "completed"
    summary.update(
        outcome=outcome,
        passed=passed,
        reason=reason or "completed the requested duration",
        started_utc=iso_utc(started_wall),
        ended_utc=iso_utc(wall()),
        duration_actual_s=round(monotonic() - t0, 1),
        samples=samples,
        cpu=cpu.summary(),
        cpu_sensor=first.cpu_source,
        battery=bat.summary() if monitor_battery else None,
        battery_sensor=first.battery_label if monitor_battery else None,
        gpu=gpu.summary(),
        fans={k: v.summary() for k, v in sorted(fan_stats.items())},
        ac_always_online=ac_always if has_battery else None,
        stress_ng_returncode=rc,
    )
    return Result(outcome, passed, summary["reason"], EXIT_OK if passed else EXIT_STOPPED, summary)


def parse_duration(text: str) -> int:
    text = text.strip().lower()
    mult = {"s": 1, "m": 60, "h": 3600}
    if text and text[-1] in mult:
        return int(float(text[:-1]) * mult[text[-1]])
    return int(text)


def options_from(args, cfg: dict[str, str]) -> Options:
    opts = Options(
        cpu_cutoff_c=float(cfg_int(cfg, "CPU_CUTOFF_C", 90)),
        battery_cutoff_c=float(cfg_int(cfg, "BATTERY_CUTOFF_C", 45)),
        require_ac=cfg_bool(cfg, "REQUIRE_AC", True),
        battery_sensor=cfg.get("BATTERY_SENSOR", "auto"),
        sample_s=cfg_int(cfg, "SAMPLE_SECONDS", 2),
        out_dir=cfg.get("OUT_DIR", "/var/lib/dsi/thermal"),
    )
    if args.duration:
        opts.duration_s = parse_duration(args.duration)
    opts.workers = args.workers or (os.cpu_count() or 1)
    opts.load_pct = args.load
    if args.cpu_cutoff is not None:
        opts.cpu_cutoff_c = args.cpu_cutoff
    if args.battery_cutoff is not None:
        opts.battery_cutoff_c = args.battery_cutoff
    if args.no_require_ac:
        opts.require_ac = False
    if args.battery_sensor:
        opts.battery_sensor = args.battery_sensor
    if args.sample_seconds:
        opts.sample_s = args.sample_seconds
    if args.out_dir:
        opts.out_dir = args.out_dir
    opts.assume_yes = args.yes
    return opts


def main(argv: list[str] | None = None) -> int:
    import argparse

    ap = argparse.ArgumentParser(prog="dsi-thermal-test", description="stress-ng thermal test with safety cut-offs")
    ap.add_argument("--config", default="/etc/dsi/thermal.conf")
    ap.add_argument("--duration", help="e.g. 600, 10m, 3h (default 10m)")
    ap.add_argument("--workers", type=int, default=0, help="CPU workers (default: number of CPUs)")
    ap.add_argument("--load", type=int, default=100, help="per-worker CPU load percent")
    ap.add_argument("--cpu-cutoff", type=float)
    ap.add_argument("--battery-cutoff", type=float)
    ap.add_argument("--battery-sensor", help="auto, none, label:TB0T, chip:NAME:LABEL")
    ap.add_argument("--no-require-ac", action="store_true")
    ap.add_argument("--sample-seconds", type=int)
    ap.add_argument("--out-dir")
    ap.add_argument("--yes", action="store_true", help="do not ask for confirmation")
    ap.add_argument("--check", action="store_true", help="run the pre-flight checks only")
    args = ap.parse_args(argv)

    try:
        opts = options_from(args, parse_config(args.config))
    except (ValueError, OverflowError) as exc:
        log(f"dsi-thermal-test: {exc}")
        return EXIT_USAGE
    errors = opts.validate()
    if errors:
        for e in errors:
            log(f"dsi-thermal-test: {e}")
        return EXIT_USAGE

    has_battery = bool(sensors.batteries())

    def reader() -> Sample:
        return read_sample(opts.battery_sensor)

    first = reader()
    problems = preflight(opts, first, has_battery)
    if not args.check and shutil.which("stress-ng") is None:
        problems.append("stress-ng is not installed (apt-get install stress-ng)")
    print(f"CPU temperature: {first.cpu_c} C ({first.cpu_source})")
    if first.cpu_crit_c is not None:
        print(f"CPU critical temperature: {first.cpu_crit_c:.0f} C")
    print(f"battery temperature: {first.battery_c} C ({first.battery_label})" if has_battery else "battery: none")
    print(f"AC online: {first.ac}")
    print(
        f"plan: {opts.workers} workers at {opts.load_pct}% for {opts.duration_s} s; stop at CPU >= "
        f"{opts.cpu_cutoff_c:.0f} C" + (f", battery >= {opts.battery_cutoff_c:.0f} C" if has_battery else "")
    )
    if problems:
        for p in problems:
            log(f"pre-flight: {p}")
        return EXIT_PREFLIGHT
    if args.check:
        print("pre-flight checks passed")
        return EXIT_OK
    if not opts.assume_yes:
        if not sys.stdin.isatty():
            log("refusing to start without --yes when not interactive")
            return EXIT_PREFLIGHT
        if input("Start the stress test now? [y/N] ").strip().lower() not in ("y", "yes"):
            return EXIT_PREFLIGHT

    os.makedirs(opts.out_dir, mode=0o750, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    base = os.path.join(opts.out_dir, f"thermal-{stamp}")
    stopping = {"flag": False}

    def _sig(signum, _frame):
        stopping["flag"] = True

    signal.signal(signal.SIGTERM, _sig)
    signal.signal(signal.SIGINT, _sig)
    result = run_test(
        opts,
        reader,
        lambda: StressNg(opts, base + ".stress-ng.log"),
        has_battery=has_battery,
        csv_path=base + ".csv",
        stop_flag=lambda: stopping["flag"],
    )
    result.summary["files"] = {"csv": base + ".csv", "stress_ng_log": base + ".stress-ng.log"}
    atomic_write(base + ".json", json.dumps(result.summary, indent=2) + "\n", 0o640)
    print(
        json.dumps({k: result.summary[k] for k in ("outcome", "passed", "reason", "cpu", "battery", "gpu")}, indent=2)
    )
    print(f"summary: {base}.json")
    return result.exit_code
