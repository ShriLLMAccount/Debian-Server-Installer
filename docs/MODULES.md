# Modules

Modules run in this order: base, networking, ssh, firewall, updates,
tailscale, headless, power, cooling, battery, gpu, monitoring, diagnostics,
containers. `dsi modules` lists them with their enabled state; `dsi apply
MODULE...` runs a subset. All configuration keys are defined, typed and
documented in `configuration/schema.conf`; `configuration/dsi.conf.example`
lists them with defaults. Profiles (`profiles/<name>/profile.conf`) override
defaults; `/etc/dsi/dsi.conf` and `-s KEY=VALUE` override profiles.

## Interface (for contributors)

Each module is `modules/<name>/module.sh`, sourced in its own bash process
for each action (ADR-016) with the libraries in `lib/` loaded:

| Item | Meaning |
|---|---|
| `MODULE_DESCRIPTION` | One line shown by `dsi modules` |
| `MODULE_ENABLE_KEY` | Boolean key that enables the module |
| `MODULE_REMOTE_RISK=1` | Changes can affect remote access (ssh, firewall): confirmation and automatic revert over SSH |
| `module_supported` | Return non-zero (with a `log_skip` reason) when the hardware or system does not apply |
| `module_apply` | Converge; must be idempotent and use only the `ensure_*`, `pkg_*`, `svc_*` and `run_cmd` helpers so that dry-run and the journal work |
| `module_verify` | Check the converged state without changing anything |
| `module_remove` (optional) | Custom removal; the default replays the journal in reverse |
| exit status 3 | "skipped" |

Every file change is journalled per run under `/var/lib/dsi/runs/<id>/`
with a backup of the previous content, so `dsi rollback` and `dsi remove`
restore the previous state, including directory modes and owners.

## base — always first

Packages, host name, admin user, sudo, time synchronisation, locale.

- Manages: `/etc/hostname`, the `127.0.1.1` line in `/etc/hosts`,
  `/etc/timezone`, `/etc/localtime`, `/etc/locale.gen`,
  `/etc/systemd/timesyncd.conf.d/50-dsi.conf`,
  `/etc/sudoers.d/50-dsi-admin` (only with `BASE_SUDO_NOPASSWD=true`; checked
  with `visudo`), the admin user's `authorized_keys` (managed block),
  `/var/lib/dsi/hardware.txt`.
- Keys: `BASE_HOSTNAME`, `BASE_DOMAIN`, `BASE_MANAGE_HOSTNAME`,
  `BASE_ADMIN_USER`, `BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE`, `BASE_TIMEZONE`,
  `BASE_LOCALE`, `BASE_KEYMAP`, `BASE_NTP_SERVERS`, `BASE_ADMIN_TOOLS`,
  `BASE_EXTRA_PACKAGES`, `BASE_SUDO_NOPASSWD` (default false).

## networking

Firmware for detected network controllers and Wi-Fi tools. By default the
existing network configuration is **kept** (`NETWORK_MANAGE=false`).

- Manages (only with `NETWORK_MANAGE=true`): `/etc/network/interfaces.d/`
  drop-ins for DHCP on the wired and Wi-Fi interfaces.
- `dsi wifi-add` stores a Wi-Fi network with a hashed PSK; passphrases are
  never written to the configuration file or the installer medium.
- Keys: `NETWORK_MANAGE`, `NETWORK_INTERFACE`, `NETWORK_WIFI_INTERFACE`,
  `NETWORK_INSTALL_FIRMWARE`, `NETWORK_WIFI_TOOLS`.

## ssh — remote risk

OpenSSH server with safe defaults.

- Manages: `/etc/ssh/sshd_config.d/20-dsi.conf`; with socket activation
  `/etc/systemd/system/ssh.socket.d/50-dsi.conf`.
- Password authentication `auto`: disabled only when the admin user has a
  valid public key. `sshd -t` must accept the new file, otherwise the
  previous file is restored and nothing is reloaded. sshd is reloaded, so
  open sessions stay connected.
