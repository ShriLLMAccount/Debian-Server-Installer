"""RAPL logger: aggregation, wrap, resets, disappearance, gaps, CSV integrity."""

from __future__ import annotations

import os

import pytest
from dsi import rapl
from dsi.rapl_logger import CSV_HEADER, Acc, CsvStore, Logger, MinuteAggregator, Settings, format_row, minute_iso

W0 = 1_798_761_600  # 2027-01-01T00:00:00Z


def run_trace(trace, tmp_path, name, **kw):
    t = trace(name, **kw)
    s = Settings(data_dir=str(tmp_path / "rapl"), sample_seconds=5, max_plausible_w=400)
    lg = Logger(s, monotonic=t.monotonic, wall=t.wall, sleep=t.sleep, discover=t.discover, read=t.read)
    lg.run(max_samples=len(t.samples))
    return lg


def by_minute(rows):
    return {(r["minute_utc"], r["domain"]): r for r in rows}


def test_steady_15w_minutes(trace, tmp_path, csv_rows):
    run_trace(trace, tmp_path, "intel-steady-15w.csv")
    rows = csv_rows(tmp_path / "rapl")
    assert [r["minute_utc"] for r in rows] == [minute_iso(W0), minute_iso(W0 + 60), minute_iso(W0 + 120)]
    for r in rows:
        assert float(r["avg_w"]) == pytest.approx(15.0, abs=1e-6)
        assert float(r["elapsed_s"]) == pytest.approx(60.0)
        assert r["invalid"] == "0"
        assert float(r["coverage"]) == pytest.approx(1.0)
    total_j = sum(float(r["energy_j"]) for r in rows)
    assert total_j == pytest.approx(15.0 * 180)


def test_amd_wrap_is_counted_once(trace, tmp_path, csv_rows):
    run_trace(trace, tmp_path, "amd-wrap.csv")
    rows = csv_rows(tmp_path / "rapl")
    assert len(rows) == 1
    assert float(rows[0]["avg_w"]) == pytest.approx(100.0)
    assert float(rows[0]["energy_j"]) == pytest.approx(100.0 * 60)
    assert rows[0]["invalid"] == "0"


def test_counter_reset_interval_is_rejected(trace, tmp_path, csv_rows):
    run_trace(trace, tmp_path, "counter-reset.csv")
    (row,) = csv_rows(tmp_path / "rapl")
    assert row["invalid"] == "1"
    # Two valid 5 s intervals at 15 W around the reset; the reset interval is dropped.
    assert float(row["elapsed_s"]) == pytest.approx(10.0)
    assert float(row["avg_w"]) == pytest.approx(15.0)


def test_sensor_disappearance_and_return(trace, tmp_path, csv_rows, capsys):
    lg = run_trace(trace, tmp_path, "sensor-disappears.csv")
    (row,) = csv_rows(tmp_path / "rapl")
    err = capsys.readouterr().err
    assert "marking intel-rapl:0 missing" in err
    assert "is back" in err
    # Valid: 0-5 s and 30-35 s only; the read after the return re-baselines.
    assert float(row["elapsed_s"]) == pytest.approx(10.0)
    assert float(row["avg_w"]) == pytest.approx(15.0)
    assert int(row["invalid"]) == 1
    assert "intel-rapl:0" not in lg.missing


def test_sampling_gap_not_attributed(trace, tmp_path, csv_rows):
    run_trace(trace, tmp_path, "sampling-gap.csv")
    rows = by_minute(csv_rows(tmp_path / "rapl"))
    first = rows[(minute_iso(W0), "intel-rapl:0")]
    assert float(first["elapsed_s"]) == pytest.approx(5.0)
    gap_minute = rows[(minute_iso(W0 + 120), "intel-rapl:0")]
    assert int(gap_minute["invalid"]) == 1
    assert float(gap_minute["elapsed_s"]) == pytest.approx(5.0)  # 125->130 s only
    assert (minute_iso(W0 + 60), "intel-rapl:0") not in rows  # nothing measured in minute 1


