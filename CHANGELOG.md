# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [0.9.0-rc1] — unreleased

First release candidate. Not yet validated on physical hardware; see
`docs/HARDWARE_VALIDATION_REQUIRED.md` and `docs/TEST_RESULTS.md`.

### Added

- **Provisioning engine** (`bin/dsi`): `detect`, `profiles`, `plan`, `apply`, `verify`, `status`,
  `remove`, `rollback`, `confirm`, `configure`, `config`, `validate`,
  `modules`, `runs`, `wifi-add`, `version`. Works on a fresh installation (first boot)
  and on an existing Debian 13 system. Idempotent, dry-run (`plan`),
  per-module selection, unattended runs from a configuration file, a journal
  and backups for every change, rollback by run and module.
- **Configuration**: `KEY=VALUE` files validated against
  `configuration/schema.conf` (types for disk paths, users, hostnames,
  networks, ports, fingerprints, …) and never sourced. Layers: defaults →
  hardware profile → `/etc/dsi/dsi.conf` → `--set`.
- **Hardware detection and profiles**: generic x86-64, MacBookPro11,5,
  HP EliteBook 8440p, Acer Aspire V7; BIOS and UEFI; graceful degradation
  when hardware features are missing.
- **Modules**: base, networking, ssh, firewall (nftables), updates,
  tailscale (opt-in, never joins automatically), headless, power (TLP,
  turbo, CPU policy, PowerTOP diagnostics), cooling (mbpfan on Apple),
  battery (kernel thresholds; Apple SMC behind a separate opt-in), gpu
  (optional dGPU power-down, off by default), monitoring, diagnostics,
  containers (opt-in Docker Engine + Compose, no workloads).
- **Remote-session safety net**: ssh/firewall changes made over SSH need
  confirmation and are reverted automatically unless `dsi confirm` is run
  from a new session.
- **Fresh-install automation** (`installer/`): preseed generator, ISO
  remastering of the official Debian 13 netinst (checksum-verified), first
  boot provisioning service, `write-usb.sh` with typed confirmation, and
  VM-test media guarded to run only on QEMU/KVM with a disposable disk.
- **Python tools** (standard library only): `dsi-sysmon` snapshots,
  `dsi-rapl-logger` (one-minute CPU energy records with wrap, gap and
  plausibility handling), `dsi-power-summary` (daily/weekly/monthly),
  `dsi-thermal-test` (stress-ng with CPU/battery/AC/sensor cut-offs, never
  run automatically).
- **Tests**: ShellCheck, ruff, black, configuration, secret and third-party
  checks; bats unit tests with simulated sysfs/procfs; pytest; Debian 13
  container scenarios; ISO remaster tests; a QEMU harness for unattended
  BIOS/UEFI installs on disposable disks (`tests/virtual-machine/`); GitHub
  Actions CI.
- **Documentation**: README, installation, administration, modules,
  networking, battery, monitoring, recovery, security model, architecture
  decisions (ADR-001 to ADR-016), known issues, hardware validation
  checklist, test results, handoff notes.

### Fixed during development

Bugs found by the test tiers before the first release candidate:

1. Modules ran without working errexit, so a failing command could be
   reported as success (now one process per module action, ADR-016).
2. Change flags were lost in `render | ensure_file` pipelines, which skipped
   reloads and the SSH/firewall auto-revert (`shopt -s lastpipe`).
3. `dsi apply <unknown-module>` reported success; `rollback --module`
   accepted unknown names.
4. An unknown profile could pass `dsi validate`.
5. `--firstboot` did not imply `--keep-going`.
6. Temporary directories leaked on every call.
7. Proxy ports with leading zeros broke validation (octal arithmetic).
8. Run IDs could collide within one second.
9. List helpers returned the status of their last loop iteration, aborting
   modules under errexit.
10. The firewall module widened `/etc/dsi` permissions, and removal did not
    restore them; directory mode/owner changes are now journalled.
11. **Safety:** `sudo dsi apply` over SSH was not recognised as remote,
    because sudo removes `SSH_*` variables, so no auto-revert was armed. Now
    detected through the process ancestry and logind.
12. Without systemd, the revert timer inherited the run lock and its
    rollback was always refused.
13. The documented confirmation prompt for ssh/firewall over SSH was
    missing.
14. Debian's own isolinux menus (`gtk.cfg`, `spkgtk.cfg`) overrode the DSI
    boot entry, so unattended installs sat in the graphical installer
    (found by a real Debian 13 VM install).
15. Preseeding the language without the country made the installer ask for
    the location (found by a real VM install).
16. The VM disk serial was longer than virtio-blk's 20-byte limit, so the
    installer guard (correctly) refused the disposable disk (found by a real
    VM install).
17. **Safety:** the automatic revert gave up at once if another dsi process
    held the lock, and checked for a confirmation before taking it; it now
    waits for the lock and decides under it (audit).
18. `dsi confirm` could stop a revert that had just started, leaving a
    half-reverted run; it now waits for the lock and reports a confirmation
    that came too late (audit).
19. After a rollback or remove with SSH socket activation, `ssh.socket` was
    not restarted, so a restored port applied only after a reboot (audit).
20. `dsi wifi-add` exited silently if `wpa_passphrase` failed (audit).
21. **Safety:** numbers written with a leading zero were accepted as decimal
    but rendered as typed; nftables reads `tcp dport 022` as octal (port
    18) while sshd reads 22, so `SSH_PORT=022` would firewall SSH off.
    Numeric settings are now stored in canonical decimal (audit).
