# Installation

Two pathways share one provisioning engine (`dsi`, ADR-001):

- **Pathway A — fresh install.** Build a remastered Debian 13 netinst ISO
  that installs a minimal system and runs `dsi apply` on first boot.
- **Pathway B — existing install.** Run `bootstrap.sh` on a Debian 13 system
  that is already installed, then `dsi plan` / `dsi apply`.

Status of each step (see `docs/TEST_RESULTS.md` for evidence): media
building and its safety checks are tested against a synthetic ISO; a real
Debian 13 installation in a VM had not run yet at the time of writing (no
network access to Debian mirrors from the build environment); nothing has
been installed on the physical laptops.

---

## Pathway A: fresh installation

### 1. Requirements on the build machine

Any Linux machine with `bash` 5, `xorriso`, `cpio`, `gzip` and `gpgv` (Debian/
Ubuntu: `apt-get install xorriso cpio gzip gpgv`). Root is **not** needed:
`build-iso.sh` only reads the input ISO and writes an output file.

### 2. Download and verify the official netinst ISO

From <https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/> download
`debian-13.*-amd64-netinst.iso`, `SHA256SUMS` and `SHA256SUMS.sign`. The
Debian CD signing keys are in the `debian-keyring` package
(`/usr/share/keyrings/debian-role-keys.gpg`); see
<https://www.debian.org/CD/verify>. `build-iso.sh` verifies both when given
`--sha256sums`, `--signature` and `--keyring`.

Verification is required: without `--sha256sums` the build stops. For a
local experiment with an ISO you cannot verify, `--no-verify` builds anyway
with a warning. Every build writes `input_iso_verified=` (`sha256`,
`sha256+signature` or `no`) into its `BUILD-INFO`, so an unverified medium
can be recognised later.

The netinst image includes non-free firmware (Debian 12+), which the MacBook
Wi-Fi (BCM43602, `firmware-brcm80211`) needs. Wired Ethernet or USB
tethering during installation is still the most reliable option.

### 3. Write a configuration

```bash
install -m 0600 configuration/dsi.conf.example my-laptop.conf
```

Edit at least `BASE_HOSTNAME`, `BASE_ADMIN_USER` and `DSI_PROFILE`
(`macbookpro11-5`, `hp-8440p`, `acer-aspire-v7` or `generic-x86_64`; `auto`
is not available at build time). Useful installer keys (all `INSTALL_*` keys
are in the example):

| Key | Default | Meaning |
|-----|---------|---------|
| `INSTALL_DISK` | `auto` | `auto` = the installer asks; or `/dev/disk/by-id/...` |
| `INSTALL_PARTITION_METHOD` | `regular` | `regular` or `lvm` |
| `INSTALL_USER_PASSWORD_HASH` | empty | empty = the installer asks for the password |
| `INSTALL_HTTP_PROXY` | empty | `http://host:port`, no credentials |
| `INSTALL_EFI_REMOVABLE` | `false` | also install GRUB at `\EFI\BOOT\BOOTX64.EFI` (set by the MacBook profile) |
| `INSTALL_FIRSTBOOT_PROVISION` | `true` | run `dsi apply` on first boot |

A password hash can be made with `openssl passwd -6` or `mkpasswd -m
yescrypt` (package `whois`). The configuration is validated before anything
is built; it never contains plain-text secrets, Wi-Fi passwords or Tailscale
auth keys. Wi-Fi is added after installation with `dsi wifi-add`.

### 4. Build the medium

```bash
installer/build-iso.sh \
  --iso debian-13.2.0-amd64-netinst.iso \
  --sha256sums SHA256SUMS --signature SHA256SUMS.sign \
  --keyring /usr/share/keyrings/debian-role-keys.gpg \
  --config my-laptop.conf \
  --authorized-keys ~/.ssh/id_ed25519.pub \
  --output dsi-my-laptop.iso
```

`--authorized-keys` takes **public** keys only (private keys are refused).
Without it you can log in only with the password, at the console or over SSH
if `SSH_PASSWORD_AUTH` allows it. The output is accompanied by
`dsi-my-laptop.iso.sha256` and `.BUILD-INFO`.

