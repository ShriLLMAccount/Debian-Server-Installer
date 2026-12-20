"""Shared helpers: sysfs/proc roots for testing, config parsing, atomic files."""

from __future__ import annotations

import contextlib
import datetime as _dt
import os
import re
import sys
import tempfile

_KEY_RE = re.compile(r"^([A-Z][A-Z0-9_]*)=(.*)$")


def sysfs_root() -> str:
    """Prefix for hardware reads (tests point this at a fixture tree)."""
    return os.environ.get("DSI_SYSFS_ROOT", "")


def proc_root() -> str:
    return os.environ.get("DSI_PROC_ROOT", "")


def sys_path(path: str) -> str:
    return sysfs_root() + path


def proc_path(path: str) -> str:
    return proc_root() + path


def read_text(path: str) -> str | None:
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except OSError:
        return None


def read_int(path: str) -> int | None:
    text = read_text(path)
    if text is None:
        return None
    try:
        return int(text)
    except ValueError:
        return None


def parse_config(path: str | None, defaults: dict[str, str] | None = None) -> dict[str, str]:
    """Parse a KEY=VALUE file without executing it. Unknown lines are ignored."""
    cfg = dict(defaults or {})
    if not path or not os.path.exists(path):
        return cfg
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            m = _KEY_RE.match(line)
            if not m:
                continue
            key, value = m.group(1), m.group(2).strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            cfg[key] = value
    return cfg


def cfg_int(cfg: dict[str, str], key: str, default: int, lo: int | None = None, hi: int | None = None) -> int:
    try:
        value = int(cfg.get(key, default))
    except (TypeError, ValueError):
        value = default
    if lo is not None and value < lo:
        value = lo
    if hi is not None and value > hi:
        value = hi
    return value


def cfg_bool(cfg: dict[str, str], key: str, default: bool) -> bool:
    value = str(cfg.get(key, "true" if default else "false")).lower()
    return value in ("1", "true", "yes", "on")


def utc_now() -> _dt.datetime:
    return _dt.datetime.now(tz=_dt.UTC)


def iso_utc(ts: float) -> str:
    return _dt.datetime.fromtimestamp(ts, tz=_dt.UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write(path: str, data: str, mode: int = 0o644) -> None:
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".dsi-", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(tmp)
        raise


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)
