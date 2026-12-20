# Test Results

Results are labelled by tier (ADR-014). Only tests that were actually
executed are reported as passed.

| Tier | Meaning |
|---|---|
| `static` | Linters and repository checks; nothing is executed |
| `unit-mocked` | Functions and CLIs against temporary directories, simulated sysfs, stub commands |
| `container` | Real `dsi` runs inside a Debian 13 container (live mode, network disabled; package manager and systemd stubbed) |
| `vm-debian` | Real Debian 13 installer and real systemd in QEMU on a disposable virtual disk |
| `physical` | Real laptops — **never executed by the development agent** |

## Environments

- **Agent sandbox (2026-12-20):** Ubuntu 24.04 container, Linux 6.18, 4 vCPU,
  15 GiB RAM, no `/dev/kvm` (QEMU uses TCG emulation), PID 1 not systemd.
  shellcheck 0.9.0, bats 1.10.0, Python 3.13, pytest 9.1.1, ruff 0.16.9,
  black 26.5.1, QEMU 8.2.2, OVMF 2024.02, xorriso 1.5.6, Docker 29.
  Container image `python:3.13-slim-trixie` (Debian 13, bash 5.2.37).
- **GitHub Actions:** `ubuntu-24.04` hosted runners, workflow `.github/workflows/ci.yml`.

## Latest results (2026-12-20, commit 06fb71d and later)

### Static (`scripts/run-tests.sh --lint`) — PASS

bash/sh syntax, ShellCheck (no warnings), ruff, black, Python compile,
stdlib-only imports, configuration keys used in code vs schema (108 keys),
example configuration in sync with the schema, secret scan (136 files),
third-party provenance (vendored SMC helper: commit, licence, checksums),
bats files parse, ShellCheck on bats files (errors only).

### Unit-mocked — PASS

| Suite | Tests | Result |
|---|---|---|
| `tests/unit/*.bats` (apple_smc_wrapper 16, battery 4, config 18, firewall 6, headless 3, networking 6, remote_session 13, runner 20, ssh 4, state 21, system 4, updates 2, validate 17, wifi_add 4) | 138 | 138 pass |
| `tests/python` (RAPL reader/logger, sensors/summary/sysmon, thermal stress, mirror relay) | 128 | 128 pass |

`wifi_add.bats` runs the real `wifi-add.sh` as root on a terminal
(`script`) in a private mount namespace (tmpfs `/etc`, one fake wireless
interface) with a stand-in `wpa_passphrase` that derives the real WPA PSK;
it skips without root or mount namespaces. No real Wi-Fi connection is
made.

`firewall.bats` validates every rendered ruleset with the real `nft -c`
parser and compares nft bytecode for the port-canonicalisation case.
One thermal-stress test starts a real `stress-ng` worker against simulated
sensors and checks the cut-off kills it (runs where `stress-ng` is installed).

### Integration — PASS

| Suite | Tier | Tests | Result |
|---|---|---|---|
| `tests/integration/iso_remaster.bats` (synthetic Debian-like ISO; preseed, boot menus, md5sum, snapshot contents, input verification, VM guard, USB-writer refusals) | unit-mocked | 41 | 40 pass in the last full run; the new writer test (bug 37) passed on its own with the other writer tests |
| `tests/integration/container.bats` (Debian 13 container) | container | 11 | 11 pass |

Container scenarios: fresh MacBookPro11,5 provisioning; idempotent re-run;
`remove` restores `/etc` byte-for-byte; `rollback --last`; interrupted run;
generic VM profile; kernel battery thresholds applied/restored; first boot;
unsupported OS refused; alternate root; remote sessions (confirmation,
automatic revert after the timeout with the per-module record, `dsi
confirm`, no revert for local or first-boot runs). Every scenario asserts
that `tailscale up`, `stress-ng`, `efibootmgr` and `apt-get upgrade` were
never executed.

### Regression discipline