def test_interval_split_across_minute_boundary():
    agg = MinuteAggregator()
    iv = rapl.Interval(energy_uj=100_000_000, elapsed_s=10.0, valid=True)  # 10 W
    agg.add("z", "pkg", W0 + 63, iv)  # covers W0+53 .. W0+63
    (m0, a0), (m1, a1) = agg.pop_all()
    assert (m0, m1) == (W0, W0 + 60)
    assert a0["z"].elapsed_s == pytest.approx(7.0)
    assert a1["z"].elapsed_s == pytest.approx(3.0)
    assert a0["z"].energy_uj + a1["z"].energy_uj == pytest.approx(100_000_000)
    assert a1["z"].samples == 1 and a0["z"].samples == 0


def test_restart_does_not_duplicate_minutes(trace, tmp_path, csv_rows):
    run_trace(trace, tmp_path, "intel-steady-15w.csv")
    # A second process replays the same period (e.g. restart + clock step back).
    run_trace(trace, tmp_path, "intel-steady-15w.csv")
    rows = csv_rows(tmp_path / "rapl")
    keys = [(r["minute_utc"], r["domain"]) for r in rows]
    assert len(keys) == len(set(keys)) == 3


def test_torn_last_line_is_repaired(tmp_path):
    store = CsvStore(str(tmp_path))
    acc = Acc("package-0", energy_uj=900_000_000, elapsed_s=60, samples=12)
    store.write_minute(W0, {"intel-rapl:0": acc})
    path = store.path_for(W0)
    with open(path, "a") as f:
        f.write("2027-01-01T00:01:00Z,intel-rapl:0,pack")  # crash mid-write
    store2 = CsvStore(str(tmp_path))
    store2.load_last_written(W0 + 120)
    store2.write_minute(W0 + 60, {"intel-rapl:0": acc})
    lines = open(path).read().splitlines()
    assert lines[0] == ",".join(CSV_HEADER)
    assert len(lines) == 3
    assert all(len(line.split(",")) == len(CSV_HEADER) for line in lines)


def test_short_write_is_completed(tmp_path, monkeypatch):
    """os.write may write only part of the payload; the rest must follow."""
    store = CsvStore(str(tmp_path))
    real_write = os.write

    def short_write(fd, data):
        return real_write(fd, bytes(data[:7]))

    monkeypatch.setattr(os, "write", short_write)
    store.write_minute(W0, {"intel-rapl:0": Acc("package-0", 1e6, 60, 12)})
    monkeypatch.setattr(os, "write", real_write)
    lines = open(store.path_for(W0)).read().splitlines()
    assert lines[0] == ",".join(CSV_HEADER)
    assert len(lines) == 2 and len(lines[1].split(",")) == len(CSV_HEADER)


def test_disk_full_mid_write_leaves_no_torn_line(tmp_path, monkeypatch):
    store = CsvStore(str(tmp_path))
    acc = Acc("package-0", 1e6, 60, 12)
    store.write_minute(W0, {"intel-rapl:0": acc})
    path = store.path_for(W0)
    before = open(path, "rb").read()
    real_write = os.write
    calls = {"n": 0}

    def fill_disk(fd, data):
        calls["n"] += 1
        if calls["n"] == 1:
            return real_write(fd, bytes(data[:10]))  # what fitted
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(os, "write", fill_disk)
    with pytest.raises(OSError):
        store.write_minute(W0 + 60, {"intel-rapl:0": acc})
    monkeypatch.setattr(os, "write", real_write)
    assert open(path, "rb").read() == before  # rolled back to whole lines
    store.write_minute(W0 + 120, {"intel-rapl:0": acc})  # the next minute still lands cleanly
    lines = open(path).read().splitlines()
    assert [ln.split(",")[0] for ln in lines[1:]] == [minute_iso(W0), minute_iso(W0 + 120)]


