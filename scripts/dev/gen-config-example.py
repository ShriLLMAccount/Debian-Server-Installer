#!/usr/bin/python3 -I
"""Generate configuration/dsi.conf.example from configuration/schema.conf.

Usage: scripts/dev/gen-config-example.py [--check]
--check exits 1 if the committed example differs from the generated one
(used by the static test tier so the example can never drift from the schema).
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMA = ROOT / "configuration" / "schema.conf"
EXAMPLE = ROOT / "configuration" / "dsi.conf.example"

HEADER = """\
# DSI configuration example — generated from configuration/schema.conf by
# scripts/dev/gen-config-example.py; do not edit by hand.
#
# Copy to /etc/dsi/dsi.conf (mode 0600) and uncomment what you need. Settings
# not given here come from the hardware profile, then the defaults shown.
# Format: KEY=VALUE, one per line; quote values with spaces. The file is parsed
# and validated, never executed as shell code. Never put secrets here except a
# password *hash* (INSTALL_USER_PASSWORD_HASH): no Wi-Fi passwords, private keys
# or Tailscale auth keys.
#
# Required for the installer (build-iso.sh): BASE_HOSTNAME and BASE_ADMIN_USER.
"""


def quote(value: str) -> str:
    if value == "" or any(c in value for c in " #'\"\\$`"):
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return value


def generate() -> str:
    out = [HEADER.rstrip("\n")]
    for raw in SCHEMA.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("# ---"):
            out.append("")
            out.append(line)
            continue
        if not line or line.startswith("#"):
            continue
        key, typ, default, desc = line.split("|", 3)
        out.append(f"# {desc} [{typ}]")
        out.append(f"#{key}={quote(default)}")
    return "\n".join(out) + "\n"


def main() -> int:
    text = generate()
    if "--check" in sys.argv[1:]:
        current = EXAMPLE.read_text(encoding="utf-8") if EXAMPLE.exists() else ""
        if current != text:
            print(f"{EXAMPLE} is out of date; run {Path(__file__).relative_to(ROOT)}", file=sys.stderr)
            return 1
        return 0
    EXAMPLE.write_text(text, encoding="utf-8")
    print(f"wrote {EXAMPLE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
