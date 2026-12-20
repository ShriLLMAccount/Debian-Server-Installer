"""Thermal stress test: every cut-off and failure path, with simulated sensors."""

from __future__ import annotations

import csv

import pytest
from dsi import thermal_stress as ts
from dsi.thermal_stress import Options, Sample


def S(cpu=60.0, bat=30.0, ac=True, gpu=50.0, fans=None, src="coretemp:Package id 0:package"):  # noqa: N802
    return Sample(
        cpu_c=cpu,
        cpu_source=src if cpu is not None else None,
        battery_c=bat,
        battery_label="applesmc:TB0T" if bat is not None else None,
        gpu_c=gpu,
        fans=fans if fans is not None else {"applesmc:fan1": 3000, "applesmc:fan2": 3000},
        ac=ac,
    )


class FakeWorkload:
    def __init__(self, exit_after=None, rc=0):
        self.polls = 0
        self.exit_after, self.rc = exit_after, rc
        self.stopped = False

    def poll(self):
        self.polls += 1
        if self.exit_after is not None and self.polls >= self.exit_after:
            return self.rc
        return None

    def stop(self):
        self.stopped = True
        return self.rc if self.exit_after is not None else -15


class Clock:
    def __init__(self):
        self.t = 0.0

    def monotonic(self):
        return self.t

    def wall(self):
        return 1_798_761_600 + self.t

    def sleep(self, s):
        self.t += s


def run(samples, opts=None, workload=None, has_battery=True, csv_path=None, stop_after=None):
    opts = opts or Options(duration_s=60, workers=8, sample_s=2, cpu_cutoff_c=90, battery_cutoff_c=45)
    seq = iter(samples)
    last = {"s": None}

    def read():
        try:
            last["s"] = next(seq)
        except StopIteration:
            pass
        return last["s"]

    clock = Clock()
    wl = workload or FakeWorkload()
    calls = {"n": 0}

    def stop_flag():
        calls["n"] += 1
        return stop_after is not None and calls["n"] >= stop_after

    res = ts.run_test(
        opts,
        read,
        lambda: wl,
        has_battery=has_battery,
        monotonic=clock.monotonic,
        wall=clock.wall,
        sleep=clock.sleep,
        csv_path=csv_path,
        stop_flag=stop_flag,
    )
    return res, wl


def test_completes_when_workload_finishes_after_duration():
    # 60 s at 2 s sampling: the workload reports success on the 30th poll.
    res, wl = run([S()] * 40, workload=FakeWorkload(exit_after=30, rc=0))
    assert res.outcome == "completed"
    assert res.passed and res.exit_code == ts.EXIT_OK
    assert wl.stopped
    assert res.summary["cpu"]["max"] == 60.0
    assert res.summary["stress_ng_returncode"] == 0


def test_cpu_cutoff_stops_workload():
    res, wl = run([S(60), S(70), S(85), S(90.0), S(60)])
    assert res.outcome == "cpu_cutoff"
    assert not res.passed and res.exit_code == ts.EXIT_STOPPED
    assert wl.stopped
    assert res.summary["cpu"]["max"] == 90.0
    assert res.summary["samples"] == 3


def test_battery_cutoff_stops_workload():
    res, wl = run([S(), S(bat=40), S(bat=45.2)])
    assert res.outcome == "battery_cutoff"
    assert wl.stopped
    assert "45.2" in res.reason


def test_cpu_sensor_disappearing_stops_after_limit():
    res, wl = run([S(), S(cpu=None), S(cpu=None), S()])
    assert res.outcome == "sensor_invalid"
    assert wl.stopped
    assert res.summary["samples"] == ts.INVALID_LIMIT


def test_single_invalid_reading_is_tolerated():
    res, _ = run([S(), S(cpu=None), S(), S(cpu=95)])
    assert res.outcome == "cpu_cutoff"


def test_battery_sensor_disappearing_stops():
    res, _ = run([S(), S(bat=None), S(bat=None)])
    assert res.outcome == "sensor_invalid"


def test_ac_lost_stops():
    res, wl = run([S(), S(ac=False)])
    assert res.outcome == "ac_lost"
    assert wl.stopped


def test_ac_state_unreadable_counts_as_invalid():
    res, _ = run([S(), S(ac=None), S(ac=None)])
    assert res.outcome == "sensor_invalid"


def test_workload_failure_is_reported():
    res, _ = run([S()] * 10, workload=FakeWorkload(exit_after=3, rc=2))
    assert res.outcome == "workload_failed"
    assert res.summary["stress_ng_returncode"] == 2


def test_workload_exiting_early_is_not_a_pass():
    res, _ = run([S()] * 10, workload=FakeWorkload(exit_after=3, rc=0))
    assert res.outcome == "workload_exited"
    assert not res.passed


def test_workload_hang_times_out():
    res, wl = run([S()] * 100)  # never exits
    assert res.outcome == "workload_timeout"
    assert wl.stopped


def test_signal_interrupts_and_cleans_up():
    res, wl = run([S()] * 10, stop_after=2)
    assert res.outcome == "interrupted"
    assert wl.stopped


