# Handoff

_Last updated: 2026-12-20 (development agent, branch `claude/eager-dirac-eq2uvr`)_

## Current state in one paragraph

The provisioning engine (`bin/dsi`, `lib/`, 14 modules, 4 hardware profiles),
the Python tools (RAPL logger, sensors, sysmon, power summary, thermal stress
test), the installer tooling (preseed generator, ISO remaster, USB writer,
first-boot service, VM guard) and the test tiers static, unit, container and
QEMU are implemented and committed. Static, unit, ISO-remaster and container
tests pass locally and on GitHub Actions. A real unattended Debian 13.8
installation in QEMU (BIOS) was started from the official netinst image; see
`docs/TEST_RESULTS.md` for whether it completed. Nothing has run on physical
hardware. **Not production-ready.**

## How to resume

1. Read `AGENTS.md`, then the tail of `docs/WORK_LOG.md` (newest entries are
   at the bottom), then `docs/KNOWN_ISSUES.md`.
2. `git log --oneline` on the development branch; never merge to `main`
   without the owner's approval.
3. `scripts/run-tests.sh` (fast) must pass before and after any change;
   `scripts/run-tests.sh --integration` adds the ISO and container tiers.
4. Open work, in order:
   - Finish the QEMU tier: BIOS and UEFI runs of
     `tests/virtual-machine/run-vm-tests.sh` (instructions in
     `tests/virtual-machine/README.md`) and record results.
   - Independent audit pass (Phase 9–11) and regression.
   - Remaining user documentation and the release-candidate report.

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
