# CLAUDE.md

Read `AGENTS.md` first: it contains the working rules, safety rules and code
conventions for this repository. The current state and next steps are in
`docs/HANDOFF.md`.

Quick commands:

- Fast tests (static + unit): `scripts/run-tests.sh`
- Container integration tests (needs Docker): `scripts/run-tests.sh --integration`
- Lint only: `scripts/run-tests.sh --lint`
- Detect hardware against a simulated machine (`--list` shows the machines):
  `fx=$(mktemp -d) && python3 -I tests/fixtures/sysfs_fixtures.py macbookpro11-5 "$fx" && DSI_SYSFS_ROOT=$fx bin/dsi detect`
