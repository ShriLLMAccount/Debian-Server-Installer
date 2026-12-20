# Agent instructions

This file is for any AI coding agent (or human) continuing work on this
repository. `CLAUDE.md` points here.

## Start here

1. Read `docs/HANDOFF.md` (current state, next actions) and the last entries of
   `docs/WORK_LOG.md`.
2. Read `docs/ARCHITECTURE_DECISIONS.md` before changing structure.
3. Run the fast test suite before and after changes: `scripts/run-tests.sh`.

## Working rules

- Work on a development branch; never merge to `main` without the owner's approval.
- Before each substantial task, append a plan entry to `docs/WORK_LOG.md`;
  after it, record the outcome, tests run, results, limitations and next step.
- Keep `docs/PROJECT_STATUS.md`, `docs/TEST_RESULTS.md`,
  `docs/KNOWN_ISSUES.md`, `docs/HARDWARE_VALIDATION_REQUIRED.md` and
  `docs/HANDOFF.md` current.
- Never claim a test passed unless it ran. Label results with the tiers in
  ADR-014 (`static`, `unit-mocked`, `container`, `vm-proxy`, `vm-debian`,
  `physical`).
- Commit small, validated increments with descriptive messages.

## Safety rules (non-negotiable)

- Never erase or write a physical disk. Destructive installer tests only run
  against disposable QEMU disk images.
- Never hardcode passwords, Wi-Fi credentials, private keys or auth keys.
- Never pipe a downloaded script into a shell. Third-party APT repositories
  must use a pinned, verified signing-key fingerprint.
- Do not connect to production systems or other people's servers.
- Do not weaken a security control to make a test pass.
- Do not auto-run stress tests, auto-join Tailscale, or auto-deploy workloads.
- Apple SMC writes, dGPU power-down and similar hardware-level features stay
  opt-in and disabled by default.

## Code conventions

- Bash: `set -Eeuo pipefail` in entry points; libraries are sourced and must
  not change shell options. All mutation goes through `lib/` helpers so dry-run
  works (ADR-003). Paths written use `$DSI_ROOT`, hardware reads use
  `$DSI_SYSFS_ROOT` (ADR-004). ShellCheck must pass with no warnings.
- Configuration is parsed, never sourced (ADR-005). Add new keys to
  `configuration/schema.conf` with type, default and description.
- Python: standard library only, Python ≥ 3.11 (Debian 13 ships 3.13; see
  `pyproject.toml`), `ruff` and `black --check` clean, tests under
  `tests/python`.
- Each module lives in `modules/<name>/module.sh` and implements the interface
  documented in `docs/MODULES.md`.
