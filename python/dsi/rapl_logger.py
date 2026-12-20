"""RAPL CPU energy logger: short internal sampling, one-minute CSV records.

Design (see docs/MONITORING.md):
  * every SAMPLE seconds (default 5) each domain's counter is read; the delta
    to the previous reading is validated (wrap, ambiguity, plausibility);
  * elapsed time comes from the monotonic clock, so wall-clock steps (NTP)
    do not distort power; the interval is placed on the wall clock as
    [end - elapsed, end] and split proportionally across minute boundaries;
  * intervals longer than a gap threshold (suspend, stalls) are not
    attributed and are counted as invalid;
  * one row per domain per closed UTC minute is appended to
    rapl-YYYY-MM-DD.csv whole (a failed write is cut back) + fsync; on start a torn last
    line is truncated and minutes already present are never written again;
  * a domain whose counter becomes unreadable is reported once and
    rediscovered periodically.

Values are CPU energy estimates from the processor, not wall power.
"""

from __future__ import annotations

import contextlib
import csv
import datetime as dt
import glob
import io
import math
import os
import signal
import time
from collections.abc import Callable
from dataclasses import dataclass, field

from . import rapl
from .common import cfg_int, log, parse_config

CSV_HEADER = ["minute_utc", "domain", "label", "energy_j", "elapsed_s", "avg_w", "samples", "invalid", "coverage"]
FILE_PREFIX = "rapl-"
REDISCOVER_SECONDS = 600


@dataclass
class Acc:
    label: str
    energy_uj: float = 0.0
    elapsed_s: float = 0.0
    samples: int = 0
    invalid: int = 0


