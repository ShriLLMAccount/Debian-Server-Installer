# Monitoring and diagnostics

DSI keeps monitoring deliberately small: a periodic snapshot, a CPU energy
logger and an operator-run thermal test. There is no Prometheus, Grafana or
web dashboard. Everything is stored as plain files under `/var/lib/dsi/`,
and the tools use only the Python standard library.

| Tool | Runs | Data |
| --- | --- | --- |
| `dsi-sysmon` | `dsi-sysmon.timer`, every `MONITORING_SNAPSHOT_INTERVAL_MIN` minutes (5) | `/var/lib/dsi/monitoring/sysmon-YYYY-MM-DD.jsonl` |
| `dsi-rapl-logger` | `dsi-rapl-logger.service`, continuously, if RAPL exists | `/var/lib/dsi/rapl/rapl-YYYY-MM-DD.csv` |
| `dsi-power-summary` | on demand | reads the RAPL files |
| `smartd` | `smartmontools.service` (`MONITORING_SMARTD=true`) | journal |
| `dsi-thermal-test` | **only when you run it** | `/var/lib/dsi/thermal/` |

Settings live in `/etc/dsi/dsi.conf` (`MONITORING_*`, `THERMAL_*`). The
module writes them to `/etc/dsi/monitoring.conf` and
`/etc/dsi/thermal.conf` for the tools.

## Snapshots (`dsi-sysmon`)

```bash
dsi-sysmon show            # one human-readable snapshot, nothing written
dsi-sysmon show --json
sudo dsi-sysmon snapshot   # what the timer runs: append one JSON line
```

A snapshot records:

- CPU, GPU, NVMe/disk and other temperatures from hwmon and thermal zones
- fan speeds (Apple SMC fans included)
- battery capacity, status, temperature, cycle count and thresholds
- memory and swap use, load and uptime
- usage of real filesystems (ext4, xfs, btrfs, vfat, …)
- SMART overall health for each disk, when `smartctl` is available
- the latest RAPL minute record, if the logger runs

Files older than `MONITORING_RETENTION_DAYS` (30) are deleted. A sensor that
is missing or returns an implausible value is recorded as missing. The
snapshot never fails because one source is unavailable.

Each snapshot line is appended whole and `fsync`ed. If the write fails
part-way (disk full), the file is cut back to its last complete line, and
`dsi-sysmon snapshot` exits 1 with "snapshot not recorded" in the journal
(`journalctl -u dsi-sysmon`). A partial last line left by a power cut is
dropped before the next snapshot is appended, so every line stays valid JSON.

To look back:

```bash
tail -n 1 /var/lib/dsi/monitoring/sysmon-$(date -u +%F).jsonl | python3 -m json.tool
```

## CPU energy (RAPL)

Intel (and recent AMD) processors estimate their own energy use in RAPL
counters (`/sys/class/powercap/intel-rapl*`): package, cores, uncore/iGPU,
DRAM and psys, depending on the CPU.

**This is CPU energy, not wall power.** The display, disks, Wi-Fi, fans,
battery charging and power-supply losses are not included. To know what the
laptop draws from the wall, use a plug-in power meter. DSI never converts
RAPL figures into "wall watts" with a guessed factor.

```bash
dsi-rapl-logger domains                    # which domains this CPU has
dsi-power-summary                          # daily summary
dsi-power-summary --period weekly --last 4
dsi-power-summary --period monthly --json
```

How the logger works:

- It samples every `MONITORING_RAPL_SAMPLE_SECONDS` (5 s) and writes one row
  per domain per completed UTC minute:
  `minute_utc,domain,label,energy_j,elapsed_s,avg_w,samples,invalid,coverage`.
- **Wraparound:** each counter wraps at its `max_energy_range_uj`. The logger
  corrects one wrap. When an interval is too long to tell how many wraps
  happened, it is marked invalid instead of guessed.
- **Invalid readings:** an interval whose average power exceeds
  `MONITORING_RAPL_MAX_PLAUSIBLE_WATTS` (400 W) is counted as invalid and not
  added.
- **Sampling delays and suspend:** time comes from the monotonic clock, so
  NTP steps do not distort the numbers. An interval that crosses minute
  boundaries is split proportionally. A gap much longer than the sampling
  interval (suspend, a stalled system) is not attributed to any minute.
