# Handoff

_Last updated: 2026-12-20 (development agent, branch `claude/eager-dirac-eq2uvr`)_

**Status: Potentially ready for physical validation — VM-tested, physical hardware untested. Not approved for production deployment.**

## Project closeout (2026-12-20)

The owner closed the assignment on 2026-12-20. Their MacBook Pro runs a
working Debian installation and will not be reinstalled just to validate
DSI. The project is **retained for future use** (disaster recovery and
provisioning of future x86-64 machines), **not actively deployed**.

- No physical laptop installation has been attempted.
- Hardware-specific battery, cooling, GPU and power-management functions
  require physical validation: `HARDWARE_VALIDATION_REQUIRED.md` is the
  checklist, kept unchanged.
- The installer must not be deployed merely to replace a functioning
  operating system.
- Any future deployment requires current backups, operator review of the
  configuration and generated preseed, and explicit operator confirmation
  before any disk is modified.
- Independent external auditing remains deferred (both audit rounds were by
  the development agent).
- Test, QEMU and audit results are unchanged: `TEST_RESULTS.md`,
  `RC_REPORT.md`, `KNOWN_ISSUES.md`, `CHANGELOG.md`.

## Current state in one paragraph

The provisioning engine (`bin/dsi`, `lib/`, 14 modules, 4 hardware profiles),
the Python tools (RAPL logger, sensors, sysmon, power summary, thermal stress
test), the installer tooling (preseed generator, ISO remaster, USB writer,
first-boot service, VM guard) and the test tiers static, unit, container and
QEMU are implemented and committed. Static, unit, ISO-remaster and container
tests pass locally and on GitHub Actions. A real unattended Debian 13.8
installation in QEMU (BIOS) passed the installer, SSH, sshd/firewall
hardening, automatic revert and reboot checks (run 5); first-boot
provisioning deadlocked there (bug 29, fixed) and completed in run 6 (34
of 35 checks; the failure was a harness defect, bug 41). UEFI run 7 passed
all 35 checks. `docs/TEST_RESULTS.md` has the current
results. Nothing has run on physical hardware.

## How to resume

1. Read `AGENTS.md`, then the tail of `docs/WORK_LOG.md` (newest entries are
   at the bottom), then `docs/KNOWN_ISSUES.md`.
2. `git log --oneline` on the development branch; never merge to `main`
   without the owner's approval.
3. `scripts/run-tests.sh` (fast) must pass before and after any change;
   `scripts/run-tests.sh --integration` adds the ISO and container tiers.
4. Open work, in order:
   - QEMU tier: done for this release candidate (BIOS run 6, UEFI run 7).
     Optional: a BIOS re-run with the current tree (run 6 used 8a4a3cd).
     Each run takes about 55–70 min under TCG; a background task in this
     sandbox is stopped after 2 hours, so run one at a time. **Do not edit `run-vm-tests.sh` while a run is executing**:
     bash reads the script as it goes, and run 6 ended with a spurious
     "p: unbound variable" after such an edit.
   - Audit round 2 is done (bugs 32–40; `WORK_LOG.md` lists the areas and
     what was found, including `write-usb.sh`, `wifi-add.sh` and
     `networking`). Not read line by line in either round: the `power` and
     `diagnostics` modules and `installer/generate-preseed.sh`.
   - `docs/RC_REPORT.md` is complete for 0.9.0-rc1. Next is physical
     validation by the owner (`HARDWARE_VALIDATION_REQUIRED.md`), only on a
     spare machine or one whose data is backed up, never to replace a
     working installation without need.
5. After a long pause, check that the Debian 13 point release the QEMU tier
   uses (13.8.0, `tests/virtual-machine/README.md`) is still current, then
   run `scripts/run-tests.sh` to confirm the toolchain; a QEMU run is
   optional.

## Environment notes for the next agent

- Cloud environment "Debian-Server-Installer" (personal) allows
  `deb.debian.org` and `cdimage.debian.org` and installs the test tools in its
  setup script. The setup script has not yet been proven by a fresh session.
- `cdimage.debian.org` redirects ISO downloads to mirror hosts outside the
  allow-list. Rebuild the official ISO with jigdo instead (it fetches parts
  from `deb.debian.org`) and verify it against the signed `SHA256SUMS`:
  `tests/virtual-machine/README.md` has the exact steps.
- Start Docker for the container tier: `nohup dockerd >/tmp/dockerd.log 2>&1 &`.
- No `/dev/kvm`: QEMU runs under TCG; an install takes roughly 1–2 hours.
- The sandbox's tar wrapper rewrites absolute symlinks when extracting
  archives it did not create; the container tier therefore runs inside Docker
  rather than on an extracted root file system. Do not work around the wrapper.

## Decisions waiting for the owner

- **Tailscale on the MacBook profile:** the brief lists "Tailscale + SSH". The
  module is implemented (never joins automatically) but the profile leaves
  `TAILSCALE_ENABLE=false`, because the pinned repository key fingerprint
  (`TAILSCALE_REPO_KEY_FINGERPRINT`) could not be verified from the sandbox.
  Verify it against <https://pkgs.tailscale.com/stable/#debian-trixie>, then set
  `TAILSCALE_ENABLE=true` in `/etc/dsi/dsi.conf` or in the profile.
- **Docker repository key** (`CONTAINERS_DOCKER_CE_KEY_FINGERPRINT`, used
  only with `CONTAINERS_SOURCE=docker-ce`): same situation. The default
  source is the Debian archive, which needs no extra key.
- **GitHub Actions pinning:** `actions/checkout@v4` is referenced by tag;
  pin it to a reviewed commit SHA.
