# Release-candidate report — 0.9.0-rc1

_Date: 2026-12-20. Branch `claude/eager-dirac-eq2uvr`. Written by the
development agent for the repository owner._

**Status: Potentially ready for physical validation — VM-tested, physical hardware untested. Not approved for production deployment.**

**Verdict: release candidate for hardware validation.**
The static, unit, ISO and container tiers pass, locally and on GitHub
Actions. A real unattended Debian 13 installation with first-boot provisioning
passed in QEMU with UEFI firmware (35 of 35 checks) and with BIOS firmware
(34 of 35; the failed check was a defect of the test harness, since
fixed). Nothing has run on a physical laptop. The decision to rely on DSI for
a machine should follow the checklist in
[HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md) on that
machine, not this report.

Test tiers used below (ADR-014): **static**, **unit** (mocked commands and
simulated `/sys`), **container** (real Debian 13 userland in Docker, no
systemd as PID 1), **vm-debian** (real Debian installer and systemd in
QEMU, emulated CPU, disposable disk), **physical** (not executed).

## 0. Project closeout (2026-12-20)

Development has stopped for the foreseeable future. The owner's existing
MacBook Pro runs a working Debian installation, which will not be put at risk
to validate this project. DSI is retained as a potential disaster-recovery
and provisioning tool for future x86-64 machines, not actively deployed.

- No physical laptop installation has been attempted. The results below come
  from the static, unit, container, ISO and QEMU tiers, and stand as
  recorded.
- Hardware-specific battery, cooling (mbpfan), GPU and power-management
  functions need physical validation
  ([HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md)); the
  QEMU guest exposed no RAPL, hwmon, fan or battery interfaces.
- DSI must not be deployed merely to replace a functioning operating system.
- Any future deployment requires current backups, operator review of the
  configuration and generated preseed, and explicit confirmation before any
  disk is modified.
- Independent external auditing is deferred. Both audit rounds (section 5)
  were carried out by the development agent.
- Not approved for production deployment.

## 1. What works

| Area | What it does | Highest tier passed |
|---|---|---|
| Fresh installation (pathway A) | `installer/build-iso.sh` remasters a verified Debian 13 netinst image with a generated preseed: hostname, admin user, SSH public keys, optional password hash, mirror, partitioning plan, minimal package set, first-boot provisioning. Interactive partitioning by default. | vm-debian (BIOS and UEFI; VM-test mode) |
| Existing installation (pathway B) | `dsi plan / apply / verify / status / runs / rollback / remove / confirm / configure / detect`; config file or interactive wizard; single modules; dry run; journal and backups per run; idempotent re-runs. | container; vm-debian for apply, verify, revert |
| Hardware detection | DMI, firmware type, CPU and frequency driver, Turbo interface, RAPL domains, hwmon, Apple SMC fans, batteries and thresholds, AC, GPUs, kernel lockdown; profile chosen by DMI with a generic fallback. | unit, container (simulated machines) |
| Remote administration | SSH key install, password login off only once a key exists, sshd checked with `sshd -t`; nftables in its own table that always admits SSH; automatic revert of SSH/firewall changes made over SSH unless `dsi confirm`; Tailscale installed only on request and never joined. | vm-debian |
| Headless operation | Lid and power-key policy, sleep targets masked, console blanking. Thermal protection untouched. | vm-debian (generic profile: applied at first boot, verified, lid policy after reboot) |
| Power | TLP or DSI's own CPU policy unit (one owner per tunable), Turbo policy, PCIe runtime PM, PowerTOP diagnostics only. | vm-debian (TLP path, generic profile); native CPU unit: container |
| Cooling | mbpfan on Apple hardware with the profile's fan values, validated against the fans' range. | unit, container |
| Battery | Kernel charge thresholds; Apple SMC charge limit via the vendored, pinned helper, opt-in and off by default. | container (thresholds, simulated sysfs); unit (SMC path, simulated device) |
| GPU | Optional dGPU power-down on the MacBook, off by default, refused while the dGPU is in use. | unit |
| Monitoring | Snapshots (temperatures, fans, battery, memory, disks, SMART), RAPL logger with 1-minute records and daily/weekly/monthly summaries, smartd. | vm-debian (installed and verified; the QEMU guest has no RAPL or hwmon sensors, so the data paths are unit and container only) |
| Thermal test | Operator-run stress-ng test with CPU and battery cut-offs, sensor and AC checks. Never started by provisioning. | unit (a real stress-ng worker against simulated sensors) |
| Updates | unattended-upgrades limited to Debian-Security; no release upgrades, no new kernels. | vm-debian (UEFI run: installed, `dsi verify` checks that only Debian-Security origins remain); unit (real `apt-config` parser) |
| Containers | Docker Engine and Compose from Debian (or Docker CE, opt-in); no workloads. Off by default. | container (off by default only; installing Docker was not executed, KI-005) |