def test_cleanup_runs_when_reader_raises():
    wl = FakeWorkload()

    def boom():
        raise RuntimeError("sensor driver crashed")

    first = {"done": False}

    def read():
        if not first["done"]:
            first["done"] = True
            return S()
        return boom()

    with pytest.raises(RuntimeError):
        ts.run_test(Options(duration_s=60, workers=1), read, lambda: wl, has_battery=True, sleep=lambda s: None)
    assert wl.stopped


@pytest.mark.parametrize(
    ("first", "expect"),
    [
        (S(cpu=None), "no valid CPU temperature"),
        (S(cpu=86.0), "CPU already at"),
        (S(bat=None), "no valid battery temperature"),
        (S(bat=43.0), "battery already at"),
        (S(ac=False), "not on AC power"),
        (S(ac=None), "cannot be read"),
    ],
)
def test_preflight_refusals_never_start_workload(first, expect):
    started = {"n": 0}

    def start():
        started["n"] += 1
        return FakeWorkload()

    res = ts.run_test(Options(duration_s=60, workers=1), lambda: first, start, has_battery=True)
    assert res.outcome == "preflight_refused"
    assert res.exit_code == ts.EXIT_PREFLIGHT
    assert expect in res.reason
    assert started["n"] == 0


def test_machine_without_battery_skips_battery_and_ac_checks():
    res, _ = run([S(bat=None, ac=None)] * 40, has_battery=False, workload=FakeWorkload(exit_after=30))
    assert res.outcome == "completed"
    assert res.summary["battery"] is None
    assert res.summary["ac_always_online"] is None


def test_battery_sensor_none_disables_battery_cutoff():
    opts = Options(duration_s=60, workers=1, battery_sensor="none")
    res, _ = run([S(bat=None)] * 40, opts=opts, workload=FakeWorkload(exit_after=30))
    assert res.outcome == "completed"


def test_no_ac_requirement():
    opts = Options(duration_s=60, workers=1, require_ac=False)
    res, _ = run([S(ac=False)] * 40, opts=opts, workload=FakeWorkload(exit_after=30))
    assert res.outcome == "completed"


def test_core_max_fallback_is_flagged():
    res, _ = run([S(src="coretemp:Core 2:core-max")] * 40, workload=FakeWorkload(exit_after=30))
    assert "hottest core" in res.summary["warning"]


def test_csv_log_is_written(tmp_path):
    path = tmp_path / "t.csv"
    run([S(60), S(61), S(92)], csv_path=str(path))
    rows = list(csv.DictReader(open(path)))
    assert [r["cpu_c"] for r in rows] == ["61.0", "92.0"]
    assert rows[0]["fans"] == "applesmc:fan1=3000;applesmc:fan2=3000"


def test_macbook_reference_cutoffs_from_profile_config(tmp_path):
    conf = tmp_path / "thermal.conf"
    conf.write_text("CPU_CUTOFF_C=90\nBATTERY_CUTOFF_C=45\nREQUIRE_AC=true\nSAMPLE_SECONDS=2\n")

    class A:
        duration = "3h"
        workers = 8
        load = 100
        cpu_cutoff = battery_cutoff = battery_sensor = sample_seconds = out_dir = None
        no_require_ac = False
        yes = True

    opts = ts.options_from(A, ts.parse_config(str(conf)))
    assert (opts.cpu_cutoff_c, opts.battery_cutoff_c, opts.require_ac, opts.duration_s) == (90, 45, True, 10800)


@pytest.mark.parametrize(("text", "secs"), [("600", 600), ("10m", 600), ("3h", 10800), ("45s", 45)])
def test_parse_duration(text, secs):
    assert ts.parse_duration(text) == secs


def test_option_validation():
    errs = Options(duration_s=5, workers=0, load_pct=0, cpu_cutoff_c=200, battery_cutoff_c=10, sample_s=0).validate()
    assert len(errs) == 6


@pytest.mark.parametrize(("secs", "ok"), [(1, True), (5, True), (6, False), (60, False)])
def test_sample_interval_is_short_enough_for_the_cutoff(secs, ok):
    errs = Options(duration_s=60, workers=1, sample_s=secs).validate()
    assert (errs == []) is ok


def _crit_sample(crit):
    s = S()
    s.cpu_crit_c = crit
    return s


@pytest.mark.parametrize(
    ("cutoff", "crit", "refused"),
    [(90, 100.0, False), (95, 100.0, False), (96, 100.0, True), (100, 100.0, True), (105, None, False)],
)
def test_cutoff_must_stay_below_the_cpu_critical_temperature(cutoff, crit, refused):
    started = {"n": 0}

    def start():
        started["n"] += 1
        return FakeWorkload(exit_after=30)

    opts = Options(duration_s=60, workers=1, cpu_cutoff_c=cutoff)
    res = ts.run_test(opts, lambda: _crit_sample(crit), start, has_battery=True, sleep=lambda s: None)
    if refused:
        assert res.outcome == "preflight_refused"
        assert "critical temperature" in res.reason
        assert started["n"] == 0
    else:
        assert res.outcome != "preflight_refused"


def test_unparseable_duration_is_a_usage_error(capsys):
    assert ts.main(["--config", "/nonexistent", "--duration", "infh", "--check"]) == ts.EXIT_USAGE
