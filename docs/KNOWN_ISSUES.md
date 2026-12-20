# Known Issues

_Last updated: 2026-12-20._ Severity: **High** = could cause harm or a
failed installation if hit; **Medium** = wrong or missing behaviour with a
workaround; **Low** = cosmetic or narrow; **Gap** = not tested (no known
defect).

| ID | Severity | Area | Description | Status / workaround |
|---|---|---|---|---|
| KI-001 | Gap | Installer | Real Debian 13 installs run only in QEMU (TCG emulation); no physical installation has been performed. | See `TEST_RESULTS.md` for the QEMU runs; physical checklist in `HARDWARE_VALIDATION_REQUIRED.md`. |
| KI-002 | Gap | VM tests | No KVM in the development sandbox: QEMU uses TCG; runs take 1–2 hours and are not part of CI. | Run `tests/virtual-machine/run-vm-tests.sh` on a host with `/dev/kvm`. |
| KI-003 | Gap | Battery (Apple SMC) | The vendored SMC helper's write path is exercised against a simulated device; its `key_at_index` read path cannot be simulated. SMC writes are disabled by default (`BATTERY_APPLE_SMC_ENABLE=false`). | Validate on the MacBook per the hardware checklist before enabling. |
| KI-004 | Medium | Tailscale, Docker CE | Repository key fingerprints (`TAILSCALE_REPO_KEY_FINGERPRINT`, `CONTAINERS_DOCKER_CE_KEY_FINGERPRINT`) are pinned but were not verified from the sandbox. The modules fail closed on a mismatch. | Verify the fingerprints from the vendors' sites before enabling. `CONTAINERS_SOURCE=debian` (default) needs no extra key. |
| KI-005 | Gap | Containers | Debian 13 packaging of Docker Compose (`docker-compose` package) was not installed in a real system. | Covered by the VM tier only if `CONTAINERS_ENABLE=true` is tested. |
| KI-006 | Gap | Installer | Only VM-test media built without `INSTALL_USER_PASSWORD_HASH` preseed a locked password (`!`); whether d-i accepts `!` is unverified because the VM harness always passes a generated hash. Normal media without a hash leave the password question to the installer. | Developers: pass a hash to vm-test builds (the harness does). |
| KI-007 | Medium | Power | Runtime settings applied by `tlp start` and `scripts/dsi-cpu-power` (e.g. `intel_pstate/no_turbo`) are not journalled; rollback/remove restore the configuration files, while the runtime value stays until reboot or until TLP re-applies. | Reboot after `dsi remove power` or `dsi rollback`. |
| KI-008 | Resolved | Rollback | Was: `dsi rollback --run ID --module M` marked the whole run as rolled back. This was not only cosmetic: after an automatic revert (always filtered to `ssh,firewall`) `rollback --last` skipped the run, and a manual partial rollback made the automatic revert skip the remote-access modules. Fixed in 0.9.0-rc1: per-module record, `partially-rolled-back` status (bug 27 in `CHANGELOG.md`). | — |
| KI-009 | Gap | Power, diagnostics | `dsi verify` for power and diagnostics needs a real systemd host; not covered by the container tier. | Covered in the VM tier through `dsi verify`. |
| KI-010 | Low | Engine | In environments without systemd, daemons started by package maintainer scripts during `dsi apply` inherit the run-lock file descriptor and can block later runs until they exit. Debian 13 with systemd is unaffected (daemons are started by systemd). | Restart such daemons, or run on systemd. |
| KI-011 | Gap | USB writer | `installer/write-usb.sh` refusal paths are tested; an actual write to a USB stick is not (no device in the sandbox, by design). | Operator test on a spare stick. |
| KI-012 | Low | CI | `actions/checkout@v4` is referenced by tag, not by commit SHA. | Pin after review. |
| KI-013 | Low | Installer (accessibility) | DSI media disable Debian's automatic start of the speech-synthesis installer after 30 s (it would override the DSI default entry). The speech entry stays in the BIOS menu (hotkey `s`). | Choose it manually when needed. |
| KI-014 | Low | VM tests | Guests installed by the VM harness keep `Acquire::http::Proxy` pointing at the test relay (`10.0.2.2`). Test artefact only; real media use `INSTALL_HTTP_PROXY` as configured (empty by default). | — |
| KI-015 | Gap | MacBook battery | Charge stop near 60 % when charging from below (`BCLM`/`BFCL`=60) has never been validated. | Hardware checklist. |
| KI-016 | Gap | GPU (opt-in) | `dsi-dgpu.service` checks for an external display once, when it starts at boot. A display that the GPU driver detects only later (or a connector that reports `unknown`) is not seen, so with `GPU_DGPU_POWER=off` an external monitor wired to the dGPU (MacBookPro11,5) may stay dark. The feature is off by default and not physically validated. | Keep `GPU_DGPU_POWER=keep` when an external monitor is used; checklist item in `HARDWARE_VALIDATION_REQUIRED.md`. |
| KI-017 | Low | Networking (opt-in) | With `NETWORK_MANAGE=true`, changing `NETWORK_INTERFACE` leaves DSI's file for the previous interface (`/etc/network/interfaces.d/dsi-<old>`) in place, so that interface keeps DHCP. Deliberate for now: removing it automatically could take away the configuration of the interface the admin is connected through. | Delete the old `dsi-<iface>` file by hand, from the console. |