22. Malformed IPv6 addresses (nine groups, `:::`) passed validation, and
    IPv4 octets or prefix lengths with leading zeros were accepted (audit).
23. The VM test relay refused APT's percent-encoded package names, so the
    installer's security-update step failed (found by a real VM install).
24. The VM harness could not detect a waiting installer dialog because the
    installer's status-line clock kept the serial log "active".
25. **Security:** `build-iso.sh` copied the whole checkout onto the medium,
    so an untracked file (notes, a filled-in configuration, a key) next to
    the code reached every installation. Only tracked files are copied now;
    untracked ones are named in a warning, and tracked symlinks are copied
    as links, never their targets (audit).
26. `build-iso.sh` built from an unverified ISO when `--sha256sums` was
    left out. Verification is now required unless `--no-verify` is given,
    and `BUILD-INFO` records `input_iso_verified` (audit).
27. **Safety:** a rollback of part of a run marked the whole run as rolled
    back. A manual partial rollback then made the automatic revert skip the
    SSH and firewall changes it was armed for, and after an automatic
    revert `rollback --last` chose the revert run instead of the rest of
    the original run. Rollback is now recorded per module
    (`partially-rolled-back`), a module is never reverted twice, and
    `rollback --last` skips rollback runs (audit; was KI-008).
28. **Safety:** withdrawing the Apple SMC opt-in
    (`BATTERY_APPLE_SMC_ENABLE=false`) or setting `BATTERY_METHOD=none` only
    skipped the battery module, so the boot service kept writing `BCLM`/
    `BFCL` at every boot while the module reported the method as disabled.
    The next `dsi apply battery` now removes the service (without an SMC
    write) and `dsi verify` reports a leftover service as drift (audit).
29. First-boot provisioning hung forever in the power module: multi-user.
    target waited for `dsi-firstboot.service`, and `systemctl enable --now
    tlp.service` waited for multi-user.target (a deadlock). The first-boot
    unit no longer delays multi-user.target, and blocking systemctl jobs
    started by DSI have a time limit (found by a real VM install).
30. The thermal test accepted a sampling interval of up to 60 s (a CPU
    with Turbo can pass the cut-off by ~20 °C in that time) and a CPU
    cut-off at or above the CPU's own critical temperature, where the
    cut-off can never trigger. The interval is now 1–5 s and such a cut-off
    is refused before the workload starts. An unparseable `--duration`
    (`infh`) gave a traceback instead of exit 3 (audit).
31. The RAPL logger wrote each minute with one `os.write`, which may write
    only part of the data (e.g. when the disk fills). The torn line then
    ended up inside the file once the next minute was appended, where the
    start-up repair cannot see it, and a write error stopped the logger.
    Writes now complete or are cut back to the last whole line, a failed
    minute is logged and skipped, and fields are CSV-quoted (audit).
32. The updates module promised security updates only, but Debian 13's
    default `50unattended-upgrades` also allows the release's main archive
    (point-release updates), and DSI's file only commented on it. The list
    is now replaced by the Debian-Security origins, checked with the real
    `apt-config` parser, and `dsi verify` reports extra origins (audit).
33. With `HEADLESS_DISABLE_SLEEP=false` the headless module unmasked a sleep
    target whenever any earlier run had masked it, even when that run was
    rolled back and the admin masked the target again afterwards. A mask
    now counts as DSI's only while DSI's last journalled event for the unit
    is that mask (audit).
34. Run ids were `<UTC second>-<PID>` and runs list in text order, so two
    runs started in the same second could list out of order (PID 1003
    before 998). That order decides `rollback --last`, the state `dsi
    remove` restores and the headless mask history. The PID is now padded
    to 7 digits (audit).
35. `dsi rollback --run` refused the `ID.N` run ids that DSI itself creates
    for a second run in the same second and process (audit).
36. `dsi-sysmon` appended each snapshot with one `os.write` and no repair,
    so a short write or a power cut could merge two snapshots into one
    invalid JSON line, and a write error ended in a traceback. Snapshots now
    use the same all-or-nothing append as the RAPL logger (now shared,
    `append_lines`), which also drops a partial last line first (audit).
37. **Safety:** `write-usb.sh` skipped its check of the build info inside
    the image when `xorriso` was not installed, so a renamed VM-test image
    without its sidecar was not refused by the writer (the installer guard
    still refuses real hardware). The writer now requires `xorriso` (audit).
38. `dsi wifi-add` read the SSID and passphrase with `read -r`, which drops
    leading and trailing spaces. Both may contain them, so such a network
    got a PSK derived from the wrong passphrase and never connected (audit).
39. `dsi wifi-add` passed the SSID to awk with `-v`, which turns a backslash
    into an escape sequence, so re-adding such an SSID kept the old block
    (and old PSK) next to the new one (audit).
40. **Safety:** with `NETWORK_MANAGE=true` the networking module checked only
    `/etc/network/interfaces` for an existing configuration of the
    interface. An interface the admin had configured in a file under
    `interfaces.d/` (or as a bridge port or bond slave) got DSI's DHCP
    stanza as well, and ifupdown applies both at the next boot, changing
    the network setup of a remote machine. Every ifupdown file DSI does not
    own is now checked, and DSI warns when `interfaces.d` is not sourced
    (audit).
41. The VM harness's "no stress test running or logged" check grepped the
    journal for `stress-ng:` and matched sudo's own log entry of the check
    command, so it failed whenever that entry was flushed in time (found by
    a real VM install; test harness only).
