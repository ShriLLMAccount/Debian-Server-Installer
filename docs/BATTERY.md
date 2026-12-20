# Battery charge limits

A laptop used as a server sits on AC power around the clock. Keeping the
battery at 100 % and warm ages it quickly. The `battery` module caps the
charge level where the hardware allows it. On Apple machines, writing
directly to the SMC is a separate, explicit opt-in.

Related: [MODULES.md](MODULES.md) (module reference),
[HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md) (what has
not been checked on real machines), and
[research/apple-smc-charge-limit-review.md](research/apple-smc-charge-limit-review.md)
(source review of the vendored SMC helper).

## Configuration

| Key | Default | Meaning |
| --- | --- | --- |
| `BATTERY_ENABLE` | `true` | Run the module. |
| `BATTERY_METHOD` | `auto` | `auto`, `sysfs`, `apple-smc` or `none`. |
| `BATTERY_CHARGE_STOP` | `80` (MacBook profile: `60`) | Stop charging at this level (20–100; 100 means no limit). |
| `BATTERY_CHARGE_START` | `0` | Resume charging below this level; `0` leaves the start threshold alone. |
| `BATTERY_APPLE_SMC_ENABLE` | `false` | Explicit opt-in to direct Apple SMC writes. |
| `BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL` | `false` | Allow SMC writes on MacBooks other than the validated list (only MacBookPro11,5). |

With `auto`, the module picks the first available method:

1. **Kernel thresholds** (`sysfs`): a battery that exposes
   `/sys/class/power_supply/BAT*/charge_control_end_threshold`.
2. **Apple SMC** (`apple-smc`): an Apple MacBook with `applesmc`, **only if**
   `BATTERY_APPLE_SMC_ENABLE=true`. Otherwise the module says the method is
   available but disabled, and skips.
3. Nothing: the module reports that the machine has no supported interface
   and skips. It does not try vendor-specific workarounds.

## Kernel thresholds (preferred)

Many ThinkPads, recent ASUS, Dell, Huawei, Samsung and some other laptops
support `charge_control_end_threshold` (and often
`charge_control_start_threshold`) in the mainline kernel.

- The thresholds are written by one owner, `dsi-battery-threshold.service`,
  at every boot (they are lost on reboot on many machines). TLP's own battery
  settings are not used, so two tools never fight over the same value.
- Writes are ordered so that start < end holds at every step, because
  several drivers reject a write that would briefly invert the pair.
- Some firmware accepts only specific values (for example 50/60/80/100). The
  module reads back each value and warns when it differs from the request.
- The original thresholds are saved once in
  `/var/lib/dsi/battery/sysfs-original.env` and restored by
  `dsi remove battery`.

Status:

```bash
sudo /usr/local/lib/dsi/dsi-battery-threshold status
```

## Profiles

| Profile | Expected method | Notes |
| --- | --- | --- |
| MacBookPro11,5 | `apple-smc` (opt-in) | Target 60 %. A pending kernel patch adds `charge_control_end_threshold` to `applesmc`; `auto` will prefer it once your kernel has it. |
| HP EliteBook 8440p | none expected | The mainline kernel exposes no charge-threshold interface for this model; the module will most likely skip. |
| Acer Aspire V7 | none expected | Same: no mainline threshold interface is known; the module will most likely skip. |
| Generic | whatever the kernel offers | |

Without a charge limit, the best you can do is keep the machine cool (the
`cooling` and `power` modules) and, if the battery is not needed as a UPS,
store it at about 50 % outside the machine. Never run a swollen battery:
remove it and dispose of it properly.

## Apple SMC charge limit (MacBook, opt-in)

Apple laptops keep the charge limit in the System Management Controller
(SMC) keys `BCLM` (battery charge level max) and `BFCL` (final charge
level, used for the MagSafe LED). Mainline Linux cannot set them yet. DSI
can set them through the vendored, reviewed
[`jtbrough/macbook-charge-limit`](../third_party/macbook-charge-limit/UPSTREAM)
helper (MIT, pinned commit, SHA-256-checked sources).