@dataclass
class MinuteAggregator:
    buckets: dict[int, dict[str, Acc]] = field(default_factory=dict)

    def _acc(self, minute: int, zone: str, label: str) -> Acc:
        return self.buckets.setdefault(minute, {}).setdefault(zone, Acc(label))

    @staticmethod
    def _minute_of_end(end_wall: float) -> int:
        """Minute containing the instant just before end_wall (an interval that
        ends exactly on a boundary belongs to the earlier minute)."""
        return int(math.floor((end_wall - 1e-6) / 60.0)) * 60

    def add(self, zone: str, label: str, end_wall: float, iv: rapl.Interval) -> None:
        if not iv.valid:
            self._acc(self._minute_of_end(end_wall), zone, label).invalid += 1
            return
        start = end_wall - iv.elapsed_s
        t = start
        last_minute = self._minute_of_end(end_wall)
        while t < end_wall - 1e-9:
            minute = int(t // 60) * 60
            seg_end = min(end_wall, minute + 60)
            frac = (seg_end - t) / iv.elapsed_s
            acc = self._acc(minute, zone, label)
            acc.energy_uj += iv.energy_uj * frac
            acc.elapsed_s += iv.elapsed_s * frac
            last_minute = minute
            t = seg_end
        self._acc(last_minute, zone, label).samples += 1

    def invalid(self, zone: str, label: str, end_wall: float) -> None:
        self._acc(self._minute_of_end(end_wall), zone, label).invalid += 1

    def pop_closed(self, now_wall: float) -> list[tuple[int, dict[str, Acc]]]:
        closed = sorted(m for m in self.buckets if m + 60 <= now_wall)
        return [(m, self.buckets.pop(m)) for m in closed]

    def pop_all(self) -> list[tuple[int, dict[str, Acc]]]:
        return [(m, self.buckets.pop(m)) for m in sorted(self.buckets)]


def minute_iso(minute: int) -> str:
    return dt.datetime.fromtimestamp(minute, tz=dt.UTC).strftime("%Y-%m-%dT%H:%M:00Z")


def format_row(minute: int, zone: str, acc: Acc) -> list[str]:
    energy_j = acc.energy_uj / 1e6
    avg = f"{energy_j / acc.elapsed_s:.3f}" if acc.elapsed_s > 0 else ""
    return [
        minute_iso(minute),
        zone,
        acc.label,
        f"{energy_j:.6f}",
        f"{acc.elapsed_s:.3f}",
        avg,
        str(acc.samples),
        str(acc.invalid),
        f"{min(acc.elapsed_s / 60.0, 1.0):.3f}",
    ]


class CsvStore:
    """Append-only daily CSV files with torn-line repair and de-duplication."""

    def __init__(self, directory: str):
        self.directory = directory
        self.last_written: dict[str, str] = {}  # zone -> minute_utc string
        self._checked: set[str] = set()
        os.makedirs(directory, mode=0o750, exist_ok=True)

    def path_for(self, minute: int) -> str:
        day = dt.datetime.fromtimestamp(minute, tz=dt.UTC).strftime("%Y-%m-%d")
        return os.path.join(self.directory, f"{FILE_PREFIX}{day}.csv")

    def _repair(self, path: str) -> None:
        """Truncate a torn last line; quarantine a file with a foreign header."""
        if path in self._checked or not os.path.exists(path):
            self._checked.add(path)
            return
        self._checked.add(path)
        with open(path, "rb+") as f:
            data = f.read()
            if not data:
                return
            first = data.split(b"\n", 1)[0].decode("utf-8", "replace")
            if first != ",".join(CSV_HEADER):
                f.close()
                bad = f"{path}.corrupt-{int(time.time())}"
                os.replace(path, bad)
                log(f"rapl-logger: {path} had an unexpected header; moved to {bad}")
                return
            if not data.endswith(b"\n"):
                cut = data.rfind(b"\n") + 1
                f.truncate(cut)
                log(f"rapl-logger: truncated a partial last line in {path}")

    def load_last_written(self, now_wall: float) -> None:
        today = int(now_wall // 86400) * 86400
        for day in (today - 86400, today):
            path = self.path_for(day)
            self._repair(path)
            if not os.path.exists(path):
                continue
            with open(path, newline="", encoding="utf-8") as f:
                for row in csv.DictReader(f):
                    zone, minute = row.get("domain"), row.get("minute_utc")
                    if zone and minute and minute > self.last_written.get(zone, ""):
                        self.last_written[zone] = minute

    def write_minute(self, minute: int, accs: dict[str, Acc]) -> int:
        stamp = minute_iso(minute)
        rows = []
        for zone in sorted(accs):
            if stamp <= self.last_written.get(zone, ""):
                continue  # already recorded (restart, or the clock went back)
            rows.append(format_row(minute, zone, accs[zone]))
        if not rows:
            return 0
        path = self.path_for(minute)
        self._repair(path)
        new = not os.path.exists(path) or os.path.getsize(path) == 0
        buf = io.StringIO()
        out = csv.writer(buf, lineterminator="\n")  # quotes a field only if it needs it
        if new:
            out.writerow(CSV_HEADER)
        out.writerows(rows)
        payload = buf.getvalue().encode("utf-8")
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o640)
        try:
            start = os.fstat(fd).st_size
            try:
                # os.write may write only part (e.g. the disk fills up); a
                # torn line here would sit in the middle of the file once the
                # next minute is appended, where start-up repair cannot see it.
                view = memoryview(payload)
                while view:
                    view = view[os.write(fd, view) :]
                os.fsync(fd)
            except OSError:
                with contextlib.suppress(OSError):
                    os.ftruncate(fd, start)
                raise
        finally:
            os.close(fd)
        for r in rows:
            self.last_written[r[1]] = stamp
        return len(rows)

    def prune(self, retention_days: int, now_wall: float) -> list[str]:
        cutoff = dt.datetime.fromtimestamp(now_wall, tz=dt.UTC).date() - dt.timedelta(days=retention_days)
        removed = []
        for path in glob.glob(os.path.join(self.directory, f"{FILE_PREFIX}*.csv")):
            stem = os.path.basename(path)[len(FILE_PREFIX) : -len(".csv")]
            try:
                day = dt.date.fromisoformat(stem)
            except ValueError:
                continue
            if day < cutoff:
                os.unlink(path)
                removed.append(path)
        return removed


@dataclass
class Settings:
    data_dir: str = "/var/lib/dsi/rapl"
    sample_seconds: int = 5
    retention_days: int = 400
    max_plausible_w: float = 400.0

    @property
    def gap_seconds(self) -> float:
        return max(3.0 * self.sample_seconds, 30.0)

    @classmethod
    def from_config(cls, path: str | None) -> Settings:
        cfg = parse_config(path)
        return cls(
            data_dir=cfg.get("RAPL_DATA_DIR", cls.data_dir),
            sample_seconds=cfg_int(cfg, "RAPL_SAMPLE_SECONDS", cls.sample_seconds, 1, 30),
            retention_days=cfg_int(cfg, "RAPL_RETENTION_DAYS", cls.retention_days, 1, 3650),
            max_plausible_w=float(cfg_int(cfg, "RAPL_MAX_PLAUSIBLE_WATTS", int(cls.max_plausible_w), 10, 2000)),
        )


class Logger:
    def __init__(
        self,
        settings: Settings,
        *,
        monotonic: Callable[[], float] = time.monotonic,
        wall: Callable[[], float] = time.time,
        sleep: Callable[[float], None] = time.sleep,
        discover: Callable[[], list[rapl.Domain]] = rapl.discover,
        read: Callable[[rapl.Domain], int] = rapl.read_energy,
    ):
        self.s = settings
        self.monotonic, self.wall, self.sleep = monotonic, wall, sleep
        self.discover, self.read = discover, read
        self.store = CsvStore(settings.data_dir)
        self.agg = MinuteAggregator()
        self.domains: dict[str, rapl.Domain] = {}
        self.prev: dict[str, tuple[int, float]] = {}  # zone -> (energy_uj, monotonic)
        self.missing: set[str] = set()
        self.stop = False
        self.last_discover = -math.inf
        self.last_prune_day = None

    def rediscover(self, now_mono: float) -> None:
        self.last_discover = now_mono
        found = {d.zone: d for d in self.discover()}
        for zone in found.keys() - self.domains.keys():
            if zone in self.missing:
                log(f"rapl-logger: {zone} is back")
                self.missing.discard(zone)
            else:
                log(f"rapl-logger: logging {zone} ({found[zone].label})")
        self.domains.update(found)

    def sample(self) -> None:
        now_mono, now_wall = self.monotonic(), self.wall()
        if now_mono - self.last_discover >= REDISCOVER_SECONDS or not self.domains:
            self.rediscover(now_mono)
        for zone, dom in list(self.domains.items()):
            try:
                cur = self.read(dom)
            except rapl.ReadError as exc:
                if zone not in self.missing:
                    log(f"rapl-logger: {exc}; marking {zone} missing")
                    self.missing.add(zone)
                    if zone in self.prev:
                        self.agg.invalid(zone, dom.label, now_wall)
                self.prev.pop(zone, None)
                del self.domains[zone]
                continue
            prev = self.prev.get(zone)
            self.prev[zone] = (cur, now_mono)
            if prev is None:
                continue
            elapsed = now_mono - prev[1]
            if elapsed > self.s.gap_seconds:
                self.agg.add(zone, dom.label, now_wall, rapl.Interval(0, elapsed, False, "sampling gap"))
                log(f"rapl-logger: {zone}: {elapsed:.0f} s since last sample (gap); interval not attributed")
                continue
            iv = rapl.interval(prev[0], cur, elapsed, dom.max_range_uj, self.s.max_plausible_w)
            if not iv.valid:
                log(f"rapl-logger: {zone}: invalid interval ({iv.reason})")
            self.agg.add(zone, dom.label, now_wall, iv)
        for minute, accs in self.agg.pop_closed(now_wall):
            self._write(minute, accs)
        day = int(now_wall // 86400)
        if day != self.last_prune_day:
            self.last_prune_day = day
            for path in self.store.prune(self.s.retention_days, now_wall):
                log(f"rapl-logger: removed {path} (retention {self.s.retention_days} days)")

    def _write(self, minute: int, accs: dict[str, Acc]) -> None:
        """Write one minute; a write error (disk full) loses that minute, not the logger."""
        try:
            self.store.write_minute(minute, accs)
        except OSError as exc:
            log(f"rapl-logger: could not write {minute_iso(minute)}: {exc}; that minute is not recorded")

    def flush(self) -> None:
        for minute, accs in self.agg.pop_all():
            self._write(minute, accs)

    def run(self, max_samples: int | None = None) -> int:
        self.store.load_last_written(self.wall())
        self.rediscover(self.monotonic())
        if not self.domains:
            log("rapl-logger: no RAPL domains available; nothing to log")
            return 0
        n = 0
        next_tick = self.monotonic()
        while not self.stop:
            self.sample()
            n += 1
            if max_samples is not None and n >= max_samples:
                break
            next_tick += self.s.sample_seconds
            delay = next_tick - self.monotonic()
            if delay < 0:  # we fell behind: re-anchor instead of bursting
                next_tick = self.monotonic()
                delay = 0
            self.sleep(delay)
        self.flush()
        return 0


def main(argv: list[str] | None = None) -> int:
    import argparse

    ap = argparse.ArgumentParser(prog="dsi-rapl-logger", description="Log RAPL CPU energy (not wall power).")
    sub = ap.add_subparsers(dest="cmd", required=True)
    run = sub.add_parser("run", help="run the logger (systemd service)")
    run.add_argument("--config", default="/etc/dsi/monitoring.conf")
    run.add_argument("--data-dir")
    dom = sub.add_parser("domains", help="list RAPL domains")
    dom.add_argument("--config", default="/etc/dsi/monitoring.conf")
    args = ap.parse_args(argv)

    if args.cmd == "domains":
        domains = rapl.discover()
        if not domains:
            print("no RAPL domains (unsupported CPU, kernel without powercap, or not root)")
            return 0
        for d in domains:
            print(f"{d.zone:20} {d.label:28} max_range={d.max_range_uj} uJ")
        return 0

    settings = Settings.from_config(args.config)
    if args.data_dir:
        settings.data_dir = args.data_dir
    logger = Logger(settings)

    def _stop(signum, _frame):
        logger.stop = True

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    return logger.run()
