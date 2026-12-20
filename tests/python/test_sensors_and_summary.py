"""Sensor discovery on simulated machines, monitoring snapshots, summaries."""

from __future__ import annotations

import datetime as dt
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest
from dsi import power_summary, sensors, sysmon
from dsi.rapl_logger import Acc, CsvStore

UTC = dt.UTC


def test_macbook_sensors(machine):
    machine("macbookpro11-5")
    cpu = sensors.cpu_package_temp()
    assert (cpu.chip, cpu.label, cpu.value, cpu.source) == ("coretemp", "Package id 0", 48.0, "package")
    assert [g.chip for g in sensors.gpu_temps()] == ["radeon"]
    bat = sensors.battery_temp("auto")
    assert (bat.chip, bat.label, bat.value) == ("applesmc", "TB0T", 30.0)
    fans = {f["fan"]: f for f in sensors.fans()}
    assert fans["fan1"]["max"] == 6156 and fans["fan2"]["max"] == 5700
    assert sensors.ac_online() is True


def test_hp_8440p_falls_back_to_hottest_core(machine):
    machine("hp-8440p")
    cpu = sensors.cpu_package_temp()
    assert cpu.source == "core-max"
    assert cpu.value == 54.0


def test_cpu_critical_temperature(machine):
    machine("macbookpro11-5")
    assert sensors.cpu_critical_temp() == 100.0
    machine("hp-8440p")  # no package sensor: the cores' TjMax
    assert sensors.cpu_critical_temp() == 105.0
    machine("thinkpad-amd")  # not exposed
    assert sensors.cpu_critical_temp() is None


def test_amd_tctl(machine):
    machine("thinkpad-amd")
    cpu = sensors.cpu_package_temp()
    assert (cpu.chip, cpu.label) == ("k10temp", "Tctl")
    bat = sensors.battery_temp("auto")
    assert (bat.chip, bat.value) == ("power_supply", 30.1)


def test_tdie_preferred_over_tctl(machine):
    root = machine("thinkpad-amd")
    hw = root / "sys/class/hwmon/hwmon0"
    (hw / "temp2_label").write_text("Tdie\n")
    (hw / "temp2_input").write_text("45000\n")
    assert sensors.cpu_package_temp().label == "Tdie"


def test_invalid_sentinel_values_are_ignored(machine):
    root = machine("macbookpro11-5")
    (root / "sys/class/hwmon/hwmon1/temp1_input").write_text("-128000\n")  # package sentinel
    cpu = sensors.cpu_package_temp()
    assert cpu.source == "core-max"  # falls back, never reports -128 C


def test_battery_selector_label_and_chip(machine):
    machine("macbookpro11-5")
    assert sensors.battery_temp("label:TB2T").value == 28.0
    assert sensors.battery_temp("chip:applesmc:TB1T").value == 29.0
    assert sensors.battery_temp("chip:bogus") is None
    assert sensors.battery_temp("none") is None


def test_no_sensors_at_all(machine):
    machine("qemu-vm")
    assert sensors.cpu_package_temp() is None
    assert sensors.fans() == []
    assert sensors.batteries() == []


def test_meminfo_and_uptime(tmp_path, monkeypatch):
    proc = tmp_path / "proc"
    proc.mkdir()
    (proc / "meminfo").write_text(
        "MemTotal:       16000000 kB\nMemAvailable:    4000000 kB\nSwapTotal:       1000000 kB\nSwapFree:         750000 kB\n"
    )
    (proc / "uptime").write_text("3600.50 100.0\n")
    monkeypatch.setenv("DSI_PROC_ROOT", str(tmp_path))
    m = sysmon.meminfo()
    assert m["mem_used_pct"] == 75.0
    assert m["swap_used_pct"] == 25.0
    assert sysmon.uptime_s() == 3600.5


def test_snapshot_is_json_and_appended(machine, tmp_path):
    machine("macbookpro11-5")
    snap = sysmon.snapshot({"SMART": "false", "RAPL_DATA_DIR": str(tmp_path / "none")})
    path = sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    lines = open(path).read().splitlines()
    assert len(lines) == 2
    assert json.loads(lines[0])["cpu_temp"]["value"] == 48.0
    assert "Package id 0" in sysmon.render(snap)


def _snap(tmp_path):
    return sysmon.snapshot({"SMART": "false", "RAPL_DATA_DIR": str(tmp_path / "none")})


def test_snapshot_disk_full_mid_write_leaves_no_torn_line(machine, tmp_path, monkeypatch):
    machine("macbookpro11-5")
    snap = _snap(tmp_path)
    path = sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    before = open(path, "rb").read()
    real_write = os.write
    calls = {"n": 0}

    def fill_disk(fd, data):
        calls["n"] += 1
        if calls["n"] == 1:
            return real_write(fd, bytes(data[:25]))  # what fitted
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(os, "write", fill_disk)
    with pytest.raises(OSError):
        sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    monkeypatch.setattr(os, "write", real_write)
    assert open(path, "rb").read() == before  # cut back to whole lines
    sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    lines = open(path).read().splitlines()
    assert len(lines) == 2 and all(json.loads(ln)["time_utc"] for ln in lines)


