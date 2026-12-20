"""Daily, weekly and monthly summaries of RAPL minute records.

All figures are CPU energy as reported by RAPL — not wall power. "coverage"
is the share of the period for which valid measurements exist; averages are
energy divided by *measured* time, never extrapolated with a fixed overhead.
"""

from __future__ import annotations

import csv
import datetime as dt
import glob
import json
import os
from dataclasses import asdict, dataclass

from .rapl_logger import CSV_HEADER, FILE_PREFIX

PERIODS = ("daily", "weekly", "monthly")


@dataclass
class Summary:
    period: str
    key: str
    domain: str
    label: str
    energy_wh: float = 0.0
    measured_h: float = 0.0
    avg_w: float | None = None
    max_minute_w: float | None = None
    minutes: int = 0
    invalid_samples: int = 0
    coverage: float = 0.0


def period_key(minute: dt.datetime, period: str) -> str:
    if period == "daily":
        return minute.strftime("%Y-%m-%d")
    if period == "weekly":
        iso = minute.isocalendar()
        return f"{iso[0]}-W{iso[1]:02d}"
    if period == "monthly":
        return minute.strftime("%Y-%m")
    raise ValueError(period)


def period_bounds(key: str, period: str) -> tuple[dt.datetime, dt.datetime]:
    utc = dt.UTC
    if period == "daily":
        start = dt.datetime.fromisoformat(key).replace(tzinfo=utc)
        return start, start + dt.timedelta(days=1)
    if period == "weekly":
        year, week = key.split("-W")
        start = dt.datetime.fromisocalendar(int(year), int(week), 1).replace(tzinfo=utc)
        return start, start + dt.timedelta(days=7)
    year, month = (int(x) for x in key.split("-"))
    start = dt.datetime(year, month, 1, tzinfo=utc)
    end = dt.datetime(year + (month == 12), month % 12 + 1, 1, tzinfo=utc)
    return start, end


def read_records(data_dir: str) -> tuple[list[dict], int]:
    """Return (valid rows, number of malformed rows skipped)."""
    rows, bad = [], 0
    for path in sorted(glob.glob(os.path.join(data_dir, f"{FILE_PREFIX}*.csv"))):
        with open(path, newline="", encoding="utf-8", errors="replace") as f:
            reader = csv.reader(f)
            header = next(reader, None)
            if header != CSV_HEADER:
                bad += 1
                continue
            for raw in reader:
                if len(raw) != len(CSV_HEADER):
                    bad += 1
                    continue
                row = dict(zip(CSV_HEADER, raw, strict=False))
                try:
                    row["_minute"] = dt.datetime.strptime(row["minute_utc"], "%Y-%m-%dT%H:%M:%SZ").replace(
                        tzinfo=dt.UTC
                    )
                    row["_energy_j"] = float(row["energy_j"])
                    row["_elapsed_s"] = float(row["elapsed_s"])
                    row["_invalid"] = int(row["invalid"])
                except (ValueError, KeyError):
                    bad += 1
                    continue
                if row["_energy_j"] < 0 or not 0 <= row["_elapsed_s"] <= 61:
                    bad += 1
                    continue
                rows.append(row)
    return rows, bad


def summarize(rows: list[dict], period: str, now: dt.datetime | None = None) -> list[Summary]:
    now = now or dt.datetime.now(tz=dt.UTC)
    out: dict[tuple[str, str], Summary] = {}
    seen: set[tuple[str, str]] = set()
    for row in rows:
        ident = (row["domain"], row["minute_utc"])
        if ident in seen:  # tolerate duplicated minutes from manual edits
            continue
        seen.add(ident)
        key = period_key(row["_minute"], period)
        s = out.setdefault((key, row["domain"]), Summary(period, key, row["domain"], row["label"]))
        s.energy_wh += row["_energy_j"] / 3600.0
        s.measured_h += row["_elapsed_s"] / 3600.0
        s.minutes += 1
        s.invalid_samples += row["_invalid"]
        if row["_elapsed_s"] > 0:
            w = row["_energy_j"] / row["_elapsed_s"]
            s.max_minute_w = w if s.max_minute_w is None else max(s.max_minute_w, w)
    for (key, _), s in out.items():
        start, end = period_bounds(key, period)
        span_h = (min(end, max(now, start)) - start).total_seconds() / 3600.0
        s.avg_w = s.energy_wh / s.measured_h if s.measured_h > 0 else None
        s.coverage = min(s.measured_h / span_h, 1.0) if span_h > 0 else 0.0
    return sorted(out.values(), key=lambda s: (s.key, s.domain))


def render_table(summaries: list[Summary], bad: int) -> str:
    lines = ["RAPL CPU energy (processor estimate; NOT wall/AC power)"]
    if not summaries:
        lines.append("no records yet")
    else:
        lines.append(
            f"{'period':12} {'domain':16} {'label':22} {'energy Wh':>10} {'avg W':>8} {'max W':>8} {'coverage':>9}"
        )
        for s in summaries:
            avg = f"{s.avg_w:.2f}" if s.avg_w is not None else "-"
            mx = f"{s.max_minute_w:.2f}" if s.max_minute_w is not None else "-"
            lines.append(
                f"{s.key:12} {s.domain:16} {s.label:22} {s.energy_wh:10.3f} {avg:>8} {mx:>8} {s.coverage * 100:8.1f}%"
            )
    if bad:
        lines.append(f"warning: {bad} malformed record(s) skipped")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    import argparse

    from .common import parse_config

    ap = argparse.ArgumentParser(prog="dsi-power-summary", description=__doc__.splitlines()[0])
    ap.add_argument("--period", choices=PERIODS, default="daily")
    ap.add_argument("--config", default="/etc/dsi/monitoring.conf")
    ap.add_argument("--data-dir")
    ap.add_argument("--last", type=int, default=0, help="show only the last N periods")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)
    data_dir = args.data_dir or parse_config(args.config).get("RAPL_DATA_DIR", "/var/lib/dsi/rapl")
    rows, bad = read_records(data_dir)
    summaries = summarize(rows, args.period)
    if args.last > 0:
        keys = sorted({s.key for s in summaries})[-args.last :]
        summaries = [s for s in summaries if s.key in keys]
    if args.json:
        print(
            json.dumps(
                {
                    "note": "RAPL CPU energy, not wall power",
                    "period": args.period,
                    "malformed_records": bad,
                    "summaries": [asdict(s) for s in summaries],
                },
                indent=2,
            )
        )
    else:
        print(render_table(summaries, bad))
    return 0
