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

## Latest results

### Static (`scripts/run-tests.sh --lint`) — PASS

bash/sh syntax, ShellCheck (no warnings), ruff, black, Python compile,
stdlib-only imports, configuration keys used in code vs schema (108 keys),
example configuration in sync with the schema, secret scan, third-party
provenance (vendored SMC helper: commit, licence, checksums).

### Unit-mocked — PASS

| Suite | Tests | Result |
|---|---|---|
| `tests/unit/*.bats` (validate, config, state, runner, firewall, remote_session, apple_smc_wrapper) | 98 | 98 pass |
| `tests/python` (RAPL reader/logger, sensors/summary, thermal stress, mirror relay) | 99 | 99 pass |

`firewall.bats` validates every rendered ruleset with the real `nft -c`
parser (skipped automatically where `nft -c` is not permitted).
One thermal-stress test starts a real `stress-ng` worker against simulated
sensors and checks the cut-off kills it (runs where `stress-ng` is installed).

### Integration — PASS

| Suite | Tier | Tests | Result |
|---|---|---|---|
| `tests/integration/iso_remaster.bats` (synthetic Debian-like ISO; preseed, boot menus, md5sum, VM guard, USB-writer refusals) | unit-mocked | 33 | 33 pass |
| `tests/integration/container.bats` (Debian 13 container) | container | 11 | 11 pass |

Container scenarios: fresh MacBookPro11,5 provisioning; idempotent re-run;
`remove` restores `/etc` byte-for-byte; `rollback --last`; interrupted run;
generic VM profile; kernel battery thresholds applied/restored; first boot;
unsupported OS refused; alternate root; remote sessions (confirmation,
automatic revert after the timeout, `dsi confirm`, no revert for local or
first-boot runs). Every scenario asserts that `tailscale up`, `stress-ng`,
`efibootmgr` and `apt-get upgrade` were never executed.

### GitHub Actions — PASS

Run 50594850104 (commit 83d9c31): static + 131 bats + 99 pytest; 11/11
container scenarios; no skipped tests (checked in the job logs). Earlier runs
on 88d31a7, 75080ac and 3e5c1f7 also passed.

### vm-debian (QEMU) — IN PROGRESS

Medium: official `debian-13.8.0-amd64-netinst.iso` rebuilt with jigdo from
`deb.debian.org`; SHA-256 matches `SHA256SUMS`, whose signature verified with
the Debian CD signing key (DF9B 9C49 EAA9 2984 3258 9D76 DA87 E80D 6294 BE9B).

| Run | Firmware | Result |
|---|---|---|
| 1 | BIOS | **Found a bug**: Debian's own isolinux defaults (`default installgui`, speech `ontimeout`) overrode the DSI entry; the guest waited in the graphical installer. Fixed in 83d9c31 (KI-013 documents the accessibility trade-off). |
| 2 | BIOS | Running at the time of writing |

### Physical — NOT EXECUTED

See `HARDWARE_VALIDATION_REQUIRED.md`.
