# Security policy

## Status

Debian Server Installer (DSI) is a release candidate (`0.9.0-rc1`). It has
been tested in containers and QEMU virtual machines, not yet on the physical
laptops it targets (see
[docs/HARDWARE_VALIDATION_REQUIRED.md](docs/HARDWARE_VALIDATION_REQUIRED.md)).
Treat it as pre-release software.

| Version | Supported |
| --- | --- |
| 0.9.x (this branch) | yes, security fixes |
| anything older | no |

## Reporting a vulnerability

This repository is private. Report a suspected vulnerability privately to the
repository owner, for example with a GitHub private security advisory on this
repository. Do not open a regular issue or pull request that describes it.
Please include:

- the affected file, module or command, and the DSI version or commit
- what an attacker needs (local user, network position, a crafted
  configuration or installer medium, …) and what they gain
- steps to reproduce, ideally in a VM or container

Never include real credentials, private keys or Tailscale auth keys in a
report. DSI does not need any of them to reproduce a problem.

## Scope

In scope:

- the provisioning engine (`bin/dsi`, `lib/`, `modules/`, `scripts/`)
- the installer tools (`installer/`): preseed generation, ISO remastering,
  the VM-test guard, `write-usb.sh`
- the Python tools (`python/`, `bin/dsi-*`)
- the test harnesses, where they could affect the host they run on (for
  example `tests/virtual-machine/`)

Out of scope:

- Debian packages, the Linux kernel and firmware (report upstream)
- the vendored `third_party/macbook-charge-limit` source, beyond how DSI
  builds, verifies and calls it (report other issues upstream as well)
- weaknesses that need root on the target machine, since DSI runs as root

## Security design

[docs/SECURITY_MODEL.md](docs/SECURITY_MODEL.md) describes the threat model,
trust boundaries and safeguards. In short:

- No secrets in the repository, configuration files or installer media. An
  admin password can reach the medium only as an optional crypt hash
  (otherwise the installer asks for it); Wi-Fi stores only a derived PSK in
  a root-only file; Tailscale auth keys are never used, and Tailscale is never
  joined automatically. Keep media built with a password hash private.
- Configuration is parsed and validated against a schema, never sourced as
  shell code.
- Disks are never erased without the operator's confirmation: the normal
  installer medium shows the partitioning plan and asks first, and
  `write-usb.sh` needs the target typed back. Media that erase disks without
  asking exist only for VM tests and refuse to run outside QEMU/KVM or on any
  disk but a disposable virtual disk.
- Third-party APT repositories (Tailscale, Docker CE) are added only after
  their signing-key fingerprint matches a configured value. Nothing is
  installed through curl-to-shell pipelines.
- Changes to SSH and the firewall made over SSH need confirmation and are
  reverted automatically unless confirmed from a new session.
- Thermal protection and other hardware safety mechanisms are never
  disabled. Direct Apple SMC writes are off by default and separately gated.

Secret scanning (`scripts/dev/scan-secrets.sh`) runs in CI on every push.