- Keys: `SSH_PORT`, `SSH_PASSWORD_AUTH`, `SSH_PERMIT_ROOT_LOGIN`
  (`no`/`prohibit-password`), `SSH_ALLOW_USERS`, `SSH_MAX_AUTH_TRIES`,
  `SSH_TCP_FORWARDING`.

## firewall — remote risk

Input firewall in its own nftables table `inet dsi_filter` (other tables,
e.g. Docker's, are left alone; there is no `flush ruleset`).

- Manages: `/etc/dsi/firewall.nft`, `dsi-firewall.service`.
- Policy: drop inbound except established/related, loopback, SSH (from
  `FIREWALL_SSH_SOURCES`, IPv4 and IPv6), ICMP/ICMPv6 essentials, the
  configured ports, and `tailscale0` when Tailscale is enabled and trusted.
  Rulesets are syntax-checked with `nft -c` before loading.
- Keys: `FIREWALL_SSH_SOURCES`, `FIREWALL_ALLOW_TCP_PORTS`,
  `FIREWALL_ALLOW_UDP_PORTS`, `FIREWALL_ALLOW_PING`, `FIREWALL_ALLOW_MDNS`,
  `FIREWALL_TRUST_TAILSCALE`, `FIREWALL_LOG_DROPS`,
  `FIREWALL_CONFIRM_TIMEOUT` (30–3600 s, default 180).

## updates

Unattended Debian **security** updates only; no release upgrades; kernel
packages excluded by default; no automatic reboot by default.

Debian's own `50unattended-upgrades` also allows the release's main archive,
so point-release updates would be installed automatically. DSI's file
replaces that list (`#clear`) with the two Debian-Security origins; point
releases are installed by hand (`apt update && apt upgrade`). `dsi verify`
reports any other origin that another `apt.conf.d` file adds back.

- Manages: `/etc/apt/apt.conf.d/52dsi-unattended-upgrades`; enables the APT
  daily timers.
- Keys: `UPDATES_UNATTENDED_SECURITY`, `UPDATES_EXCLUDE_KERNEL`,
  `UPDATES_AUTO_REBOOT`.

## tailscale — off by default

Installs Tailscale from `pkgs.tailscale.com` after checking the repository
key's fingerprint (`TAILSCALE_REPO_KEY_FINGERPRINT`; fails closed on a
mismatch). **Never runs `tailscale up`**: joining a tailnet is a manual step
(`sudo tailscale up`). See `NETWORKING.md`.

- Manages: `/usr/share/keyrings/tailscale-archive-keyring.gpg`,
  `/etc/apt/sources.list.d/tailscale.sources`, `tailscaled.service`.

## headless

Keeps a lid-closed laptop running as a server.

- Manages: `/etc/systemd/logind.conf.d/50-dsi-headless.conf`,
  `/etc/systemd/sleep.conf.d/50-dsi-headless.conf`, optional
  `dsi-console-blank.service`.
- Keys: `HEADLESS_DISABLE_SLEEP`, `HEADLESS_LID_SWITCH`
  (`keep`/`ignore`/`lock`/`poweroff`, default `ignore`),
  `HEADLESS_IGNORE_POWER_KEY` (default false: the power key still shuts down
  cleanly), `HEADLESS_CONSOLE_BLANK_MINUTES`.
- Thermal protection is never touched. Keep vents clear when the lid is
  closed. External monitors and the console: `docs/ADMINISTRATION.md`.

## power

TLP is the single owner of power tunables (no PowerTOP `--auto-tune`, no
competing services); settings are conservative for servers.

- Manages: `/etc/tlp.d/50-dsi-power.conf`, `/etc/dsi/cpu-power.conf`,
  `dsi-cpu-power.service`, `/etc/udev/rules.d/70-dsi-wifi-powersave.rules`.
