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

## 2026-12-20 06:18 — Task 6: container tier, static checks, test runner, CI

**Changes made:**
- `tests/integration/container.bats` + `tests/integration/container/`:
  10 scenarios run inside `python:3.13-slim-trixie` (Debian 13 userland,
  bash 5.2, Python 3.13) with `--network none`, the repository mounted
  read-only and only a throwaway ed25519 *public* key. The real `bootstrap.sh`
  installs the engine; real `apply`/`verify`/`remove`/`rollback` run against
  the container's own `/etc`. Package manager, `systemctl`, `tailscale`,
  `stress-ng` and `efibootmgr` are logging stubs (labelled TEST STUB).
  Scenarios: fresh MacBook apply, idempotent re-run (no changes, no new
  backups), remove restores `/etc` byte-for-byte, rollback of the newest run,
  interrupted run (killed mid-apt) then recovery, generic VM, ThinkPad battery
  thresholds applied/restored, first boot, unsupported OS refused, alternate
  root. Every scenario asserts no `tailscale up`, no stress test, no EFI
  variable tool and no `apt-get upgrade` were executed.
- `tests/unit/firewall.bats`: rendered rulesets validated by the real
  `nft -c` parser (default, IPv4+IPv6 source lists, IPv4-only, extras, no
  `flush ruleset`).
- `scripts/run-tests.sh` single entry point; static checks in `scripts/dev/`:
  secret scan, stdlib-only imports, config keys vs schema, example config in
  sync, third-party provenance (commit, licence, checksums).
- `.github/workflows/ci.yml`: static + unit + ISO remaster + container jobs
  on free `ubuntu-24.04` runners; push/PR/manual only, no schedule,
  read-only token, documentation-only commits ignored.
- `AGENTS.md`: Python ≥ 3.11 and `tests/python` (was inconsistent).

**Bug 10 (found by the remove scenario, fixed):** the firewall module's
`ensure_dir /etc/dsi 0755` widened `/etc/dsi` from 0750 and `remove` did not
restore it. The redundant `ensure_dir` was removed, and `ensure_dir` now
journals a `dir_meta` entry (old mode/owner) whenever it changes an existing
directory; rollback and module removal restore it (`fs_restore_dir_meta`).
Regression test in `tests/unit/state.bats`.

**Tests executed (this container):** `scripts/run-tests.sh` fast tier all
PASS; `container.bats` 10/10; `firewall.bats` 5/5 with real `nft -c`.
CI workflow YAML parses; it has not yet run on GitHub (unverified until the
first push is observed).

**Next:** commit/push; QEMU harness `tests/virtual-machine/`; request mirror
access for a real Debian 13 installation in a VM.

## 2026-12-20 06:39 — Remote-session safety net: three bugs fixed

Found while designing the VM harness (which runs `sudo dsi ...` over SSH).

**Bug 11 (safety):** `is_remote_session` looked only at `SSH_CONNECTION`,
`SSH_CLIENT` and `SSH_TTY`. sudo's default `env_reset` removes all three
(verified with `sudo -V`), so `sudo dsi apply` over SSH — the normal way to
run it — looked local and never armed the automatic revert of ssh/firewall
changes. Fix: also walk the process ancestry for `sshd`/`sshd-session`
(OpenSSH ≥ 9.8 names) and ask logind whether the process's
`session-N.scope` is remote (covers tmux/screen started over SSH).
`DSI_REMOTE_SESSION=yes|no` overrides. Unit tests with fake /proc trees and
a stub `loginctl` (`tests/unit/remote_session.bats`, 13).

**Bug 12:** without systemd, the fallback revert timer (`nohup ... &`)
inherited the run lock's file descriptor, so its own `dsi rollback` was
always refused ("another dsi process is running") and the lock stayed held
for the whole window. Fix: close the lock fd for that child; its output now
goes to `runs/<id>/revert.log`.

