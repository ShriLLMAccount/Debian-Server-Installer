# Work Log

Chronological record of development tasks. Each entry is written **before** a
task starts (plan) and completed **after** it ends (outcome). Newest entries
are at the bottom. Times are UTC.

---

## 2026-12-20 04:14 — Task 1: Repository inspection, research, architecture

**Objective:** Inspect the repository and the development environment, review
external dependencies, establish the architecture and the progress documents.

**Relevant files:** `README.md`, `LICENSE`, `docs/*`, `AGENTS.md`, `CLAUDE.md`.

**Intended changes:** Create documentation skeleton, architecture decision
records (ADRs), research notes, agent handoff instructions.

**Expected validation:** Documents exist and are internally consistent.

**Outcome (04:30):**

- Repository contained only `README.md` and `LICENSE` (MIT) on `main`.
  Development branch `claude/eager-dirac-eq2uvr` already existed and is used.
- Environment findings (recorded in `docs/TEST_RESULTS.md` → environment):
  - Ubuntu 24.04 container, 4 vCPU, 15 GiB RAM, **no `/dev/kvm`** (QEMU must use
    TCG software emulation, which is slow).
  - PID 1 is not systemd → systemd behaviour must be tested in a container/VM.
  - Network egress is allow-listed. `deb.debian.org` and `cdimage.debian.org`
    are **blocked**; Docker Hub (`debian:trixie` image) and Ubuntu archives work.
  - Installed from Ubuntu archives: shellcheck 0.9.0, bats 1.10.0, QEMU 8.2,
    OVMF, xorriso, stress-ng, lm-sensors, systemd-container, isolinux.
  - Docker daemon started manually (`dockerd`).
- Reviewed `jtbrough/macbook-charge-limit` at commit
  `9bb39ab4ee03f59688cd36e3695b0a0ea8c25e2e` (MIT). Findings in
  `docs/research/apple-smc-charge-limit-review.md`.
- Wrote ADRs in `docs/ARCHITECTURE_DECISIONS.md`.

**Known limitations:** Debian installer ISO cannot be downloaded in this
environment, so a real Debian 13 install cannot be executed yet.

**Recommended next action:** Implement the core Bash framework (task 2).

---

## 2026-12-20 04:31 — Task 2: Core provisioning engine (completed)

**Objective:** Implement `bin/dsi`, `lib/`, configuration schema, profiles.

**Changes made:** `lib/common.sh` (logging, dry-run `run_cmd`), `lib/validate.sh`
(typed validators), `lib/config.sh` (parser, layering, cross-checks),
`lib/state.sh` (journal, backups, originals, atomic `ensure_*`), `lib/system.sh`
(systemd/APT/sysfs/user helpers), `lib/hardware.sh`, `lib/profile.sh`,
`lib/module.sh` (runner, removal, rollback), `lib/interactive.sh`,
`configuration/schema.conf`, four profiles, `modules/base`,
`tests/fixtures/sysfs_fixtures.py`.

**Tests executed (manual smoke, unit-mocked tier):** `dsi detect` on five
simulated machines (profiles matched); `dsi --root <scratch> apply base`
three times (third run reported no change); `dsi remove base` restored
`/etc/hosts`, `/etc/hostname`, group membership and `/etc/localtime`.
ShellCheck clean.

**Bugs found and fixed during smoke testing:** owner names resolved against the
host instead of the target root (broke idempotency under `--root`); restoring
a regular file over a symlink was refused; removal failures did not propagate.

**Next:** Task 3 — remaining modules.

## 2026-12-20 04:35 — Task 3: Provisioning modules (started)

**Objective:** Implement networking, ssh, firewall, updates, tailscale,
headless, power, cooling, battery, gpu, monitoring, diagnostics, containers.

**Relevant files:** `modules/*/module.sh`, `services/*`, `scripts/*`.

**Expected validation:** ShellCheck; dry-run against each fixture; bats tests
(task 6).

### 2026-12-20 — Task 3 checkpoint (partial)

**Changes made so far:** modules `networking` (+ `wifi-add.sh`), `ssh`,
`firewall`, `updates`, `tailscale`, `headless`, `power` (+ `scripts/dsi-cpu-power`),
`cooling`; `scripts/dsi-apple-smc-charge-limit` (guarded SMC wrapper, not yet
wired into a module); `--set` now accepts values with spaces; module runner now
fails (instead of reporting "skipped") when a module file or required function
is missing.

**Tests executed:** ShellCheck clean on all shell code; `bash -n` on all
scripts; dry-run `plan` against simulated MacBookPro11,5, HP 8440p and QEMU
fixtures (static + unit-mocked tier only). Firewall renderings validated with
real `nft -c` (4 configurations).

**Remaining in task 3:** battery, gpu, monitoring, diagnostics, containers.