- Keys: `POWER_TLP_ENABLE`, `POWER_TURBO` (`keep`/`enabled`/`disabled`;
  MacBook profile: `disabled`), `POWER_CPU_GOVERNOR`, `POWER_CPU_EPP`,
  `POWER_PCIE_ASPM`, `POWER_RUNTIME_PM`, `POWER_RUNTIME_PM_DENYLIST_DRIVERS`,
  `POWER_USB_AUTOSUSPEND` (default off: protects USB network adapters),
  `POWER_WIFI_POWERSAVE` (default off), `POWER_POWERTOP_INSTALL`.
- See KI-007 for runtime values after rollback.

## cooling — profile-dependent

mbpfan on Apple SMC machines; fan limits are validated against the fans'
`fanN_min`/`fanN_max` reported by `applesmc`.

- Manages: `/etc/mbpfan.conf`, `/etc/systemd/system/mbpfan.service.d/50-dsi.conf`,
  `/etc/modules-load.d/dsi-cooling.conf`.
- MacBook profile: fan 1 3000–6156 RPM, fan 2 3000–5700 RPM, low 50 °C,
  high 65 °C, max 80 °C, polling 1 s.
- Keys: `COOLING_METHOD`, `COOLING_MBPFAN_*`.

## battery

Charge limits to reduce wear on permanently plugged-in laptops.

- Kernel thresholds (`charge_control_end_threshold` etc.) through
  `dsi-battery-threshold.service`; originals saved in
  `/var/lib/dsi/battery` and restored on removal.
- Apple SMC (`BCLM`/`BFCL`) through the vendored helper
  `third_party/macbook-charge-limit`, only with
  `BATTERY_APPLE_SMC_ENABLE=true`, an allow-listed model and several further
  gates. Off by default. See `BATTERY.md`.
- Keys: `BATTERY_METHOD`, `BATTERY_CHARGE_STOP` (MacBook profile 60, others
  80), `BATTERY_CHARGE_START`, `BATTERY_APPLE_SMC_ENABLE`,
  `BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL`.

## gpu

Reports GPUs. With `GPU_DGPU_POWER=off`, powers down the inactive discrete
GPU through `vga_switcheroo` (`dsi-dgpu.service`). Refuses while the
discrete GPU drives the output or an external display is connected (unless
`GPU_DGPU_ALLOW_WITH_EXTERNAL_DISPLAY=true`). No EFI variables are changed.
Reversible with `dsi remove gpu`.

## monitoring

Local monitoring without a Prometheus/Grafana stack.

- `dsi-sysmon.timer`: snapshots of temperatures, fans, memory/swap, disks,
  SMART health, uptime every `MONITORING_SNAPSHOT_INTERVAL_MIN` minutes into
  `/var/lib/dsi/monitoring`, kept `MONITORING_RETENTION_DAYS` days.
- smartd (`MONITORING_SMARTD`).
- `dsi-rapl-logger.service`: RAPL CPU energy (Intel and AMD domains,
  wrap-around and invalid readings handled) as one-minute CSV records in
  `/var/lib/dsi/rapl`; `dsi-power-summary` prints daily/weekly/monthly
  totals. RAPL is CPU-package energy, **not wall power**. See `MONITORING.md`.

## diagnostics

Installs `stress-ng`, `lm-sensors` and the thermal test
`dsi-thermal-test`, which is **never run automatically**. It checks sensors
and AC power first and stops at `THERMAL_CPU_CUTOFF_C` (default 90 °C) or
`THERMAL_BATTERY_CUTOFF_C` (45 °C), or when a sensor disappears. Keys:
`THERMAL_*`.

## containers — off by default

Docker Engine and Compose from the Debian archive (default) or Docker's
repository (`CONTAINERS_SOURCE=docker-ce`, fingerprint-checked). Log
rotation in `/etc/docker/daemon.json`. No containers are started. Adding the
admin user to the `docker` group is opt-in because it is root-equivalent.
Ports that containers publish bypass the DSI firewall's input chain (Docker
inserts its own rules); bind them to `127.0.0.1` unless they should be
reachable from the network.
