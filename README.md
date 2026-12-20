# Debian Server Installer (DSI)

Turns old x86-64 laptops into headless Debian 13 ("trixie") servers, either
from a fresh unattended installation or by provisioning an existing Debian 13
system. One engine serves both paths. It is modular, idempotent and supports
dry runs. Every change is journalled and can be rolled back.

> **Status: Potentially ready for physical validation — VM-tested, physical hardware untested. Not approved for production deployment.**
>
> Version 0.9.0-rc1. The automated test tiers pass (static, unit, Debian 13
> container, ISO remastering), and a real unattended Debian 13 installation
> with first-boot provisioning passes in QEMU with UEFI (35/35 checks) and
> BIOS (34/35; the failure was a harness defect, since fixed) firmware (see
> [`docs/TEST_RESULTS.md`](docs/TEST_RESULTS.md)). Summary:
> [`docs/RC_REPORT.md`](docs/RC_REPORT.md).
>
> **Project closed out on 2026-12-20 and retained for future use**, as a
> disaster-recovery and provisioning tool for future x86-64 machines. It is
> not actively deployed.
>
> - No physical laptop installation has been attempted.
> - Battery, cooling, GPU and power-management functions are hardware
>   specific and need physical validation
>   ([`docs/HARDWARE_VALIDATION_REQUIRED.md`](docs/HARDWARE_VALIDATION_REQUIRED.md)).
> - Do not deploy DSI merely to replace a working operating system.
> - Any future deployment needs current backups, operator review of the
>   configuration and explicit confirmation before any disk is modified.
> - Independent external auditing is deferred; the two audit rounds so far
>   were done by the development agent.
>
> To resume development, start with [`docs/HANDOFF.md`](docs/HANDOFF.md).

## What it does

| Module | Default | Purpose |
|---|---|---|
| base | on | Packages, host name, admin user and sudo, time sync, locale |
| networking | on | Network firmware and Wi-Fi tools; optional ifupdown config (off by default) |
| ssh | on | OpenSSH with public keys; passwords disabled only once a key is installed |
| firewall | on | nftables `table inet dsi_filter`; SSH always reachable; revert timer over SSH |
| updates | on | Unattended Debian security updates; no release upgrades, kernels excluded |
| tailscale | off | Tailscale from its signed repository; **never joins a tailnet automatically** |
| headless | on | No suspend/hibernate, lid-switch policy, console blanking |
| power | on | TLP as the single owner of power tunables; turbo, CPU policy, PCIe runtime PM; PowerTOP for diagnostics only |
| cooling | profile | mbpfan on Apple SMC machines, limits validated against detected fans |
| battery | on | Kernel charge thresholds; Apple SMC writes only with explicit opt-in (off) |
| gpu | on | GPU report; discrete-GPU power-down only with `GPU_DGPU_POWER=off` |
| monitoring | on | Sensor/disk/memory snapshots, smartd, RAPL CPU-energy logger with summaries |
| diagnostics | on | stress-ng thermal test with cut-offs — **never run automatically** |
| containers | off | Docker Engine + Compose; no workloads deployed |

Hardware profiles: `generic-x86_64`, `macbookpro11-5` (MacBook Pro 11,5),
`hp-8440p` (HP EliteBook 8440p), `acer-aspire-v7`. The profile is detected
from DMI data; features degrade gracefully when hardware is missing.

## Quick start

**Existing Debian 13 system (Pathway B):**

```bash
git clone <this repository> && cd Debian-Server-Installer
sudo ./bootstrap.sh                     # installs to /opt/debian-server-installer
sudo dsi configure                      # wizard, writes /etc/dsi/dsi.conf
sudo dsi plan                           # dry run: what would change
sudo dsi apply                          # or: sudo dsi apply ssh firewall
sudo dsi verify
```

Over SSH, `dsi apply` asks before touching `ssh`/`firewall` and arms an
automatic revert; run `sudo dsi confirm` from a **new** SSH session to keep
the change.

