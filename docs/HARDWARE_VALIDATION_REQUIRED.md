# Hardware Validation Required

Nothing in this repository has been validated on physical hardware by the
development agent. This checklist lists what an operator must verify on each
machine. It is expanded as features are implemented.

## MacBookPro11,5

- [ ] Battery stops charging near 60 % when approaching from below with
      `BCLM`/`BFCL` = 60 (never validated).
- [ ] External display behaviour with the discrete GPU powered down
      (expected to stop working — see `docs/research/hardware-interfaces.md`).

## HP EliteBook 8440p

- [ ] Legacy BIOS installation path.

## Acer Aspire V7

- [ ] UEFI/Secure Boot installation path.