What changes on the ISO: an additional initrd with `preseed.cfg`, a `/dsi`
directory (repository snapshot, `dsi.conf` mode 0600, public keys), and a
default "DSI automated install" boot entry in both the BIOS (isolinux) and
UEFI (GRUB) menus. The snapshot holds only the files git tracks (without
`tests/` and `.github/`), as they are in the working tree; untracked files,
such as notes or a local configuration next to the checkout, are listed in
a warning and left out. `BUILD-INFO` records the commit and whether the tree
had uncommitted changes. The original installer, initrd and boot records are kept,
so the regular Debian menu entries still work.

### 5. Write it to a USB stick

```bash
sudo installer/write-usb.sh --dry-run dsi-my-laptop.iso /dev/disk/by-id/usb-...
sudo installer/write-usb.sh dsi-my-laptop.iso /dev/disk/by-id/usb-...
```

`write-usb.sh` refuses partitions, mounted devices, the disk holding the
running system, non-removable/non-USB disks (unless
`--allow-non-removable`), devices smaller than the image and VM-test media
(by name, by the `.BUILD-INFO` sidecar and by the build info inside the
image, which it reads with `xorriso`; without `xorriso` it refuses).
It shows the device and asks you to type its name; there is no option to
skip that. It verifies the written data with `cmp`. Using `dd` directly also
works but has none of these checks.

### 6. Install

Boot the laptop from the stick (MacBook: hold **Option** and choose "EFI
Boot"; HP 8440p: **F9**; Acer: **F12**, enable the boot menu in the Insyde
setup with **F2** first). The "DSI automated install" entry is the default.

The installer runs unattended except for:

- **the target disk and the partitioning confirmation** — in the normal
  (interactive) mode the partitioning step is never pre-confirmed: you
  choose the disk if `INSTALL_DISK=auto` and must confirm writing the
  partition table yourself;
- the user password, if no hash was configured;
- Wi-Fi network selection and passphrase, if there is no wired network.

At the end the system reboots. On first boot `dsi-firstboot.service` runs
`dsi apply --unattended --firstboot` with `/etc/dsi/dsi.conf`; follow it with
`journalctl -fu dsi-firstboot` on the console. When it succeeds it writes
`/var/lib/dsi/firstboot.done` and does not run again. If a module fails, the
others still run (`--firstboot` implies `--keep-going`), the service retries
after 5 minutes, and `dsi status` shows what failed.

### VM test media (developers only)

`--mode vm-test-destructive --i-understand-this-erases-disks` builds a medium
that **does** pre-confirm partitioning, for unattended tests in QEMU. Its
file name must contain `vm-test`, it requires `--authorized-keys`, and the
installer refuses to continue unless (1) DMI reports a QEMU/KVM machine,
(2) the CPU reports a hypervisor, (3) `/dev/vda` exists with the serial
`DSI-DISPOSABLE-TEST`, and (4) no non-removable SATA/NVMe/MMC disk is
present. `write-usb.sh` refuses to write such an image. See
`tests/virtual-machine/README.md`.

---

## Pathway B: existing Debian 13 installation

```bash
git clone <this repository> dsi && cd dsi     # or copy a release tarball
./bootstrap.sh --check                        # suitability report, no changes
sudo ./bootstrap.sh                           # copies to /opt/debian-server-installer
sudo dsi detect
sudo install -D -m 0600 /opt/debian-server-installer/configuration/dsi.conf.example /etc/dsi/dsi.conf
sudoedit /etc/dsi/dsi.conf                    # or: sudo dsi configure --output /etc/dsi/dsi.conf
sudo dsi plan                                 # dry run
sudo dsi apply                                # or: sudo dsi apply ssh firewall
```

`bootstrap.sh` changes only `/opt/debian-server-installer` (the previous copy
is kept as `.previous`) and the `/usr/local/sbin/dsi` symlink. When run over
SSH, `dsi apply` asks before applying the `ssh` and `firewall` modules and
arms an automatic revert; run `dsi confirm` from a **new** SSH session to keep
the changes (see `docs/RECOVERY.md`).
