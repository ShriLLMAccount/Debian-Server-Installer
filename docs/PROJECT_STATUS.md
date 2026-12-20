# Project Status

_Last updated: 2026-12-20_

**Status: Potentially ready for physical validation — VM-tested, physical hardware untested. Not approved for production deployment.**

**Overall (0.9.0-rc1):** automated tiers pass, and an unattended Debian 13
installation with first-boot provisioning passes in QEMU (UEFI 35/35, BIOS
34/35 with the failure a harness defect, since fixed). No physical laptop
installation has been attempted.

**Closed out on 2026-12-20; retained for future use, not actively deployed.**
See "Project closeout" in [`HANDOFF.md`](HANDOFF.md) for the conditions on
any future deployment and how to resume. Battery, cooling, GPU and
power-management functions need physical validation
([`HARDWARE_VALIDATION_REQUIRED.md`](HARDWARE_VALIDATION_REQUIRED.md)).
Independent external auditing is deferred.

Test tiers (ADR-014): `static`, `unit-mocked`, `container`, `vm-debian`
(QEMU, real Debian installer), `physical`. Details in `TEST_RESULTS.md`.

| Phase / area | Status | Highest tier reached | Notes |
|---|---|---|---|
| 1–2 Research, architecture, ADRs | Done | — | ADR-001…017 in `ARCHITECTURE_DECISIONS.md`; research notes in `docs/research/` |
| 3 Core engine (`bin/dsi`, `lib/`) | Done | container | Dry-run, journal/backups, rollback, remove, locking, process per module action (ADR-016) |
| 3 Configuration schema & validation | Done | unit | `configuration/schema.conf` (108 keys), parsed not sourced; example generated from the schema |
| 3 Profiles | Done | container | generic-x86_64, macbookpro11-5, hp-8440p, acer-aspire-v7; DMI-based detection |
| 4 Generic modules | Done | container | base, networking, ssh, firewall, updates, tailscale, headless, power, monitoring, diagnostics, containers |
| 5 Hardware modules | Done | container (simulated sysfs) | cooling (mbpfan), battery (kernel thresholds; Apple SMC gated, off), gpu (dGPU power-down, off) |
| 6 RAPL logger, sensors, sysmon, thermal test | Done | unit / container | Simulated sysfs traces; thermal test never runs automatically |
| 3b Installer media | Done | vm-debian (UEFI run 7: 35/35; BIOS run 6: 34/35, the failure a harness defect) | Preseed generator, ISO remaster (verified input, tracked files only), USB writer (refusal paths tested), VM guard, first boot |
| 7–8 Tests & CI | Mostly done | — | Static, unit (138 bats, 128 pytest), ISO (41), container (11) on GitHub Actions; QEMU harness run manually (no KVM: ~40 min per install) |
| 9–11 Independent audit & fixes | Rounds 1 and 2 done | — | 41 bugs found and fixed in total (`CHANGELOG.md`): 13 by the test tiers before the RC build, 7 by real VM installs, 21 by audit (round 1: 12, round 2: 9); 8 are marked Safety/Security. Areas reviewed are listed in `WORK_LOG.md` |
| 12 Documentation & RC report | Mostly done | — | User guides, recovery, security model, hardware checklist; `RC_REPORT.md` written, its QEMU section waits for the VM results |
| Physical hardware validation | Not possible for the agent | — | `HARDWARE_VALIDATION_REQUIRED.md` |
