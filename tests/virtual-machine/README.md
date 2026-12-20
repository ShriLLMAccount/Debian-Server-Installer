# QEMU tier (`vm-debian`)

`run-vm-tests.sh` installs Debian 13 from a DSI-remastered netinst image onto
a **disposable virtual disk**, boots the result and checks it over SSH, under
BIOS (SeaBIOS) and/or UEFI (OVMF) firmware. It is the only automated tier
that runs the real Debian installer, real systemd and the real first-boot
service. It is not part of CI (runs take hours without KVM).

## Safety

- QEMU only receives qcow2 files that the script creates in its work
  directory. No host block device is ever passed to it.
- The medium is built with `--mode vm-test-destructive`, whose guard
  (`installer/d-i/dsi-vm-guard.sh`) aborts the installation unless the
  machine is a QEMU/KVM guest and the target is `/dev/vda` with the serial
  `DSI-DISPOSABLE-TEST-DISK` (set by the script on the disposable disk), and
  refuses any other fixed disk. Never boot VM test media on real hardware.
- An ed25519 key and a random sudo password are generated per run in the
  work directory and deleted at the end unless `--keep` is given.
- The guest reaches Debian only through `mirror-relay.py` on the host's
  loopback interface: GET/HEAD only, `deb.debian.org` and
  `security.debian.org` only, served from `https://deb.debian.org`. APT and
  the installer verify every file against the signed archive metadata, so the
  relay cannot alter what is installed. SSH is forwarded from `127.0.0.1`.

## Prerequisites

```bash
sudo apt-get install qemu-system-x86 qemu-utils ovmf xorriso cpio openssh-client openssl
```

With `/dev/kvm` readable and writable the guest is accelerated; otherwise it
is emulated (TCG) and an installation takes roughly one to two hours per
firmware.

## Getting the official Debian 13 netinst image

Download it from <https://www.debian.org/CD/netinst/> together with
`SHA256SUMS` and `SHA256SUMS.sign`, and verify:

```bash
gpgv --keyring /usr/share/keyrings/debian-role-keys.gpg SHA256SUMS.sign SHA256SUMS
grep ' debian-13.8.0-amd64-netinst.iso$' SHA256SUMS | sha256sum -c -
```

(`debian-role-keys.gpg` is in the `debian-keyring` package; the Debian CD
signing key is `DF9B 9C49 EAA9 2984 3258 9D76 DA87 E80D 6294 BE9B`.)

Where only `cdimage.debian.org` and `deb.debian.org` are reachable (the ISO
itself redirects to other mirrors), rebuild the identical image with jigdo:

1. Download `debian-13.8.0-amd64-netinst.jigdo` and `.template` from
   `https://cdimage.debian.org/debian-cd/current/amd64/jigdo-cd/`.
2. Fetch every `pool/...` file listed in the `[Parts]` section from
   `https://deb.debian.org/debian/` into one directory, run
   `jigdo-file make-image --image=X.iso --jigdo=X.jigdo --template=X.template files/`,
   then `jigdo-file print-missing ...` lists the few installer images under
   `dists/trixie/main/installer-amd64/` that are also needed.
3. Verify the result against the signed `SHA256SUMS` as above.

## Running

```bash
tests/virtual-machine/run-vm-tests.sh --check            # prerequisites only
tests/virtual-machine/run-vm-tests.sh \
    --iso debian-13.8.0-amd64-netinst.iso --sha256sums SHA256SUMS \
    --firmware bios,uefi --cpus 4 --memory 4096
```

Options: `--profile NAME` (default `generic-x86_64`), `--work DIR` (default
`tests/virtual-machine/work`, git-ignored), `--relay-port N` (default 3142),
`--proxy URL` to use an existing APT proxy such as apt-cacher-ng instead of
the relay, `--install-timeout`/`--boot-timeout` in minutes, `--keep`.

The exit status is 0 only if every check passed. `work/results.tsv` lists
each check as `firmware  check  pass|fail|skip  detail`.

## What is checked

Installation: unattended install finishes and powers off; the VM guard ran
before the installer and before partitioning (installer syslog).

First boot: key-based SSH login as the admin user; firmware type (BIOS or
UEFI); Debian 13; root on the disposable disk; sudo with the configured
password hash; `dsi-firstboot.service` recorded success; systemd reports
`running`; `dsi verify` passes; sshd refuses passwords and root logins; the
`inet dsi_filter` table is loaded with policy drop; Tailscale not joined; no
stress test ran; DSI logs written.

Remote-access safety net (real `systemd-run` path, `sudo` over SSH):
re-apply changes nothing; a firewall change arms the automatic revert, which
fires after the timeout and leaves SSH reachable; `dsi confirm` from a new
connection keeps a change.

Reboot: SSH returns with a new boot ID; the firewall is loaded at boot; the
first-boot service does not run again; `dsi verify` passes; headless lid
policy persisted; systemd reports `running`.

## Troubleshooting

- `work/<fw>/serial-install.log` is the installer's console (newt UI on
  `ttyS0`). If the installer stops on a question, the run fails within about
  five minutes naming it, e.g. `installer asked: [!!] Select your location
  (preseed gap)`.
- On a timeout the script saves the guest's screen to
  `work/<fw>/screen-<stage>-timeout.png`. While a stage runs, its QEMU
  monitor is at `work/<fw>/monitor-<stage>.sock`.
- After boot, `work/<fw>/installer-syslog.log`,
  `firstboot-journal.log` and `journal-previous-boot.log` are copied from
  the guest.