**Bug 13 (doc/behaviour mismatch):** `docs/INSTALLATION.md` said that `dsi
apply` over SSH asks before applying ssh/firewall; no such prompt existed.
Implemented: over SSH, the remote-risk modules are listed with the revert
timeout and need confirmation (`--yes` confirms non-interactively; otherwise
they are skipped and reported as `skipped`). The revert is now armed for every
remote apply, unattended ones included, and never for `--firstboot`.

**Tests:** new container scenario `remote` (fake `sshd-session` ancestor, no
SSH_* variables): unconfirmed run skips ssh/firewall; confirmed run arms the
revert, which fires after 30 s and restores only ssh/firewall; `dsi confirm`
keeps the change; local and first-boot runs arm nothing. Container tier
11/11, bats unit 98/98, pytest 99/99 (incl. 25 new relay tests), static all
PASS.

## 2026-12-20 07:13 — QEMU tier: harness, real Debian 13.8 medium, bug 14

**Changes:** `tests/virtual-machine/run-vm-tests.sh` (BIOS/UEFI installs on
a disposable qcow2 disk with serial DSI-DISPOSABLE-TEST-DISK, first-boot,
SSH, firewall, systemd-run revert path, reboot persistence; screenshots on
timeout) and `tests/virtual-machine/mirror-relay.py` (loopback-only GET relay
to deb.debian.org; 25 unit tests). New personal cloud environment
"Debian-Server-Installer" (approved by the owner) allows `deb.debian.org`
and `cdimage.debian.org`.