For the audit fixes the new tests were run against the previous code and
failed there for bugs 17, 18, 19, 21, 25, 27, 28, 30, 31, 32, 33, 35, 36, 37, 38, 39 and 40,
and for the time limit of bug 29 (`WORK_LOG.md` records each). Other cases,
stated plainly: bug 34's test checks the new run-id format (the old code
had no helper to test); the inversion itself was shown by listing two
old-format run directories (PID 1003 listed before PID 998); bug 22 was checked by comparing the validator with Python's
`ipaddress` on 2,812 generated strings; bug 23 has relay tests that were
not run against the old relay; bug 24 (harness) was checked against a
recorded serial log; bug 26's refusal test was not run against the old
script; bug 20 has no automated test (`wifi_add.bats` covers the script
since bug 38, but not a failing `wpa_passphrase`); the bug 29 deadlock itself needs a
real systemd (vm-debian tier).

### GitHub Actions — PASS

Workflow `.github/workflows/ci.yml` (static, unit, pytest, ISO remaster,
container) passed on every pushed commit from c3138d4 to 8a4a3cd. One run
failed (b747f1e: a race in a new relay test, fixed in c3138d4); two were
cancelled because a newer commit superseded them. Later commits: see the
Actions tab.

### vm-debian (QEMU, TCG emulation) — PASS (BIOS run 6, UEFI run 7)

Medium: official `debian-13.8.0-amd64-netinst.iso` rebuilt with jigdo from
`deb.debian.org`; SHA-256 matches `SHA256SUMS`, whose signature verified with
the Debian CD signing key (DF9B 9C49 EAA9 2984 3258 9D76 DA87 E80D 6294 BE9B).
Package downloads go through `tests/virtual-machine/mirror-relay.py`
(loopback-only relay to deb.debian.org). Disk: disposable qcow2 with serial
`DSI-DISPOSABLE-TEST`; the in-installer guard checks it before partitioning.

| Run | Firmware | Result |
|---|---|---|
| 1 | BIOS | **Bug 14**: Debian's isolinux defaults overrode the DSI entry (graphical installer waited). |
| 2 | BIOS | **Bug 15**: "Select your location" prompt (language without country). |
| 3 | BIOS | **Bug 16**: guard refused the disk, correctly: virtio-blk truncates serials to 20 bytes, the constant was 24. |
| 4 | BIOS | Guard, partitioning, base system passed. **Bug 23**: relay refused percent-encoded package names, software selection failed. **Bug 24**: harness missed the waiting dialog. |
| 5 | BIOS | **Install passed** (37 min), SSH, guard at both stages, key login, BIOS firmware, Debian 13, root on the disposable disk, sudo, sshd hardening, firewall loaded (policy drop), Tailscale not joined, revert after timeout, SSH after revert and after reboot, firewall at boot, lid policy persisted. **Bug 29**: first-boot provisioning deadlocked in the power module, so verify/re-apply/confirm checks failed on the held lock. |
| 6 | BIOS | **34 of 35 checks pass**, medium from the 8a4a3cd tree (bug 29 fix). Install 40 min; **first-boot provisioning succeeded** (about 5 min, all modules incl. power); systemd running; `dsi verify`; sshd password and root login off, key-only; firewall loaded, policy drop; Tailscale not joined; logs written; re-apply over SSH changes nothing; remote firewall change arms the revert via systemd-run, reverted after the timeout, SSH kept; `dsi confirm` keeps a change; reboot: SSH back, firewall at boot, first boot not repeated, `dsi verify`, lid policy, systemd running. The one failure, "no stress test running or logged", was the check matching sudo's log of its own command (**bug 41**, harness): no stress-ng process, empty thermal directory; the fixed check passed 3/3 on the live guest and caught a positive control. |
| 7 | UEFI | **35 of 35 checks pass.** Medium from a569fb3 (all fixes through bug 41, no uncommitted changes; input ISO SHA-256 verified). Install 39 min; booted with UEFI firmware; first-boot provisioning succeeded in about 5 min; every check listed for run 6 passes, including the corrected stress-test check and `dsi verify` with the Debian-Security-only origins check (bug 32). The guest exposes no RAPL (`/sys/class/powercap` empty) and no hwmon devices, so monitoring's sensor and RAPL paths are not exercised in QEMU. |

### Physical — NOT EXECUTED

See `HARDWARE_VALIDATION_REQUIRED.md`.
