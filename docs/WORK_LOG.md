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