**Medium:** `cdimage.debian.org` redirects ISO downloads to mirror hosts that
are not allowed, so the official netinst was rebuilt with `jigdo-file` from
723 pool files plus 5 installer images on deb.debian.org. Result is
bit-identical: SHA-256 matches `SHA256SUMS`, signature good (Debian CD
signing key, from Ubuntu's `debian-keyring`).

**Bug 14 (installer, found by the first real BIOS run):** the guest sat idle
in Debian's graphical installer. Debian's `gtk.cfg` has `default installgui`
(read after our `dsi.cfg`) and `spkgtk.cfg` has `timeout 300` + `ontimeout`
(speech installer auto-start), both overriding the DSI entry. `build-iso.sh`
now comments out default/timeout/ontimeout/autoboot lines in every isolinux
menu file except `isolinux.cfg`; the synthetic ISO models both files and the
tests assert no competing directive remains (interactive and VM media).

**Docs:** HANDOFF, PROJECT_STATUS, KNOWN_ISSUES (15 entries), TEST_RESULTS
rewritten to match the code and the executed tests.

**Next:** record BIOS run 2; UEFI run; tests/virtual-machine/README.md;
audit pass; remaining user docs.

Correction (07:25): the three headers above originally read 09:40, 10:30
and 11:20, which were later than the container clock; they now carry the
UTC times of the matching commits (88d31a7, 75080ac, 7261e2d).

## 2026-12-20 07:25 — QEMU tier: bugs 15 and 16 from real BIOS runs

**Bug 15 (installer, BIOS run 2):** the guest stopped at "[!!] Select your
location". Preseeding `debian-installer/language` without `country` makes
d-i ask for the location. `generate-preseed.sh` now preseeds language,
country and locale together, derived from `INSTALL_LOCALE` (fallback
en/US/en_US.UTF-8). The harness now recognises a waiting newt dialog
(unchanged screen and installer log for 300 s), stops early and reports
its title. (Commit a4e6d3c.)

**Bug 16 (VM test harness, BIOS run 3):** the installer guard refused to
partition: "/dev/vda serial 'DSI-DISPOSABLE-TEST-' is not the disposable
test serial". virtio-blk carries at most 20 bytes of serial, so the
24-character `DSI-DISPOSABLE-TEST-DISK` was truncated in the guest. The
guard did the right thing; the constant was wrong, and the mocked guard
tests could not see the limit. The serial is now `DSI-DISPOSABLE-TEST`
(19 characters), defined once in `installer/lib.sh`, read by the harness,
with a test enforcing the limit. While reviewing the generated preseed for
further prompts, also preseeded `apt-setup/cdrom/set-first|set-next|
set-failed=false` ("Scan extra installation media?"). (Commit a005afb.)

**Lesson:** the mocked guard tests passed with a serial real hardware
emulation can never deliver. Only the real-ISO run found it; recorded in
TEST_RESULTS as an example of why the vm-debian tier matters.

**Next:** BIOS run 4 (started 07:23), then UEFI; remaining docs; audit.

## 2026-12-20 07:30 — Documentation set; audit round 1 (started)

**Docs (commits d10d599, c452540):** NETWORKING.md, BATTERY.md,
MONITORING.md, root SECURITY.md and CHANGELOG.md; HARDWARE_VALIDATION_
REQUIRED.md expanded into a per-machine checklist with a results template;
ADMINISTRATION.md gained the console/external-monitor section. Every
command and path in them was checked against the code; three wrong claims
were caught that way and fixed before commit (`dsi config set` does not
exist; `dsi-sysmon show` prints no cycle count; MODULES.md did not mention
that Docker-published ports bypass the input chain). CLAUDE.md pointed at a
fixture directory that does not exist; it now uses the generator.

**Audit round 1 (commit 345f019).** Reviewed: the confirm/revert protocol,
ssh rollback with socket activation, errexit traps (functions ending in an
`&&` list, unguarded `$(grep …)` assignments), `is_remote_session` from
run-module processes, `installer/write-usb.sh`, `late-command.sh`.

- **Bug 17 (safety):** `rollback --if-unconfirmed` checked `confirmed`
  before taking the lock and failed at once if the lock was held, so the
  automatic revert could silently not run. Now waits up to 600 s and
  decides under the lock.
- **Bug 18:** `dsi confirm` took no lock and stopped the revert service,
  which could interrupt a rollback half-way. Now waits for the lock (120 s)
  and reports a confirmation that came after the revert.
- **Bug 19:** ssh `module_reconcile` did not restart `ssh.socket`.
- **Bug 20:** `wifi-add.sh` exited silently when `wpa_passphrase` failed.
- No finding: the seven predicates ending in `&&` are only used in
  conditions; `is_remote_session` walks correctly from module processes;
  `write-usb.sh` (whole-disk, running-system incl. LVM/LUKS, mounts, swap,
  removable/USB, size, typed confirmation, read-back) and
  `late-command.sh` hold up.
- KI-006 corrected: it described normal media wrongly.

**Tests:** 8 new bats tests (4 runner, 4 ssh); each new runner/ssh test
was run against the old code and failed there. Fast tier PASS; container
tier 11/11.

## 2026-12-20 07:55 — Audit round 1 (continued); BIOS runs 4 and 5

**Bug 21 (safety, commit 84a3e51):** validation accepted `SSH_PORT=022`
as decimal (by design since bug 7) but the value was rendered as typed:
`nft --debug=netlink` shows `tcp dport 022` compiles to port 18, while
sshd reads `Port 022` as 22, so SSH would be firewalled off (no revert on
first boot or local runs). int/port/portlist/proxy_url values are now
stored in canonical decimal after validation. Regression tests in
validate.bats, config.bats and firewall.bats (nft bytecode compared);
both fail on the old code.

**Bug 22 (same commit):** `_v_ipv6` accepted nine groups and `:::`; now
a real group/`::` parser (0 mismatches against Python's `ipaddress` on
2,812 generated strings). Leading-zero IPv4 octets and prefixes refused.

**BIOS run 4:** guard, partitioning and base system passed; "[!!] Select
and install software" failed. The relay log showed 403 "unsafe path" for
every security update whose name APT percent-encodes (`%2b`, `%7e`).
**Bug 23 (commit b747f1e):** relay now accepts `%XX`, checks the decoded
path (encoded traversal/double encoding refused), forwards as sent and
caches by decoded name. **Bug 24 (commit 797a8e8):** the harness never
flagged the dialog: d-i's screen redraws a clock every minute, so the
log's mtime never aged; detection now tracks normalised output size.

**CI:** run for b747f1e failed (new relay test read the cache before the
relay thread renamed it into place). Fixed in c3138d4 and verified by
injecting a 0.3 s delay before the rename (old assertions fail, new pass).

**BIOS run 5** started 07:52 with all fixes.

## 2026-12-20 08:00 — audit: what goes onto the medium

**Bug 25 (security):** `build-iso.sh` copied the whole checkout (minus
`.git`/`tests`) into `/dsi/repo`, so any untracked file in the working
directory (notes, a filled-in `dsi.conf`, a stray key) would be written to
every medium built from it. The snapshot now takes `git ls-files -c` (as
modified in the working tree), skips files deleted in the tree, copies
symlinks as links (`cp -P`; a link to `~/.ssh/id_*` must not pull in the
key) and warns with the number of untracked files left out. Without git
metadata only a fixed list of top-level items is copied. Copy errors now
stop the build (they were swallowed by `|| true`). The "uncommitted
changes" flag no longer depends on a `grep -q` pipeline that could report
"no" under `pipefail` when git's output was large.

**Bug 26:** without `--sha256sums` the input ISO was used unverified with
only a log line. Verification is now required; `--no-verify` is the
explicit opt-out and `BUILD-INFO` records `input_iso_verified=no|sha256|
sha256+signature`. The VM harness passes `--no-verify` (with a warning)
only when it was given no checksum file.

Tests: 5 new in `iso_remaster.bats` (tracked-only, symlink/deleted file,
no-git fallback, unverified refusal, `--no-verify` record) plus message
checks on the existing refusal tests so each fails for its intended
reason. The tracked-only and symlink tests were run against the previous
copy logic and fail there. ISO suite 40/40, lint and fast tier pass.

## 2026-12-20 08:25 — audit: partial rollback (was KI-008)

KI-008 was filed as cosmetic. Following its consequences showed it was not:
the automatic revert is always filtered (`--module ssh,firewall`), so after
it the run was marked `rolled-back` and `rollback --last` skipped it; the
newest "revertible" run was then the revert run itself. Worse, a manual
partial rollback (e.g. `--module power`) during the confirmation window
made the automatic revert answer "already rolled back" and leave the SSH
and firewall changes unconfirmed in place.

**Bug 27 (safety):** rollback is now recorded per module
(`runs/<id>/rolled-back-modules`); the run becomes `partially-rolled-back`
until every journalled module is reverted; a module is never reverted
twice (an old backup would overwrite later changes); the automatic revert
decides by the modules it was armed for and leaves a
`remote-changes-reverted` marker that `dsi confirm` uses for its "came too
late" message; `rollback --last` skips rollback runs and says so when
nothing is left. Journal lines cut short by an interruption (empty module
field) are skipped instead of aborting the rollback on an empty array key.

Tests: state.bats (partial, no double revert, cut-off line, `--last`
selection) and two runner.bats scenarios; all three fail on the previous
code. Container scenario now waits for the marker and checks the
per-module record: container tier 11/11, state+runner 39/39.

## 2026-12-20 08:40 — audit: battery / Apple SMC gating

Reviewed `modules/battery/module.sh` and the SMC wrapper against the
requirement that SMC writes are separately gated and off by default.

**Bug 28 (safety):** after an opt-in, setting `BATTERY_APPLE_SMC_ENABLE=
false` and re-applying made `module_supported` skip the module ("available
but disabled"), leaving `dsi-apple-smc-charge-limit.service` enabled: it
would keep writing BCLM/BFCL at every boot. Reproduced under `--root` with
the MacBookPro11,5 fixture (wants-link still present after the "disabled"
run). Now a withdrawn opt-in or `BATTERY_METHOD=none` with leftover units
makes the module run once to remove the services and configuration, with
no SMC write; the helper and recorded originals stay so that `dsi remove
battery` can still restore the original. `module_verify` reports such a
leftover service as drift. The wrapper's `restore` was checked to work
without the (now removed) config file on the validated model.

Docs: BATTERY.md said a differing BCLM/BFCL original is restored as 100 %;
the wrapper restores the original BCLM (100 % only when none is recorded or
it is out of range). Corrected, and the opt-out procedure documented.

No finding: model allow-list and lockdown refusal in both module and
wrapper; vendored source checksum before building; helper checksum before
every run; config mode 0600; sysfs threshold ordering (start < end at each
step) and read-back.

Tests: new `tests/unit/battery.bats` (4 tests through the real `dsi` on the
fixture); the two opt-out tests fail on the previous module.

## 2026-12-20 19:55 — BIOS run 5 result; bug 29 (first-boot deadlock)

**BIOS run 5** (07:52–09:51, stopped by the 2-hour limit on background
tasks; no QEMU or relay process left behind). Passed: unattended install
(37 min under TCG), SSH reachable, VM guard ran at both stages, admin key
login, BIOS firmware, Debian 13, root on the disposable virtio disk, sudo,
sshd password/root login off, firewall table loaded with policy drop,
Tailscale not joined, logs written, revert after timeout, SSH reachable
after revert and after reboot, firewall loaded at boot, lid policy
persisted. Failed: first-boot provisioning never finished; every later
failure (verify, re-apply, confirm, monitoring/diagnostics missing) was
the run lock still held by that hung process.

**Bug 29:** the first-boot journal stops in `power` right after writing
`/etc/tlp.d/50-dsi-power.conf`; the next step is `systemctl enable --now
tlp.service`. `tlp.service` is `After=multi-user.target`, and
multi-user.target is implicitly ordered after every unit it wants,
including `dsi-firstboot.service`: the start job could never run, and
`systemctl start` waited for it forever (again after the reboot). Fixes:
`dsi-firstboot.service` uses `DefaultDependencies=no` with the ordering
listed explicitly, so multi-user.target no longer waits for it; and
`svc_enable --now`, `svc_disable --now`, `svc_restart` and
`svc_reload_or_restart` bound the systemctl job wait
(`DSI_SVC_JOB_TIMEOUT`, 300 s), warning and continuing on a timeout (the
job stays queued). Tests: `tests/unit/system.bats` (fake systemctl that
never returns; the two timeout tests fail on the previous helpers) and a
static check of the unit. Fast tier and container tier (11/11) pass. The
deadlock itself needs a real systemd: BIOS run 6 checks it.

## 2026-12-20 20:15 — audit: thermal stress diagnostic

Reviewed `python/dsi/thermal_stress.py` (cut-offs, sensor loss, AC, signal
and cleanup paths): the process-group cleanup, invalid-reading counter,
second pre-flight inside `run_test` and the no-auto-run rule hold up.

**Bug 30:** (a) `THERMAL_SAMPLE_SECONDS` allowed 60 s; the owner's data
shows Turbo reaching 92 °C within seconds, so the cut-off could be passed
by a wide margin between checks. Now 1–5 s (schema and tool). (b) A CPU
cut-off at or above TjMax (schema allowed 105 °C) can never trigger,
because the CPU throttles itself first; the tool now reads the CPU's own
`temp*_crit` (new `sensors.cpu_critical_temp`) and refuses a cut-off less
than 5 °C below it. Fixtures gained TjMax for the MacBook (100 °C) and the
HP 8440p (105 °C). (c) `--duration infh` raised OverflowError (traceback);
now a usage error. Tests: interval bounds, critical-temperature refusal
(workload never started), sensor lookup on three fixtures, duration
error; 6 of them fail on the previous code. pytest 121 passed.

## 2026-12-20 20:30 — audit: RAPL logger CSV integrity

Reviewed `python/dsi/rapl_logger.py` and the summary reader against "no
duplicate or corrupt CSV" and "survives restarts".

**Bug 31:** `write_minute` used a single `os.write`. On a regular file it
can return short without an error when the disk fills; the rest of the
line was dropped, and the next minute was appended after the fragment, so
the torn line sat in the middle of the file where start-up repair (last
line only) never looks. The following `ENOSPC` also propagated out of the
sampling loop and stopped the service (systemd restarts it after 30 s,
losing the open minutes). Now the write loops until complete; on an
`OSError` the file is truncated back to its size before the write; the
sampling loop logs the lost minute and continues. Rows are produced with
the `csv` module, so a label with a comma stays in its column (RAPL names
from the kernel do not contain one; this is defensive).

No finding: wrap and reset handling, gap threshold, monotonic/wall split,
de-duplication across restarts (`load_last_written` reads yesterday and
today), retention by file date, foreign-header quarantine; the summary
reader skips malformed rows and de-duplicates by (domain, minute).

Tests: four new pytest cases (short write, disk full mid-write, logger
survives a write error, comma in a label); all four fail on the previous
code. pytest 125 passed.

## 2026-12-20 20:40 — audit: gpu, cooling, tailscale; status documents

- **gpu:** power-down is opt-in, uses only vga_switcheroo `OFF`/`ON`, no
  EFI variables, refuses while the dGPU is active or an external display is
  connected, and `keep` removes the service (whose ExecStop powers the dGPU
  back up). The boot-time helper re-checks the same conditions. Residual
  gap recorded as KI-016: the external-display check happens once at boot
  and cannot see a display the driver detects later.
- **cooling:** MacBook profile values match the brief exactly (3000/6156,
  3000/5700, 50/65/80, polling 1); configuration validation enforces
  low < high < max and min < max per fan.
- **tailscale:** no code path runs `tailscale up`; the module only prints
  the manual command.
- TEST_RESULTS, PROJECT_STATUS and HANDOFF rewritten to the current state.
  A first draft of TEST_RESULTS claimed that every audit fix had a test
  verified against the old code; that was not true for bugs 20, 22, 23,
  24 and 26, and the text now says per bug what was verified.

## 2026-12-20 20:55 — audit round 2: updates module

**Bug 32:** `52dsi-unattended-upgrades` said "Debian's 50unattended-upgrades
limits origins to Debian-Security by default". Checked against the real
package (unattended-upgrades 2.12 from trixie, fetched from deb.debian.org
and unpacked, not installed): its `Origins-Pattern` also contains
`origin=Debian,codename=${distro_codename},label=Debian`, i.e. point-release
updates from the main archive. Not a release upgrade (codename matching),
but not "security only" as the module and docs promise. The DSI file now
uses `#clear Unattended-Upgrade::Origins-Pattern;` and sets the two
Debian-Security origins. `apt-config dump` with both files confirms two
origins remain (Debian's file alone gives three); kernel blacklist
unchanged. `dsi verify` reports any other origin. New
`tests/unit/updates.bats` runs the real `apt-config`; the first test fails
on the previous module.

## 2026-12-20 21:25 — audit round 2: headless, base, configure, run ids

No finding in `base` (sudoers drop-in checked with `visudo -cqf`; the
`/etc/hosts` filter keeps the DSI block, whose marker matches
`# BEGIN DSI hostname *`) or in `dsi configure` (no schema type accepts a
quote character, so the wizard cannot write a line the parser refuses;
checked by running every type against eight quoted strings).

**Bug 33 (headless):** `_headless_unmask_ours` treated a sleep target as
DSI-masked if any headless journal entry had ever masked it. Reproduced
under `--root`: apply with sleep disabled, `rollback --last`, admin runs
`systemctl mask suspend.target`, apply with `HEADLESS_DISABLE_SLEEP=false`
→ "unmasked suspend.target". The rollback journals its own unmask, so the
module now uses DSI's last mask/unmask event per unit. New
`tests/unit/headless.bats` (3 tests); the rollback case fails on the
previous module, the other two pass on both.

**Bug 34 (run order):** run ids `<second>-<PID>` sort as text, so runs in
the same second invert when the PID gains a digit; shown by listing
`...Z-998` and `...Z-1003` (1003 first). PIDs are now padded to 7 digits
(`_state_run_base`); new state test.

**Bug 35:** the `--run` validator refused `ID.N`, a form `state_begin_run`
creates. Fixed; the new runner test fails on the old validator.

`dsi remove` still restores the first recorded state even if the admin
changed a unit later; that is its documented contract ("back to the state
before DSI managed it"), so it is unchanged.

Fast tier: PASS (128 bats, 125 pytest).

## 2026-12-20 21:40 — audit round 2: sysmon

**Bug 36:** `append_snapshot` wrote each JSONL line with one `os.write`
and had no start-up repair (the RAPL logger got both in bug 31). A short
write or a power cut mid-line would join the next snapshot onto the torn
line (one invalid JSON line, two snapshots lost); a write error raised a
traceback from the timer's oneshot. The RAPL append moved to
`common.append_lines` (complete or cut back; drops a partial last line
first) and sysmon uses it; `main` reports "snapshot not recorded" and
exits 1. Three new tests (disk full mid-write, crash leftover, write
error) fail on the previous `sysmon.py`; the four RAPL write tests still
pass through the shared helper.

Lint tier PASS; pytest 128 passed. Audit round 2 is complete for the
areas HANDOFF listed (containers, monitoring/sysmon, updates, headless,
base, dsi subcommands).

## 2026-12-20 21:55 — audit: USB writer re-read

`installer/write-usb.sh` re-read line by line: partitions are refused by
name and by `lsblk` type; root on LVM/LUKS is caught through the lsblk
tree; mounts, swap, size and transport are checked; the typed confirmation
cannot be skipped. **Bug 37 (safety):** the check of `/dsi/BUILD-INFO`
inside the image ran only `if command -v xorriso`, silently, so a renamed
VM-test image without its sidecar passed the writer's checks on a machine
without xorriso. Now required. New ISO-suite test runs the writer with a
PATH holding only bash; it fails on the previous script (which went past
the check). Only the four writer tests were run (`bats -f write-usb`); the
full ISO suite waits until the VM run is finished (CPU).

## 2026-12-20 22:15 — audit: dsi wifi-add

**Bug 38:** SSID and passphrase were read with `read -r`, which strips
leading and trailing spaces (shown with bash: `[  pass word  ]` becomes
`[pass word]`); WPA passphrases are printable ASCII including spaces, so
the PSK was derived from the wrong passphrase. Now `IFS= read -r`.
**Bug 39:** the same-SSID replacement used `awk -v`, which interprets
backslashes; shown with the script's awk program on an SSID `Cafe\net`
(old block kept). Now passed through `ENVIRON`.

New `tests/unit/wifi_add.bats` (4 tests) runs the real script as root on a
pty (`script`) inside `unshare -m`: tmpfs `/etc` made of symlinks to the
real one, tmpfs `/sys/class/net` with a fake `wlan0`, and a stand-in
`wpa_passphrase` computing the real PSK (PBKDF2-HMAC-SHA1). The spaces and
replacement tests fail on the previous script; the other two pass on
both. The real `/etc/wpa_supplicant` of the sandbox was checked absent
after every run. (A first version of the test hung: its input lacked a
final newline; the orphaned `script` process was stopped.)

## 2026-12-20 22:25 — lint: ShellCheck on bats files

ShellCheck on the new `wifi_add.bats` (run by hand) reported SC2314: in
bats, a negated command (`! grep ...`) fails a test only as its last
line, so two "never stored" assertions in the pushed version (e01e958)
were not enforced. They now count matches. The lint tier never
ShellChecked `.bats` files; a new step runs ShellCheck at error severity
on them (it rejects the e01e958 test file and passes on the tree). All
other bats files have no error-level finding; their warnings are
variables read by sourced libraries and intentional single quotes.

## 2026-12-20 22:40 — audit: networking module

**Bug 40 (safety, opt-in path):** `_net_iface_defined_elsewhere` read only
`/etc/network/interfaces`. Reproduced under `--root`: an admin's static
`eth0` in `interfaces.d/eth0` plus `NETWORK_MANAGE=true` →
"create /etc/network/interfaces.d/dsi-eth0" with DHCP; ifupdown merges
stanzas of one interface, so both would apply at the next boot. Now every
ifupdown file DSI does not own is checked for any non-comment mention of
the interface (bridge ports, bond slaves and VLAN raw devices included),
DSI's earlier file is removed in that case (also for Wi-Fi now), and a
warning appears when the main file does not source `interfaces.d`.
New `tests/unit/networking.bats` (6): the interfaces.d, bridge-port and
not-sourced tests fail on the previous module; the others pass on both. I
first suspected `auto lo eth0` was missed too; the test showed the old
regex catches such a setup through its `iface eth0` line, and `auto`
alone plus DSI's stanza is a coherent configuration, so that is not
counted as a bug. KI-017 records that a `dsi-<iface>` file for a
deselected interface is left in place.

BIOS run 6 meanwhile: installation finished in 40 min; SSH, guard,
key login, BIOS, Debian 13, root on vda and sudo pass; waiting for first
boot.

## 2026-12-20 22:55 — BIOS run 6: first boot passes; harness bug 41

Run 6 (medium from the 8a4a3cd tree, with the bug 29 fix): installation
40 min; first-boot provisioning **succeeded** in about 5 min (started
20:41:34, `firstboot.done` 20:46:53; the power module, where run 5
deadlocked, completed). systemd running, `dsi verify`, sshd/firewall
checks, re-apply unchanged, remote revert, `dsi confirm`: pass.

One failure, "no stress test running or logged". Looked at the guest:
no stress-ng process, `/var/lib/dsi/thermal` empty; the only journal line
with `stress-ng:` was sudo's record of the check's own command line.
**Bug 41 (harness):** the check now skips sudo's lines and also requires
the thermal results directory to be empty. On the live guest the old
command failed 3/3 and the new one passed 3/3; with a `logger` line
"stress-ng: info: ..." written as a positive control, the new check
fails as it should.

## 2026-12-20 23:00 — BIOS run 6 complete; UEFI run 7 started

Run 6 result: 35 checks, 34 pass, 1 fail (bug 41, harness; see previous
entry). After its last check the harness printed
"line 479: p: unbound variable" instead of its summary. Cause: I had
edited `run-vm-tests.sh` (bug 41 fix, +169 bytes) while the run was
executing it; bash reads a script incrementally, and at the byte offset
where the old file's final loop ended the new file has
`kill "$p" 2>/dev/null || true` (checked by comparing both versions), run
at top level with `p` unset. Not a harness defect; the results file was
complete. Logs archived in the sandbox; the work directory (test key,
generated sudo password, disk) deleted after checking the archive holds
neither.

UEFI run 7 started 20:55 from a569fb3 (all fixes through bug 41) with
`--install-timeout 85 --boot-timeout 40`. The harness is not edited until
it finishes.

## 2026-12-20 23:50 — UEFI run 7: 35/35

Medium from a569fb3 (BUILD-INFO: no uncommitted changes, input ISO
SHA-256 verified). Install 20:55–21:34 (39 min); SSH 21:35; first-boot
provisioning succeeded 21:40:35 (run id `...Z-0000659`, the padded form of
bug 34); all 35 checks pass, including the corrected stress-test check
(bug 41) and `dsi verify` with the origins check of bug 32; harness exit
0. Checked in the guest while it ran: `/sys/class/powercap` empty, no
hwmon devices, thermal has cooling devices only, so the monitoring data
paths stay unit/container-tested. Logs archived in the sandbox; work
directory deleted after confirming the archive holds neither the test key
nor the generated sudo password.

TEST_RESULTS, RC_REPORT (sections 1, 2, 2a), PROJECT_STATUS, HANDOFF and
README updated.

## 2026-12-20 23:55 — final local run on fd83aa2

`scripts/run-tests.sh --integration` on fd83aa2 (no VM running): all
steps PASS, including the new ShellCheck-on-bats step; bats 190 ok
(unit 138, ISO 41, container 11), 0 failed, 0 skipped; pytest 128 passed.

## 2026-12-20 — project closeout (documentation only)

The owner closed the assignment: their MacBook Pro keeps its working Debian
installation, and DSI is retained for future use (disaster recovery and
provisioning of future x86-64 machines), not actively deployed. README,
PROJECT_STATUS, RC_REPORT, HANDOFF and HARDWARE_VALIDATION_REQUIRED now
carry the status "Potentially ready for physical validation — VM-tested,
physical hardware untested. Not approved for production deployment." and
the closeout conditions. No code changed and no tests were re-run; the
results above stand. No physical machine was accessed.
