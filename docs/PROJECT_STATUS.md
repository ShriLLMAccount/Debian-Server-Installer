# Project Status

_Last updated: 2026-12-20_

**Overall:** release-candidate development. Automated tiers pass; real
hardware is untested. **Not production-ready.**

Test tiers (ADR-014): `static`, `unit-mocked`, `container`, `vm-debian`
(QEMU, real Debian installer), `physical`. Details in `TEST_RESULTS.md`.

| Phase / area | Status | Highest tier reached | Notes |
|---|---|---|---|
| 1–2 Research, architecture, ADRs | Done | — | ADR-001…016 in `ARCHITECTURE_DECISIONS.md`; research notes in `docs/research/` |
| 3 Core engine (`bin/dsi`, `lib/`) | Done | container | Dry-run, journal/backups, rollback, remove, locking, process per module action (ADR-016) |
| 3 Configuration schema & validation | Done | unit | `configuration/schema.conf` (108 keys), parsed not sourced; example generated from the schema |
| 3 Profiles | Done | container | generic-x86_64, macbookpro11-5, hp-8440p, acer-aspire-v7; DMI-based detection |
| 4 Generic modules | Done | container | base, networking, ssh, firewall, updates, tailscale, headless, power, monitoring, diagnostics, containers |
| 5 Hardware modules | Done | container (simulated sysfs) | cooling (mbpfan), battery (kernel thresholds; Apple SMC gated, off), gpu (dGPU power-down, off) |
| 6 RAPL logger, sensors, sysmon, thermal test | Done | unit / container | Simulated sysfs traces; thermal test never runs automatically |
| 3b Installer media | Done | vm-debian (in progress) | Preseed generator, ISO remaster, USB writer (refusal paths tested), VM guard, first boot |
| 7–8 Tests & CI | Mostly done | — | Static, unit, ISO, container tiers on GitHub Actions; QEMU harness run manually |
| 9–11 Independent audit & fixes | In progress | — | Bugs found by testing so far: 14 (see `WORK_LOG.md`) |
| 12 Documentation & RC report | In progress | — | User guides being written |
| Physical hardware validation | Not possible for the agent | — | `HARDWARE_VALIDATION_REQUIRED.md` |
