# Security Model

DSI runs as root on machines that are meant to be administered remotely, and
its installer media can erase disks. This document lists what is protected,
from what, and how. Known gaps are in `KNOWN_ISSUES.md`.

## Assets and threats

| Asset | Threat | Main safeguards |
|---|---|---|
| Disks of the operator's machines | Accidental erasure by installer media or the USB writer | Interactive partitioning confirmation; `write-usb.sh` refusals; VM-only destructive media with a guard |
| Remote access to the server | Lock-out by an SSH or firewall change | Key check before disabling passwords; `sshd -t`; separate nftables table; automatic revert over SSH |
| Secrets (keys, passwords, Wi-Fi passphrases, Tailscale keys) | Leak through the repository, media, logs | Public keys only; password hash only; hashed PSKs; no Tailscale auth keys at all; secret scan in CI; redaction |
| System integrity | Malicious or corrupted downloads | Debian archive signatures; pinned repository key fingerprints; no curl-to-shell; vendored code with commit and checksums |
| Hardware | Overheating, battery damage, firmware damage | Thermal protection never disabled; stress test only on demand with cut-offs; SMC writes gated and off; no EFI variable changes |
| The host running DSI's tests | Tests touching real disks or services | Containers with `--network none`; QEMU with qcow2 files only; alternate roots in unit tests |

## Destructive operations

- **Interactive installation media** (default) never preseed `partman`
  confirmations or a target disk unless `INSTALL_DISK` names one; the
  installer shows its partitioning plan and asks.
- **VM test media** (`--mode vm-test-destructive`) erase `/dev/vda` without
  asking. They need `--i-understand-this-erases-disks`, a file name containing
  `vm-test`, and record `mode=vm-test-destructive` in `BUILD-INFO`. In the
  installer, `dsi-vm-guard.sh` aborts unless the DMI vendor or CPU flags show
  a QEMU/KVM guest and `/dev/vda` carries the serial
  `DSI-DISPOSABLE-TEST`, and refuses if any non-removable `sd`/`nvme`/
  `hd`/`mmcblk` disk is present.
- **`installer/write-usb.sh`** refuses VM test images (by name, sidecar and
  embedded `BUILD-INFO`, which it always reads: without `xorriso` it
  refuses), partitions, non-block devices, the disk holding the
  running system, mounted or swap devices, non-removable or non-USB disks
  (unless `--allow-non-removable`) and devices smaller than the image. It
  requires root, a terminal and the device name typed back, then verifies the
  write with `cmp`.
- **Configuration** of disks is validated (`/dev/sdX`, `/dev/nvmeXnY`,
  `/dev/mmcblkX`, `/dev/vdX`, `/dev/disk/by-id|by-path/...`; partitions are
  rejected).

## Remote access

- Password authentication is disabled only when the admin user has at least
  one valid public key (`SSH_PASSWORD_AUTH=auto`); root login is off.
- The SSH drop-in is checked with `sshd -t`; on failure the previous file is
  restored and sshd is not reloaded. sshd is reloaded, not restarted.
- The firewall lives in its own table, `inet dsi_filter`, always accepts SSH
  from `FIREWALL_SSH_SOURCES`, and is validated with `nft -c` before loading.
- **Over SSH**, `dsi apply` lists the modules that can affect remote access
  (ssh, firewall) and asks for confirmation (`--yes` confirms). If they
  change, a revert is scheduled with `systemd-run` (or a detached timer
  without systemd) after `FIREWALL_CONFIRM_TIMEOUT` seconds; `dsi confirm`
  from a new SSH session cancels it. Remote sessions are detected from the SSH
  environment, an `sshd`/`sshd-session` ancestor process, or a remote logind
  session, so `sudo` (which strips `SSH_*` variables) and tmux are covered.
  First-boot provisioning never arms a revert.
- Tailscale is never joined automatically; no auth keys are accepted.

## Secrets

- The repository, configuration files and installer media contain no
  private keys, passwords or tokens. Admin keys are validated as *public*
  keys before they are copied. The admin password is an optional crypt hash
  (`INSTALL_USER_PASSWORD_HASH`), redacted in `dsi config` output and in the
  effective-configuration snapshot.
- Wi-Fi passphrases are never preseeded; `dsi wifi-add` stores a hashed PSK.
- `scripts/dev/scan-secrets.sh` runs in the static tier and CI.
- `/etc/dsi` is mode 0750 and `/etc/dsi/dsi.conf` 0600.

## Input validation and privilege

- Configuration is parsed as `KEY=VALUE`, never sourced; every key has a
  schema type (host names, user names, CIDRs, ports, paths, fingerprints,
  package names, ...). Unknown keys and invalid values stop the run.
- Commands that change the system require root; `dsi plan` (dry run) does
  not. Each module action runs in its own process with `set -Eeuo pipefail`
  (ADR-016). A lock prevents concurrent runs. Temporary files live in a
  private `mktemp -d` directory that is removed on exit.
- Files are replaced atomically (write to a temporary file, then rename), so
  an interrupted run never leaves a half-written file; the next run detects
  the interruption and re-converges.

## Supply chain

- Engine: Bash and Python 3 standard library only (checked in CI).
- Packages come from the Debian archive (signed). Third-party repositories
  (Tailscale, optional Docker CE) are added only when enabled, with the
  repository key checked against a pinned fingerprint (fails closed) and a
  `Signed-By` keyring. No `curl | sh`.
- Installer input: `build-iso.sh` refuses an unverified netinst image. It
  checks it against `--sha256sums` (and with `--signature`/`--keyring`,
  the signature of that file, with gpgv) unless `--no-verify` is given;
  `BUILD-INFO` records which (`input_iso_verified`). The media carry a
  snapshot of the repository's tracked files only.
- Vendored code: `third_party/macbook-charge-limit` (MIT) pinned to an
  upstream commit with `SHA256SUMS`, checked by CI and again before it is
  compiled on the target; the compiled binary's checksum is recorded.
- CI uses GitHub-hosted runners with a read-only token; actions are not yet
  pinned by commit (KI-012).

## Hardware safety

- Thermal protection, fan minimums reported by the hardware and kernel
  thermal limits are never disabled; mbpfan limits are validated against the
  fans' reported range.
- The thermal stress test only runs when an operator starts it, after sensor
  and AC checks, with CPU and battery cut-offs, stopping also on invalid or
  missing sensor readings.
- Apple SMC charge-limit writes are off by default and gated (explicit
  opt-in, allow-listed model, no kernel lockdown, verified helper,
  non-forced unload of `applesmc`, originals saved). The dGPU power-down is
  off by default and refused while the dGPU is in use. No EFI variables are
  modified by DSI.
- No release upgrades and no new kernels are installed automatically.

## Reporting

See `SECURITY.md` at the repository root.