## 2. What was tested (executed)

All counts are from runs on 2026-12-20; `TEST_RESULTS.md` has the detail.

- **Static** — PASS: `bash -n`, ShellCheck, ruff, black, Python compile,
  stdlib-only imports, configuration keys against the schema, generated
  example config, secret scan, licence and provenance of vendored code.
- **Unit** — PASS: 138 bats tests, 128 pytest tests.
- **ISO remaster** — PASS: 41 tests on a synthetic Debian-like ISO
  (preseed, boot menus, checksums, snapshot contents, input verification,
  VM guard, USB-writer refusals).
- **Container** — PASS: 11 scenarios in Debian 13 containers (apply,
  idempotency, verify, rollback, remove, interrupted runs, unsupported OS,
  alternate root, remote-session revert and confirmation). Every scenario
  asserts that `tailscale up`, `stress-ng`, `efibootmgr` and
  `apt-get upgrade` never ran.
- **GitHub Actions** — static, unit, pytest, ISO and container jobs pass on
  the pushed commits (one historical failure, fixed; see TEST_RESULTS).
- **vm-debian (QEMU)** — BIOS run 6: 34 of 35 checks (the failure was a
  harness defect); UEFI run 7: 35 of 35. Earlier BIOS runs found bugs 14–16,
  23, 24 and the first-boot deadlock (29). Details in section 2a.

### 2a. QEMU results after the first-boot fix