- **Sensor disappearance:** a domain whose counter becomes unreadable is
  reported once and looked for again every 10 minutes.
- **No duplicate or corrupt rows:** each minute is appended whole and
  `fsync`ed; if a write fails part-way (disk full), the file is cut back to
  its last complete line and that minute is logged as not recorded, while
  the logger keeps running. Fields are CSV-quoted when needed. On start the
  logger truncates a torn last line (e.g. after a power cut) and never
  rewrites a minute that is already in the file, so restarts do not
  duplicate data.
- **Rotation:** one file per UTC day, deleted after
  `MONITORING_RAPL_RETENTION_DAYS` (400).
- `coverage` is the fraction of the minute (or, in summaries, of the period)
  with valid measurements. Summary averages divide energy by measured time
  and never extrapolate missing time.

On machines without RAPL (for example the HP EliteBook 8440p) the logger is
not installed, and the module says so.

## Disk health (SMART)

`smartd` monitors all disks with Debian's default configuration (DSI does
not change `/etc/smartd.conf`) and logs to the journal. On a machine with
only virtio, SD or eMMC storage it is not enabled.

To check:

```bash
journalctl -u smartmontools
sudo smartctl -H -A /dev/sda     # or /dev/nvme0
```

DSI does not send email. If you want alerts, configure smartd's `-m` option
or check `dsi-sysmon show` periodically.

## Thermal stress test (`dsi-thermal-test`)

The test runs `stress-ng` CPU workers while watching temperatures, and stops
the workload on any sign of trouble. **Provisioning never runs it.** You
start it by hand.

```bash
sudo dsi-thermal-test --check             # pre-flight checks only
sudo dsi-thermal-test --duration 10m      # asks for confirmation
sudo dsi-thermal-test --duration 3h --workers 8
```

Before starting (exit 2 = refused), it checks for:

- `stress-ng` installed
- a valid CPU temperature
- the CPU at least 5 °C below its cut-off
- the cut-off at least 5 °C below the CPU's own critical temperature
  (TjMax, from the hwmon `temp*_crit` attribute) when the CPU exposes it:
  above that point the CPU throttles itself, and the cut-off would never
  trigger
- the battery at least 3 °C below its cut-off, if a battery sensor is
  expected
- AC power online, when `THERMAL_REQUIRE_AC=true` and the machine has a
  battery (if AC cannot be verified, it refuses)
- your confirmation (`--yes` skips the prompt)

During the run it reads the sensors every `THERMAL_SAMPLE_SECONDS`
(default 2, at most 5: with Turbo a CPU can climb ~20 °C within seconds)
and stops the workload (exit 1) when:

- the CPU reaches `THERMAL_CPU_CUTOFF_C` (MacBook profile: 90 °C)
- the battery reaches `THERMAL_BATTERY_CUTOFF_C` (45 °C)
- 2 consecutive sensor readings are missing or invalid
- AC power is lost
- `stress-ng` exits early, fails or overruns
- it receives SIGINT or SIGTERM (Ctrl-C)

The workload runs in its own process group and is always terminated
(SIGTERM, then SIGKILL), even if the tool itself fails. Each run writes a
per-sample CSV and a JSON summary to `/var/lib/dsi/thermal/`.

The cut-offs stop a test early. They are **not** a replacement for the
hardware's own thermal protection, which DSI never disables.

### MacBookPro11,5 reference

These figures come from the owner's manual tests on one machine, before
DSI existed:

| Configuration | Result |
| --- | --- |
| Turbo on | CPU about 92 °C within seconds |
| Turbo off + mbpfan profile, 4 workers, 10 min | max 73 °C, average 70.9 °C |
| Turbo off + mbpfan profile, 8 workers, 10 min | max 77 °C, average 74.2 °C |
| Turbo off + mbpfan profile, 8 workers, 3 h | max 76 °C, average 72.8 °C; battery max 30 °C; GPU max 67 °C; 1,070 samples; all workers passed |

`dsi-thermal-test` on DSI itself has run only against simulated sensors so
far. Repeating these runs after provisioning is part of
[HARDWARE_VALIDATION_REQUIRED.md](HARDWARE_VALIDATION_REQUIRED.md).

## Checking that monitoring runs

```bash
sudo dsi verify monitoring
systemctl list-timers dsi-sysmon.timer
systemctl status dsi-rapl-logger
```
