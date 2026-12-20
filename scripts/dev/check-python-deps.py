#!/usr/bin/python3 -I
"""Fail if code that ships to target systems imports anything outside the
Python standard library (supply-chain rule: no third-party Python packages)."""

import ast
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SHIPPED = [ROOT / "python", ROOT / "bin"]
LOCAL = {"dsi"}


def python_files():
    for base in SHIPPED:
        for p in sorted(base.rglob("*")):
            if p.suffix == ".py" or (p.is_file() and p.read_bytes()[:20].startswith(b"#!/usr/bin/python3")):
                yield p


def main() -> int:
    std = set(sys.stdlib_module_names)
    bad = []
    for path in python_files():
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
        for node in ast.walk(tree):
            names = []
            if isinstance(node, ast.Import):
                names = [a.name for a in node.names]
            elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                names = [node.module]
            for name in names:
                top = name.split(".")[0]
                if top not in std and top not in LOCAL:
                    bad.append(f"{path.relative_to(ROOT)}:{node.lineno}: imports non-stdlib module '{name}'")
    for b in bad:
        print(b, file=sys.stderr)
    if bad:
        return 1
    print("check-python-deps: standard library only")
    return 0


if __name__ == "__main__":
    sys.exit(main())