**Fresh installation (Pathway A):** build a remastered Debian 13 netinst
image with your configuration and public key, write it to a USB stick, boot
the laptop. The installer asks before partitioning; the first boot runs
`dsi apply` automatically.

```bash
installer/build-iso.sh --iso debian-13.8.0-amd64-netinst.iso --sha256sums SHA256SUMS \
    -c my-dsi.conf --authorized-keys ~/.ssh/id_ed25519.pub --output dsi-mbp.iso
sudo installer/write-usb.sh dsi-mbp.iso /dev/sdX   # asks you to type the device name
```

Full instructions: [`docs/INSTALLATION.md`](docs/INSTALLATION.md).

## Safety principles

- Nothing destructive without confirmation: the installer asks before
  partitioning; `write-usb.sh` refuses system, mounted and non-removable disks
  and requires the device name to be typed. Fully unattended media exist only
  for QEMU tests and refuse to run outside a VM with the disposable test disk.
- No secrets in the repository or on the media: SSH *public* keys only, an
  optional password *hash*, Wi-Fi passphrases never preseeded.
- No remote lock-out: passwords stay enabled until a key is installed,
  `sshd -t` must pass before a reload, and firewall/SSH changes made over SSH
  revert automatically unless confirmed.
- No automatic risk: stress tests, Tailscale login, SMC writes, dGPU
  power-down, release upgrades and new kernels never happen automatically.
  Thermal protection is never disabled.

Details: [`docs/SECURITY_MODEL.md`](docs/SECURITY_MODEL.md).

## Documentation

| Document | Contents |
|---|---|
| [`docs/INSTALLATION.md`](docs/INSTALLATION.md) | Both installation pathways |
| [`docs/ADMINISTRATION.md`](docs/ADMINISTRATION.md) | Day-to-day use of `dsi`, configuration, runs, rollback |
| [`docs/MODULES.md`](docs/MODULES.md) | Every module and its configuration keys |
| [`docs/RECOVERY.md`](docs/RECOVERY.md) | Lock-out recovery, rollback, reinstall |
| [`docs/NETWORKING.md`](docs/NETWORKING.md) | SSH, firewall, Wi-Fi, Tailscale |
| [`docs/BATTERY.md`](docs/BATTERY.md) | Charge limits, Apple SMC gate |
| [`docs/MONITORING.md`](docs/MONITORING.md) | Snapshots, SMART, RAPL logger, thermal test |
| [`docs/SECURITY_MODEL.md`](docs/SECURITY_MODEL.md) | Threat model and safeguards |
| [`SECURITY.md`](SECURITY.md) | Reporting vulnerabilities, scope |
| [`docs/ARCHITECTURE_DECISIONS.md`](docs/ARCHITECTURE_DECISIONS.md) | ADR-001…017 |
| [`docs/RC_REPORT.md`](docs/RC_REPORT.md) | Release-candidate report: what works, what was tested, what is open |
| [`docs/TEST_RESULTS.md`](docs/TEST_RESULTS.md), [`docs/KNOWN_ISSUES.md`](docs/KNOWN_ISSUES.md) | What was tested, how, and what is open |
| [`tests/virtual-machine/README.md`](tests/virtual-machine/README.md) | QEMU installation tests |
| [`docs/HARDWARE_VALIDATION_REQUIRED.md`](docs/HARDWARE_VALIDATION_REQUIRED.md) | Checks still needed on the physical laptops |
| [`CHANGELOG.md`](CHANGELOG.md) | Release notes and bugs fixed during development |

## Development

```bash
scripts/run-tests.sh                 # static + unit (fast)
scripts/run-tests.sh --integration   # + ISO remaster + Debian 13 container scenarios (Docker)
tests/virtual-machine/run-vm-tests.sh --iso debian-13.*-netinst.iso   # QEMU installs
```

Bash core with stdlib-only Python 3.11+ tools; ShellCheck, ruff and black
clean. Contributor rules: [`AGENTS.md`](AGENTS.md).

## Licence

MIT (see `LICENSE`). Vendored third-party code is under `third_party/` with
its own licence and provenance.