def test_snapshot_drops_a_partial_line_left_by_a_crash(machine, tmp_path, capsys):
    machine("macbookpro11-5")
    snap = _snap(tmp_path)
    path = sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    with open(path, "a") as f:
        f.write('{"time_utc":"2026-')  # power lost mid-line
    sysmon.append_snapshot(str(tmp_path / "mon"), snap)
    lines = open(path).read().splitlines()
    assert len(lines) == 2 and all(json.loads(ln)["time_utc"] for ln in lines)
    assert "dropped a partial last line (18 bytes)" in capsys.readouterr().err


def test_snapshot_write_error_is_reported_without_traceback(machine, tmp_path, capsys):
    machine("macbookpro11-5")
    data = tmp_path / "mon"
    data.write_text("a file where the data directory should be")
    conf = tmp_path / "monitoring.conf"
    conf.write_text(f"DATA_DIR={data}\nSMART=false\nRAPL_DATA_DIR={tmp_path / 'none'}\n")
    assert sysmon.main(["snapshot", "--config", str(conf)]) == 1
    assert "dsi-sysmon: snapshot not recorded:" in capsys.readouterr().err


def _write_minutes(directory, start, minutes, watts, zone="intel-rapl:0"):
    store = CsvStore(str(directory))
    for i in range(minutes):
        store.write_minute(start + 60 * i, {zone: Acc("package-0", watts * 60 * 1e6, 60.0, 12)})


def test_daily_summary_and_coverage(tmp_path):
    day = int(dt.datetime(2027, 1, 1, tzinfo=UTC).timestamp())
    _write_minutes(tmp_path, day, 720, 10.0)  # 12 h at 10 W
    rows, bad = power_summary.read_records(str(tmp_path))
    (s,) = power_summary.summarize(rows, "daily", now=dt.datetime(2027, 1, 5, tzinfo=UTC))
    assert bad == 0
    assert s.key == "2027-01-01"
    assert s.energy_wh == pytest.approx(120.0)
    assert s.avg_w == pytest.approx(10.0)
    assert s.coverage == pytest.approx(0.5)


def test_weekly_and_monthly_keys(tmp_path):
    _write_minutes(tmp_path, int(dt.datetime(2027, 1, 31, 23, 59, tzinfo=UTC).timestamp()), 2, 5.0)
    rows, _ = power_summary.read_records(str(tmp_path))
    monthly = power_summary.summarize(rows, "monthly", now=dt.datetime(2027, 3, 1, tzinfo=UTC))
    assert [s.key for s in monthly] == ["2027-01", "2027-02"]
    weekly = power_summary.summarize(rows, "weekly", now=dt.datetime(2027, 3, 1, tzinfo=UTC))
    assert [s.key for s in weekly] == ["2027-W04", "2027-W05"]


def test_current_period_coverage_uses_elapsed_time(tmp_path):
    start = int(dt.datetime(2027, 1, 1, tzinfo=UTC).timestamp())
    _write_minutes(tmp_path, start, 60, 10.0)
    rows, _ = power_summary.read_records(str(tmp_path))
    (s,) = power_summary.summarize(rows, "daily", now=dt.datetime(2027, 1, 1, 2, 0, tzinfo=UTC))
    assert s.coverage == pytest.approx(0.5)  # 1 h measured of 2 h elapsed


def test_malformed_rows_are_skipped_and_counted(tmp_path):
    _write_minutes(tmp_path, int(dt.datetime(2027, 1, 1, tzinfo=UTC).timestamp()), 3, 10.0)
    path = next(tmp_path.glob("rapl-*.csv"))
    with open(path, "a") as f:
        f.write("not,a,valid,row\n")
        f.write("2027-01-01T00:05:00Z,intel-rapl:0,package-0,-5,60,1,1,0,1\n")  # negative energy
    rows, bad = power_summary.read_records(str(tmp_path))
    assert len(rows) == 3
    assert bad == 2


def test_summary_table_states_cpu_not_wall_power():
    assert "NOT wall" in power_summary.render_table([], 0)


@pytest.mark.skipif(shutil.which("stress-ng") is None, reason="stress-ng not installed")
def test_real_stress_ng_short_run_with_simulated_sensors(machine, tmp_path):
    """Container tier: real stress-ng process, simulated (static) sensors."""
    root = machine("macbookpro11-5")
    out = tmp_path / "out"
    tool = Path(__file__).resolve().parents[2] / "bin" / "dsi-thermal-test"
    proc = subprocess.run(
        [
            str(tool),
            "--config",
            "/dev/null",
            "--duration",
            "12s",
            "--workers",
            "2",
            "--load",
            "20",
            "--sample-seconds",
            "1",
            "--out-dir",
            str(out),
            "--yes",
        ],
        capture_output=True,
        text=True,
        timeout=90,
        env={"DSI_SYSFS_ROOT": str(root), "PATH": "/usr/bin:/bin"},
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    summary = json.loads(next(out.glob("thermal-*.json")).read_text())
    assert summary["outcome"] == "completed", summary["reason"]
    assert summary["stress_ng_returncode"] == 0
    assert summary["samples"] >= 10
    # No stress-ng worker may survive the test.
    left = subprocess.run(["pgrep", "-f", "stress-ng --cpu 2 --cpu-load 20"], capture_output=True, check=False)
    assert left.returncode == 1
