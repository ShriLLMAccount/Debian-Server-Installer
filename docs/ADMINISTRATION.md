# Administration

Day-to-day use of the `dsi` command on a provisioned server. Every command
that changes the system needs root; `dsi plan` and the read-only commands do
not (some read-only output is more complete as root).

## Configuration

- `/etc/dsi/dsi.conf` (mode 0600): `KEY=VALUE` lines, `#` comments. It is
  parsed, never executed. Keys, types and defaults:
  `configuration/schema.conf`; every key with its description:
  `configuration/dsi.conf.example`.
- Precedence (lowest to highest): schema default → hardware profile
  (`profiles/<name>/profile.conf`) → `/etc/dsi/dsi.conf` → `-s KEY=VALUE`.
- `sudo dsi configure` runs a wizard and writes the file;
  `dsi config --sources` shows every effective value and where it came from;
  `dsi validate` checks the file and stops on unknown keys or invalid values.
- The profile is detected from DMI data (`dsi detect`); set `DSI_PROFILE` or
  `-p NAME` to override. `dsi profiles` lists them.

## Applying changes

```bash
sudo dsi plan                     # dry run of all enabled modules
sudo dsi apply                    # converge all enabled modules
sudo dsi apply power battery      # only these modules
sudo dsi -s POWER_TURBO=enabled plan power   # try a value without editing the file
sudo dsi verify                   # check the converged state (exit 1 on drift)
```

- Runs are idempotent: a second `apply` changes nothing and creates no new
  backups.
- A module that fails stops the run (earlier changes stay journalled);
  `--keep-going` (or `DSI_KEEP_GOING=true`) continues with the others.
- Disabled modules (`<MODULE>_ENABLE=false`) are skipped; modules whose
  hardware is absent skip themselves with a reason.
- Over SSH, changes to `ssh`/`firewall` ask for confirmation and arm an
  automatic revert; run `sudo dsi confirm` from a **new** SSH session once
  you have checked that it still works (see `RECOVERY.md`).
- `--unattended` never prompts; without `--yes` it declines confirmations.

## Runs, rollback and removal

```bash
sudo dsi runs                         # id, status, command
sudo dsi rollback --last              # undo what is left of the newest run (see RECOVERY.md)
sudo dsi rollback --run ID [--module M,N]
sudo dsi remove MODULE...             # back to the state before DSI managed it
```

Each run directory `/var/lib/dsi/runs/<id>/` holds `journal.tsv` (every
file, directory, service and package change), `backup/` (previous file
contents), `status` and `meta`. Logs: `/var/log/dsi/dsi-<id>.log`.
Packages installed by DSI are kept on rollback/removal (listed in the
output) so that nothing else that depends on them breaks.

## Status and monitoring

```bash
dsi status                          # profile, recent runs, services, first-boot result
dsi detect                          # hardware summary (add --json for scripts)
dsi-sysmon show                     # latest snapshot: temperatures, fans, memory, disks
dsi-power-summary --period weekly   # RAPL CPU energy (daily, weekly or monthly)
sudo dsi-thermal-test --help        # manual thermal test (never automatic)
```

Details in `MONITORING.md`.

## Updates

- Debian security updates install automatically (`updates` module); release
  upgrades and new kernel packages never do. Install those manually, during a
  maintenance window with console access:
  `sudo apt update && sudo apt full-upgrade`.
- Updating DSI itself: pull the repository and run `sudo ./bootstrap.sh`
  again. It installs the new copy next to the old one, test-runs it, then
  switches; the previous copy stays in `/opt/debian-server-installer.previous`.
  Then `sudo dsi plan` to see what the new version would change.

## Wi-Fi

`sudo dsi wifi-add` asks for the network name and passphrase and stores a
hashed PSK; nothing is echoed or logged. See `NETWORKING.md`.

## Console and external monitor

A headless server is administered over SSH, but keep a way to see the
console for installation, recovery and firmware prompts.

- **Lid closed:** with `HEADLESS_LID_SWITCH=ignore` (the default), closing
  the lid does nothing, on battery, on AC and when docked. The internal panel
  may stay lit behind the closed lid; set `HEADLESS_CONSOLE_BLANK_MINUTES`
  (for example `5`) to blank the text console after inactivity. A key press
  wakes it.
- **External monitor:** plug it in at any time. The Linux console usually
  mirrors onto it; which output the firmware and GRUB use before Linux
  starts depends on the machine.
- **MacBookPro11,5:** the HDMI and Thunderbolt/Mini DisplayPort outputs are
  reported to be wired to the discrete (AMD) GPU only (unverified on this
  unit). Keep `GPU_DGPU_POWER=keep` (the default) if you need an external
  monitor. If you powered the dGPU down, run
  `sudo /usr/local/lib/dsi/dsi-dgpu on` from SSH before you connect one. DSI
  refuses to power it down while an external display is connected.
- **Ventilation:** a closed lid changes airflow on some laptops. Check
  temperatures with `dsi-sysmon show` after the first day of lid-closed use,
  or run a short `dsi-thermal-test`.

## Files DSI owns

| Path | Purpose |
|---|---|
| `/opt/debian-server-installer/` | Installed engine (`/usr/local/sbin/dsi` links here) |
| `/etc/dsi/` | Configuration, generated rule and helper configuration files |
| `/var/lib/dsi/` | Runs, journal, backups, monitoring and RAPL data, first-boot state |
| `/var/log/dsi/` | Run logs |
| `/run/dsi/dsi.lock` | Run lock |
| `*-dsi*` drop-ins in `/etc/ssh/sshd_config.d`, `/etc/systemd/...`, `/etc/tlp.d`, `/etc/apt/apt.conf.d`, `/etc/udev/rules.d` | Managed settings; see `MODULES.md` |

Edit `/etc/dsi/dsi.conf` and re-apply rather than editing managed files: a
later `apply` restores managed files, and `verify` reports the drift.
