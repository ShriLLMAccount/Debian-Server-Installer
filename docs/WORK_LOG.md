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

## 2026-12-20 05:00 — Task 3 (completed) and Task 4: Python tools (completed)

**Changes made:** modules `battery` (kernel thresholds via
`scripts/dsi-battery-threshold`; Apple SMC path via the guarded wrapper, gcc
build of the checksum-verified vendored source), `gpu` (report; opt-in
vga_switcheroo power-down via `scripts/dsi-dgpu`, refusals skip instead of
aborting), `monitoring` (sysmon timer, RAPL logger, smartd only with
SMART-capable disks), `diagnostics` (stress-ng + config; never runs a test),
`containers` (Debian docker.io/docker-compose or Docker CE with pinned key;
daemon.json only when absent/DSI-owned; docker-group warning).
`lib/apt.sh` (verified third-party repos, no duplicate sources),
`install_helper`/`install_python_tools`/`render_template` (ADR-015),
`services/` templates, `fs_follow_symlink` for in-place edits.
Python package `python/dsi/` (sensors, rapl, rapl_logger, power_summary,
thermal_stress, sysmon) with entry points in `bin/`. MacBook profile now uses
`BATTERY_METHOD=auto` (kernel threshold first, SMC only with opt-in).

**Tests executed:**
- `tests/unit/apple_smc_wrapper.bats`: 16/16 pass (unit-mocked).
- `tests/python`: 74/74 pass (unit-mocked; one container-tier test runs real
  stress-ng for 12 s against simulated sensors and checks no worker survives).
- ShellCheck clean; ruff + black clean; dry-run `plan` of all modules on five
  simulated machines (only host-specific refusals: Docker CE already installed
  on this Ubuntu container).

**Bugs found and fixed:** minute attribution at exact minute boundaries
created empty rows; battery restore wrote end before start (rejected by
drivers when lowering); missing modules were reported as "skipped"; editing
`/etc/default/locale` through a symlink was refused; units referenced the
checkout path.

**Known limitations:** SMC sysfs read path (`key_at_index`) cannot be
simulated with static fixtures; Debian `docker-compose` packaging in trixie
and the Tailscale/Docker key fingerprints need verification on a networked
Debian host (both fail closed on mismatch).

**Next:** installer (task 5), then bash unit/integration tests and CI (task 6).

## 2026-12-20 05:20 — Task 5: Fresh-install installer (completed, VM boot pending)

**Changes made:** `installer/` — `lib.sh` (config loading for the build host,
installed-config rendering), `generate-preseed.sh` (interactive mode never
pre-confirms partitioning; VM-test mode does, behind the guard),
`build-iso.sh` (ISO remaster with extra initrd, `/dsi` payload, BIOS+UEFI
menu entries, md5sum update, boot records replayed), `d-i/dsi-vm-guard.sh`
(QEMU DMI + hypervisor + disposable-serial + no-physical-disk checks),
`d-i/late-command.sh` (copies DSI, config, keys; enables first boot),
`write-usb.sh` (guarded, typed confirmation, refuses VM-test media).
`services/dsi-firstboot.service`; `bootstrap.sh` (Pathway B install);
`lib/load.sh` (configuration loading shared by `dsi` and the installer);
`proxy_url` type and `INSTALL_HTTP_PROXY`/`INSTALL_DOMAIN` keys;
`configuration/dsi.conf.example` generated from the schema by
`scripts/dev/gen-config-example.py` (`--check` for drift);
`tests/helpers/common.bash` (negative assertions); `docs/INSTALLATION.md`.

**Tests executed:**
- `tests/integration/iso_remaster.bats`: 33/33 pass (container tier: a
  synthetic ISO with real isolinux/EFI boot records is remastered and
  inspected; guard run against simulated /sys and /proc; write-usb refusals).
- `tests/unit/apple_smc_wrapper.bats`: 16/16 pass after the assertion fix.
- `bootstrap.sh` installed into a scratch prefix twice (copy, `.previous`,
  no world-writable files, no tests/, `-- version` hand-over).
- ShellCheck clean on all new scripts; ruff/black clean.

**Bugs found and fixed:** bats tests used `! grep ...`, which can never fail
a test (bash errexit ignores negated commands) — 6 assertions in the SMC
suite were silently ineffective; replaced by `refute_grep`/
`refute_directive`. The suite still passes, so no hidden defect was masked.

**Not tested:** booting the medium (no Debian mirror access yet); the
interactive partitioning flow; `write-usb.sh` writing a real device;
`passwd/user-password-crypted` `!` in VM-test mode.

**Next:** commit; task 6 (bash unit tests, Debian container tests, QEMU
harness, `scripts/run-tests.sh`, CI); then request mirror access for a real
Debian 13 VM installation.

## 2026-12-20 06:10 — Task 6: bash unit tests (in progress; checkpoint)

**Changes made:** `tests/unit/validate.bats` (15), `config.bats` (17),
`state.bats` (18), `runner.bats` (13, real `dsi` CLI with fake modules and
`--root`), `tests/helpers/lib.bash`; `.gitignore` (compiled Python files had
been committed and would have been staged onto the ISO — removed from git).

**Bugs found by these tests and fixed (all regression-tested):**
1. Modules never ran with working errexit (`( set -e ) || rc` context) — a
   failing command did not stop a module; mid-module failures could be
   reported as success. Fixed by ADR-016 (process per module action).
2. `render | ensure_file` lost change flags in a pipeline subshell — skipped
   service reloads/apt updates and no SSH/firewall auto-revert scheduling.
   Fixed with `shopt -s lastpipe` (ADR-016).
3. `dsi apply no-such-module` reported success (die inside process
   substitution); also `rollback --module` accepted unknown names.
4. An unknown profile in an `if`/`||` caller (e.g. `dsi validate`) continued
   with an empty profile and reported the configuration valid.
5. `--firstboot` did not imply `--keep-going` as designed and documented.
6. Every `$(dsi_tmpdir)` call created and leaked a new /tmp directory (367
   found in this container).
7. Proxy ports with leading zeros broke the validator (octal arithmetic).
8. Run IDs could collide within one second in one process; run listing order
   for suffixed IDs.
9. Latent errexit failures exposed by fix 1: `hw_external_displays_connected`
   and other list helpers returned the status of their last loop iteration
   (gpu module aborted with no external display); `hw_applesmc_dir` failed
   on non-Apple machines (cooling verify).

**Tests executed:** 112 bats tests (unit + integration) pass; 74 pytest pass;
ShellCheck/ruff/black clean; dry-run plan of all modules on five simulated
machines passes (plus optional paths: Tailscale, containers, dGPU off, SMC).

**Next:** commit; Debian 13 container integration tests (real apply paths
under `--root` and in `debian:trixie`), `scripts/run-tests.sh`, CI workflow.
