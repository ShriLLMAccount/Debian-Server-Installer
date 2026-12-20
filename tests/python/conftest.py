"""Shared fixtures for the Python unit tests (unit-mocked tier)."""

from __future__ import annotations

import csv
import os
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "python"))
sys.path.insert(0, str(REPO / "tests" / "fixtures"))

import sysfs_fixtures  # noqa: E402
from dsi import rapl  # noqa: E402

RAPL_TRACES = REPO / "tests" / "fixtures" / "rapl"


@pytest.fixture
def machine(tmp_path, monkeypatch):
    """Build a simulated machine and point DSI_SYSFS_ROOT at it."""

    def _build(name: str) -> Path:
        root = tmp_path / name
        sysfs_fixtures.build(name, str(root))
        monkeypatch.setenv("DSI_SYSFS_ROOT", str(root))
        return root

    return _build


class Trace:
    """Replays a counter trace from tests/fixtures/rapl."""

    def __init__(self, name: str, zone: str = "intel-rapl:0", label: str = "package-0"):
        path = RAPL_TRACES / name
        lines = path.read_text().splitlines()
        self.max_range = int(lines[0].split("=", 1)[1])
        rows = list(csv.DictReader(line for line in lines if not line.startswith("#")))
        self.samples = [
            (float(r["monotonic_s"]), float(r["wall_s"]), None if r["energy_uj"] == "missing" else int(r["energy_uj"]))
            for r in rows
        ]
        self.domain = rapl.Domain(zone, label, "/nonexistent", self.max_range)
        self.i = 0

    # Clock and counter callbacks for rapl_logger.Logger
    def monotonic(self) -> float:
        return self.samples[min(self.i, len(self.samples) - 1)][0]

    def wall(self) -> float:
        return self.samples[min(self.i, len(self.samples) - 1)][1]

    def sleep(self, _seconds: float) -> None:
        self.i += 1

    def discover(self) -> list[rapl.Domain]:
        return [] if self.current() is None else [self.domain]

    def current(self):
        return self.samples[min(self.i, len(self.samples) - 1)][2]

    def read(self, _domain) -> int:
        value = self.current()
        if value is None:
            raise rapl.ReadError("simulated: energy_uj unreadable")
        return value


@pytest.fixture
def trace():
    return Trace


def read_csv_rows(directory: Path) -> list[dict]:
    rows = []
    for path in sorted(directory.glob("rapl-*.csv")):
        with open(path, newline="") as f:
            rows.extend(csv.DictReader(f))
    return rows


@pytest.fixture
def csv_rows():
    return read_csv_rows


@pytest.fixture(autouse=True)
def _no_real_sysfs(monkeypatch, tmp_path):
    """Never read the host's sensors by accident: default to an empty root."""
    empty = tmp_path / "empty-root"
    empty.mkdir()
    if "DSI_SYSFS_ROOT" not in os.environ:
        monkeypatch.setenv("DSI_SYSFS_ROOT", str(empty))
