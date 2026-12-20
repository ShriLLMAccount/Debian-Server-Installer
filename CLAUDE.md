# CLAUDE.md

Read `AGENTS.md` first: it contains the working rules, safety rules and code
conventions for this repository. The current state and next steps are in
`docs/HANDOFF.md`.

Quick commands:

- Fast tests (static + unit): `scripts/run-tests.sh`
- Container integration tests (needs Docker): `scripts/run-tests.sh --integration`
- Lint only: `scripts/run-tests.sh --lint`
- Dry-run the provisioning engine against fixtures:
  `DSI_SYSFS_ROOT=tests/fixtures/sysfs/macbookpro11-5 bin/dsi detect`