**BIOS, run 6** (medium from commit 8a4a3cd, which has the first-boot fix):
34 of 35 checks passed. Unattended installation (40 min under emulation),
then **first-boot provisioning completed** in about 5 minutes with every
module, including `power` where run 5 had deadlocked. After it: systemd
reports running, `dsi verify` passes, sshd allows keys only, the firewall
table is loaded with policy drop, Tailscale is not joined, a re-apply over
SSH changes nothing, an unconfirmed firewall change made over SSH is
reverted after the timeout with SSH still reachable, `dsi confirm` keeps a
change, and after a reboot SSH, the firewall, `dsi verify`, the lid policy
and systemd are fine and first boot does not repeat. The one failed check
was a harness defect (it matched sudo's log of its own command; bug 41):
the guest had no stress-ng process and an empty thermal directory, and the
corrected check passed on the live guest.

**UEFI, run 7** (medium from commit a569fb3, all fixes through bug 41):
**35 of 35 checks passed.** Installation 39 min, booted with UEFI
firmware, first-boot provisioning in about 5 minutes, and every check of
run 6 again, including the corrected stress-test check and `dsi verify`
with the Debian-Security-only origins check of bug 32.

What the QEMU runs do not show: interactive installation media (the VM
runs use the unattended VM-test mode), Secure Boot, real laptop hardware
(the guest has no battery, fans, RAPL or hwmon sensors), Wi-Fi, and the
MacBook, HP and Acer profiles (the VM uses `generic-x86_64`).

## 3. What was only simulated

- **Hardware:** every laptop model. Sensors, fans, batteries, AC, RAPL
  counters, Apple SMC keys and GPUs come from `tests/fixtures/sysfs_fixtures.py`,
  written from documentation and the owner's notes, not captured from the
  machines.
- **Apple SMC writes:** the helper's write path runs against a simulated
  device; its key-enumeration path cannot be simulated.
- **systemd** in the unit and container tiers (fake `systemctl`, or
  `systemctl --root` on an alternate root). Real systemd only in QEMU.
- **Thermal behaviour:** cut-offs are tested with simulated temperature
  traces; the MacBook reference figures in the profile are the owner's
  measurements, not reproduced here.
- **Network:** the QEMU guest reaches Debian only through a loopback relay;
  no Wi-Fi.

## 4. What is untested

- Any physical installation, BIOS or UEFI, on the three laptop models.
- Writing installer media to a real USB stick (only refusal paths tested).
- Apple SMC charge limit on the real machine, including the stop near 60 %
  when charging from below (BCLM/BFCL=60 was set manually before, the
  cut-off was never observed).
- dGPU power-down on the MacBookPro11,5 and its interaction with an
  external display (KI-016).
- mbpfan, TLP and Turbo settings on real hardware; the thermal test with a
  real workload on a real CPU.
- A real Wi-Fi connection. `dsi wifi-add` itself is tested as root on a
  pseudo-terminal in a private mount namespace, with a stand-in
  `wpa_passphrase` that derives the real PSK; `wpa_supplicant` and
  `ifupdown` never ran.
- Tailscale and Docker CE repositories: the pinned key fingerprints were not
  verified from the sandbox (KI-004). Installing Docker or Tailscale at all
  (both off by default).
- `dsi configure` end to end (interactive; its validation is unit-tested).
- Long-term behaviour: days of uptime, log rotation over months, battery
  ageing.

## 5. Known issues

From [KNOWN_ISSUES.md](KNOWN_ISSUES.md) (no open High items):

- **Medium:** KI-004 (unverified third-party key fingerprints; the modules
  fail closed), KI-007 (runtime power values set by TLP or DSI's CPU unit
  stay until reboot after a rollback or remove).
- **Low:** KI-010 (non-systemd hosts: daemons can inherit the run lock),
  KI-012 (GitHub Actions pinned by tag), KI-013 (speech installer not
  auto-started on DSI media), KI-014 (VM-test guests keep the relay proxy),
  KI-017 (a `dsi-<iface>` file stays after `NETWORK_INTERFACE` changes).
- **Gaps:** KI-001/002 (no physical install, no KVM), KI-003 and KI-015
  (Apple SMC), KI-005 (Compose package), KI-006 (locked password in VM-test
  media), KI-009 (verify of power/diagnostics only on real systemd), KI-011
  (USB write), KI-016 (dGPU and late external displays).

41 bugs were found and fixed during development (`CHANGELOG.md`): 13 by
the test tiers before the release-candidate build, 7 by real installations
in QEMU (14–16, 23, 24, 29, 41; 23, 24 and 41 were in the test tooling) and
21 by the two audit rounds (12 and 9). Eight are marked Safety or Security
(11, 17, 21, 25, 27, 28, 37, 40). For each audit fix, `TEST_RESULTS.md` says
whether its regression test was shown to fail on the previous code.

## 6. Security considerations

- **DSI runs as root** and changes SSH, the firewall, users, sudo, packages
  and boot services. Review `/etc/dsi/dsi.conf` and `dsi plan` before the
  first `dsi apply` on a machine.
- **Lock-out protection is a safety net, not a guarantee.** The automatic
  revert covers SSH and firewall changes made over SSH; keep console access
  for the first runs on each laptop. First-boot provisioning never arms a
  revert (there is no session to lose), so its SSH and firewall result must
  be checked from the console if SSH does not answer.
- **VM-test media erase `/dev/vda` without asking.** They are refused by
  the USB writer and guarded in the installer, but must never be booted on
  a real machine.
- **Installer media contain** the admin's public keys, the optional
  password hash and a snapshot of the repository's tracked files. Treat the
  medium like the configuration it was built from.
- **Membership of the `docker` group is root-equivalent**; adding the admin
  is a separate opt-in (`CONTAINERS_ADD_ADMIN_TO_DOCKER_GROUP`, off).
- **Supply chain:** Debian archive only by default; Tailscale and Docker CE
  repositories need the owner to verify their key fingerprints (KI-004);
  GitHub Actions are not pinned by commit (KI-012); the vendored SMC helper
  is pinned and checksummed but writes to firmware-managed keys and is
  therefore off by default.
- **No secrets in the repository** (secret scan in CI); no Tailscale auth
  keys are accepted at all.

[SECURITY_MODEL.md](SECURITY_MODEL.md) has the full model.

## 7. Manual validation required before relying on DSI

In order, per [HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md):

1. A fresh installation with interactive media on a spare disk of each
   model (BIOS or UEFI as the machine boots), then first-boot provisioning,
   SSH key login and `sudo dsi verify`.
2. The remote-access safety net from a second machine: an SSH change that
   is left unconfirmed must revert; console access at hand.
3. Headless behaviour: lid closed on AC and on battery, no suspend.
4. On the MacBookPro11,5: Turbo off and fan curve under the thermal test,
   compared with the owner's earlier figures (8 workers: max ~77 °C).
5. Only then, and only if wanted: the Apple SMC charge limit (watch the
   stop near 60 % from below), the dGPU power-down, Tailscale after
   verifying its key fingerprint.

## 8. Next steps

1. Owner decisions (HANDOFF): Tailscale on the MacBook profile, Docker CE
   key, pinning GitHub Actions by commit.
2. QEMU on a host with KVM, BIOS and UEFI, as a routine check
   (`tests/virtual-machine/run-vm-tests.sh`).
3. Physical validation per section 7; record results in
   `HARDWARE_VALIDATION_REQUIRED.md` and `KNOWN_ISSUES.md`.
4. Fix what that finds, then decide on a 1.0 tag. Merging to `main` and any
   release need the owner's approval.