This writes directly to SMC I/O ports, below the kernel's driver. That is
why it is off by default and fenced in.

### Before you enable it

Read the residual risks in the
[source review](research/apple-smc-charge-limit-review.md#residual-risks).
In short:

- The writes were tested manually on one MacBookPro11,5: `BCLM`/`BFCL`
  accepted 60 and read back 60. **Whether charging from below actually stops
  at 60 % has not been validated.** Check it yourself (below).
- An SMC reset (machine off: Shift+Control+Option+Power) restores factory
  values if anything goes wrong.
- Secure Boot with kernel lockdown blocks direct port access; DSI refuses to
  configure it then.

### Enabling

In `/etc/dsi/dsi.conf`:

```
BATTERY_APPLE_SMC_ENABLE=true
BATTERY_CHARGE_STOP=60
```

Then `sudo dsi apply battery`. The module:

1. checks the model against the validated list (MacBookPro11,5) and refuses
   on other models unless `BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL=true`
2. refuses under kernel lockdown
3. verifies the vendored source checksums, builds the helper with gcc,
   installs it as `/usr/local/lib/dsi/macbook-charge-limit` and records its
   SHA-256
4. installs `dsi-apple-smc-charge-limit.service`, ordered before
   `mbpfan.service`, which applies the limit at boot.

Each run of the wrapper `/usr/local/lib/dsi/dsi-apple-smc-charge-limit`:

- takes an exclusive lock (`/run/dsi/apple-smc.lock`)
- verifies the helper checksum before running it
- reads the current values and **writes nothing if they already match**
- saves the original `BCLM`/`BFCL` once, before the first write
  (`/var/lib/dsi/battery/apple-smc-original.env`)
- stops `mbpfan` and returns the fans to SMC automatic control
- unloads `applesmc` with a plain `modprobe -r`, never `-f`; if the module is
  in use, it stops without writing
- writes, reads back and verifies both keys
- **always** reloads `applesmc` and restarts `mbpfan`, from an exit trap,
  even after an error

```bash
sudo /usr/local/lib/dsi/dsi-apple-smc-charge-limit status
```

### Validating the cutoff (do this once)

1. Discharge to about 45 % on battery.
2. Connect AC and log `cat /sys/class/power_supply/BAT0/capacity` and
   `status` every minute (`dsi-sysmon snapshot` records both).
3. Expected: charging stops at about 60 % and `status` changes to
   `Not charging` (or `Full`). If it charges past 65 %, turn the SMC
   method off (below) and report the result in
   [HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md).

### Undoing it

- Set `BATTERY_APPLE_SMC_ENABLE=false` (or `BATTERY_METHOD=none`) and run
  `sudo dsi apply battery`: the boot service and its configuration are
  removed, so DSI writes to the SMC no more. This performs **no** SMC
  write, so the limit already in the SMC stays; the helper and the recorded
  originals are kept for the next step. `dsi verify battery` reports the
  service as drift while the opt-in is off but the service is still
  installed.
- `BATTERY_ENABLE=false` only skips the module (as for every module); it
  does not stop a service that is already installed.
- `sudo dsi remove battery` restores the recorded original values through
  the wrapper, then removes the service and configuration.
- If `BCLM` and `BFCL` were different originally, the helper can set only
  one value for both, so it restores both to the original `BCLM` and says
  so (100 % if no original was recorded or it is outside 20–100). An SMC
  reset restores factory values.
- `dsi rollback` removes the files of a run but **does not write to the
  SMC**: the limit stays until it is changed or the SMC is reset. The
  module prints a reminder.

## Monitoring the battery

`dsi-sysmon show` prints each battery's capacity, status and temperature;
the periodic snapshots also record the cycle count and the charge thresholds
where the kernel exposes them. The thermal diagnostic aborts
when the battery passes `THERMAL_BATTERY_CUTOFF_C` (45 °C by default); see
[MONITORING.md](MONITORING.md).
