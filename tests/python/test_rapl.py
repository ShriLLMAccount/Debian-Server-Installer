"""RAPL counter math and domain discovery."""

from __future__ import annotations

import pytest
from dsi import rapl

INTEL_RANGE = 262_143_328_850
AMD_RANGE = 65_532_610_987


def test_delta_without_wrap():
    assert rapl.energy_delta(1_000, 6_000, INTEL_RANGE) == (5_000, False)


def test_delta_with_one_wrap():
    delta, wrapped = rapl.energy_delta(AMD_RANGE - 100, 400, AMD_RANGE)
    assert wrapped
    assert delta == 500


def test_interval_watts():
    iv = rapl.interval(0, 75_000_000, 5.0, INTEL_RANGE, 400)
    assert iv.valid
    assert iv.watts == pytest.approx(15.0)


def test_wrap_is_accepted_when_plausible():
    iv = rapl.interval(AMD_RANGE - 200_000_000, 300_000_000, 5.0, AMD_RANGE, 400)
    assert iv.valid
    assert iv.watts == pytest.approx(100.0)


def test_counter_reset_is_rejected_as_implausible():
    # A drop from 50 kJ to ~0 would mean ~212 kJ in 5 s (42 kW) if read as a wrap.
    iv = rapl.interval(50_000_000_000, 1_000_000, 5.0, INTEL_RANGE, 400)
    assert not iv.valid
    assert "counter reset" in iv.reason


def test_implausible_power_without_wrap_is_rejected():
    iv = rapl.interval(0, 5_000_000_000, 5.0, INTEL_RANGE, 400)  # 1000 W
    assert not iv.valid
    assert "implausible" in iv.reason


def test_interval_too_long_is_ambiguous():
    # At 400 W the AMD counter can wrap every ~164 s, so 200 s is ambiguous.
    iv = rapl.interval(0, 1_000, 200.0, AMD_RANGE, 400)
    assert not iv.valid
    assert "ambiguous" in iv.reason


@pytest.mark.parametrize("elapsed", [0.0, -1.0])
def test_non_positive_elapsed_is_invalid(elapsed):
    assert not rapl.interval(0, 1_000, elapsed, INTEL_RANGE, 400).valid


def test_discover_intel_labels(machine):
    machine("macbookpro11-5")
    domains = rapl.discover()
    assert [d.zone for d in domains] == ["intel-rapl:0", "intel-rapl:0:0", "intel-rapl:0:1"]
    assert [d.label for d in domains] == ["package-0", "package-0/core", "package-0/uncore"]
    assert all(d.max_range_uj == INTEL_RANGE for d in domains)


def test_discover_amd(machine):
    machine("thinkpad-amd")
    domains = rapl.discover()
    assert [(d.zone, d.label, d.max_range_uj) for d in domains] == [("intel-rapl:0", "package-0", AMD_RANGE)]


def test_discover_none_on_hp_8440p(machine):
    machine("hp-8440p")  # Arrandale: no RAPL
    assert rapl.discover() == []


def test_read_energy_out_of_range_raises(machine):
    root = machine("macbookpro11-5")
    dom = rapl.discover()[0]
    (root / "sys/class/powercap/intel-rapl:0/energy_uj").write_text(str(INTEL_RANGE + 1))
    with pytest.raises(rapl.ReadError):
        rapl.read_energy(dom)


def test_read_energy_missing_file_raises(machine):
    root = machine("macbookpro11-5")
    dom = rapl.discover()[0]
    (root / "sys/class/powercap/intel-rapl:0/energy_uj").unlink()
    with pytest.raises(rapl.ReadError):
        rapl.read_energy(dom)


def test_mmio_domain_is_labelled(machine):
    root = machine("macbookpro11-5")
    mmio = root / "sys/class/powercap/intel-rapl-mmio:0"
    mmio.mkdir()
    (mmio / "name").write_text("package-0\n")
    (mmio / "energy_uj").write_text("100\n")
    (mmio / "max_energy_range_uj").write_text(f"{INTEL_RANGE}\n")
    labels = {d.zone: d.label for d in rapl.discover()}
    assert labels["intel-rapl-mmio:0"] == "package-0(mmio)"
