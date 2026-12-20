# Review: `jtbrough/macbook-charge-limit`

- Repository: <https://github.com/jtbrough/macbook-charge-limit>
- Reviewed commit: `9bb39ab4ee03f59688cd36e3695b0a0ea8c25e2e` (2026-09-18)
- Reviewed by: development agent, 2026-12-20 (source review only; no hardware)
- Licence: MIT (compatible with this project's MIT licence; attribution kept in
  `third_party/macbook-charge-limit/LICENSE`)

## Files and pinned checksums (SHA-256)

| File | SHA-256 |
|---|---|
| `src/macbook-charge-limit.c` (352 lines) | `6ae28207410f2960aa61665e91a1b2274101c8bd829e5d426dc4ba820bd86041` |
| `LICENSE` | `c2fa27867e7f9e8736b8c0c5f7349224a2428ad263744ed65cdbad749c49e452` |
| `Makefile` (not vendored) | `0214e225543ab6b5fc457b0363dab03b054584379dd13cf52ff91f08e735e429` |

## What it does

A single C program with three verbs: `read`, `set <20..100>`, `reset`
(= `set 100`). It writes the 1-byte (`ui8`) SMC keys `BCLM` (battery charge
level max) and `BFCL` (documented upstream as "battery final charge level";
used by macOS tools to switch the MagSafe LED to green at the limit).

Access path: `ioperm(0x300, 32, 1)` then raw `inb`/`outb` on the Apple SMC data
port `0x300` and command port `0x304`, using the same handshake as the
current Linux `drivers/hwmon/applesmc.c` (wait for input-buffer-closed to
clear, wait for busy, write byte; read command `0x10`, write command `0x11`).

## Safety properties found

| Property | Present upstream? | Notes |
|---|---|---|
| Refuses non-Apple hardware | Yes | DMI `sys_vendor == "Apple Inc."` and `product_name` starts with `MacBook`. |
| Restricts which keys are written | Yes | Only `BCLM` and `BFCL`; no arbitrary key writes. |
| Input validation | Yes | `strtol` with full-string check, range 20..100. |
| Bounded waits | Yes | 24 polls with exponential back-off (~0.26 s max per wait). |
| Verifies after write | Partly | Re-reads and prints both keys; does not compare. |
| Locking against concurrent SMC access | **No** | The `applesmc` kernel driver uses the same ports. Concurrent access (e.g. `mbpfan` polling fans every second) can interleave port transactions. |
| Unloads `applesmc` | **No** | The operator's earlier manual procedure did this externally. |
| Skips writes when value already set | **No** | `set` always writes both keys. |
| Saves original values | **No** | `reset` writes 100, which may differ from factory values. |
| Key type/size check | **No** | Assumes both keys are `ui8`. True on the models tested (MacBookAir6,2 upstream; MacBookPro11,5 by the operator), unknown elsewhere. |
| Kernel lockdown awareness | **No** | `ioperm` fails under lockdown (Secure Boot); it fails cleanly with an error. |

Upstream reports testing only on MacBookAir6,2. The operator reports a
successful manual test on MacBookPro11,5 (both keys set to 60). The exact
charge cut-off when approaching 60 % from below has **not** been physically
validated.

## Integration decision (see ADR-009)

The source is vendored **unmodified** and compiled on the target only when the
operator opts in (`BATTERY_APPLE_SMC_ENABLE=true`). The DSI wrapper
`dsi-apple-smc-charge-limit` adds the missing properties:

1. Verifies the vendored source checksum before compiling and the binary
   checksum recorded at build time before every run.
2. Reads current values non-invasively via `applesmc` sysfs
   (`key_count`, `key_at_index`, `key_at_index_name`, `key_at_index_data`) and
   exits without touching hardware if they already match.
3. Saves the original `BCLM`/`BFCL` values once, before the first write, to
   `/var/lib/dsi/battery/apple-smc-original.env`.
4. Takes an exclusive `flock` on `/run/dsi/apple-smc.lock`.
5. Stops `mbpfan` if running (mbpfan restores automatic fan control on
   `SIGTERM`), and forces `fanN_manual=0` if any fan is still manual.
6. Unloads `applesmc` with `modprobe -r` (never `-f`). If that fails, aborts
   without writing.
7. Runs the helper, verifies the read-back matches, and always reloads
   `applesmc` and restarts `mbpfan` from an `EXIT` trap, even on error.

## Residual risks

- Direct port I/O is inherently below the kernel's resource management. If a
  future kernel or another tool touches the SMC while `applesmc` is unloaded,
  races remain possible (mitigated by stopping `mbpfan` and the lock).
- Exact restoration of non-100 original values is impossible with the
  upstream verbs if `BCLM` ≠ `BFCL` originally; an SMC reset
  (Shift+Control+Option+Power with the machine off) restores factory values.
- A pending kernel patch adds `charge_control_end_threshold` to `applesmc`.
  When available, prefer it (the module does so automatically).