def test_logger_survives_a_write_error(trace, tmp_path, csv_rows, capsys, monkeypatch):
    def broken(self, minute, accs):
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(CsvStore, "write_minute", broken)
    run_trace(trace, tmp_path, "intel-steady-15w.csv")  # must not raise
    assert "is not recorded" in capsys.readouterr().err


def test_label_with_a_comma_keeps_the_columns(tmp_path):
    import csv

    store = CsvStore(str(tmp_path))
    store.write_minute(W0, {"intel-rapl:0": Acc("odd,label", 1e6, 60, 12)})
    rows = list(csv.reader(open(store.path_for(W0), newline="")))
    assert rows[0] == CSV_HEADER
    assert len(rows[1]) == len(CSV_HEADER) and rows[1][2] == "odd,label"


def test_foreign_header_is_quarantined(tmp_path):
    store = CsvStore(str(tmp_path))
    path = store.path_for(W0)
    with open(path, "w") as f:
        f.write("garbage\n1,2,3\n")
    store.write_minute(W0, {"intel-rapl:0": Acc("package-0", 1e6, 60, 12)})
    assert open(path).readline().strip() == ",".join(CSV_HEADER)
    assert any(p.name.startswith(os.path.basename(path) + ".corrupt-") for p in tmp_path.iterdir())


def test_daily_files_and_retention(tmp_path):
    store = CsvStore(str(tmp_path))
    acc = Acc("package-0", 1e6, 60, 12)
    for day in range(5):
        store.write_minute(W0 + day * 86400, {"intel-rapl:0": acc})
    assert len(list(tmp_path.glob("rapl-*.csv"))) == 5
    removed = store.prune(retention_days=2, now_wall=W0 + 4 * 86400)
    assert len(removed) == 2
    assert sorted(p.name for p in tmp_path.glob("rapl-*.csv")) == [
        "rapl-2027-01-03.csv",
        "rapl-2027-01-04.csv",
        "rapl-2027-01-05.csv",
    ]


def test_minute_with_only_invalid_intervals_is_recorded():
    row = format_row(W0, "intel-rapl:0", Acc("package-0", invalid=3))
    assert row[5] == ""  # no average without measured time
    assert row[7] == "3"
    assert row[8] == "0.000"


def test_no_domains_exits_cleanly(tmp_path, capsys):
    s = Settings(data_dir=str(tmp_path))
    lg = Logger(s, discover=lambda: [], sleep=lambda _s: None)
    assert lg.run(max_samples=3) == 0
    assert "no RAPL domains" in capsys.readouterr().err
    assert list(tmp_path.glob("rapl-*.csv")) == []


def test_flush_on_stop_writes_partial_minute(trace, tmp_path, csv_rows):
    t = trace("intel-steady-15w.csv")
    s = Settings(data_dir=str(tmp_path), sample_seconds=5)
    lg = Logger(s, monotonic=t.monotonic, wall=t.wall, sleep=t.sleep, discover=t.discover, read=t.read)
    lg.run(max_samples=4)  # 3 intervals = 15 s of the first minute
    (row,) = csv_rows(tmp_path)
    assert float(row["elapsed_s"]) == pytest.approx(15.0)
    assert float(row["coverage"]) == pytest.approx(0.25)


def test_settings_from_config_clamps(tmp_path):
    conf = tmp_path / "m.conf"
    conf.write_text("RAPL_SAMPLE_SECONDS=999\nRAPL_RETENTION_DAYS=0\nRAPL_DATA_DIR=/x\nRAPL_MAX_PLAUSIBLE_WATTS=abc\n")
    s = Settings.from_config(str(conf))
    assert s.sample_seconds == 30
    assert s.retention_days == 1
    assert s.data_dir == "/x"
    assert s.max_plausible_w == 400.0
