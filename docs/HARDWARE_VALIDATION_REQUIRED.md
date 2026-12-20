# Hardware validation required

_Project status (2026-12-20): potentially ready for physical validation —
VM-tested, physical hardware untested. Not approved for production
deployment. Use this checklist only on a spare machine or one whose data is
backed up; do not reinstall a working system merely to validate DSI._

Nothing in this repository has been validated on physical hardware by the
development agent. Everything below was tested only in containers, QEMU
virtual machines or against simulated `/sys` trees (see
[TEST_RESULTS.md](TEST_RESULTS.md)). The hardware profiles hold values from
the owner's earlier manual tests (MacBookPro11,5) or from public
documentation (HP, Acer); the simulated fixtures in
`tests/fixtures/sysfs_fixtures.py` were not captured from the machines.

This checklist is what an operator should verify on each laptop before
relying on DSI there. Work through **All machines** first, then the section
for the model.

## Before you start

- Back up anything on the laptop. A fresh installation erases the disk you
  select in the installer.
- Have console access (screen and keyboard) for the whole session; several
  checks deliberately test what happens when remote access breaks.
- Use wired Ethernet for the first installation if you can (USB or
  Thunderbolt adapters are fine); Wi-Fi is a separate check.
- Use media built with the normal (interactive) mode. Never boot
  `--mode vm-test-destructive` media on a real machine. Their guard refuses
  to run outside QEMU/KVM, but that refusal is tested in VMs and against
  simulated firmware data, and there is no reason to rely on it with a real
  disk.

## Recording results

For each machine, keep a short record and add the outcome to this file (or
a copy of it) and to [KNOWN_ISSUES.md](KNOWN_ISSUES.md) if something fails:

```
Machine:            (model, CPU, RAM, disk, Wi-Fi card PCI ID)
Firmware:           (BIOS/UEFI, Secure Boot on/off, firmware version)
DSI commit:         (git rev-parse --short HEAD of the medium)
Date:
Results:            (item numbers below: pass / fail / not applicable + notes)
```

Attach `sudo dsi detect --json`, `sudo dsi verify` and, for failures, the
run log from `/var/log/dsi/`. Do not attach `/etc/dsi/dsi.conf` without
removing the password hash. `dsi detect` contains no serial numbers.

## All machines

### A. Fresh installation (pathway A)

- [ ] A1. The remastered medium boots (BIOS or UEFI as applicable) and shows
      the DSI menu entry as the default.
- [ ] A2. The installer asks before partitioning and shows the plan; nothing
      is erased without confirmation.
- [ ] A3. Installation completes without prompts other than those expected
      for interactive mode (disk choice, partitioning confirmation, password
      if no hash was configured).
- [ ] A4. After reboot, first-boot provisioning runs once:
      `systemctl status dsi-firstboot`, `cat /var/lib/dsi/firstboot.done`
      (starts with `success`), `journalctl -u dsi-firstboot`.
- [ ] A5. `sudo dsi detect` picks the expected profile.
- [ ] A6. Key-based SSH login as the admin user works from another machine;
      password login and root login are refused (`ssh -o
      PubkeyAuthentication=no ...` fails).
- [ ] A7. `sudo dsi verify` reports no errors.

### B. Existing installation (pathway B)

On a Debian 13 system installed with the official medium (no DSI), set up
as in [INSTALLATION.md](INSTALLATION.md#pathway-b-existing-debian-13-installation):

- [ ] B1. `sudo dsi plan` lists sensible changes and changes nothing.
- [ ] B2. `sudo dsi apply` succeeds; a second `sudo dsi apply` reports no
      changes.
- [ ] B3. `sudo dsi remove <module>` restores the earlier state for at least
      `headless`, `power` and `firewall` (compare files and `systemctl`
      states before and after).

### C. Remote access and the safety net

Over SSH from another machine, with console access at hand:

- [ ] C1. `sudo dsi apply firewall` over SSH asks for confirmation and says a
      revert is armed.
- [ ] C2. Change something harmless (for example add
      `FIREWALL_ALLOW_TCP_PORTS=8080`), apply over SSH, do **not** confirm:
      the change is reverted after `FIREWALL_CONFIRM_TIMEOUT` seconds and SSH
      still works.
- [ ] C3. Repeat and run `sudo dsi confirm` from a new SSH session: the
      change stays after the timeout.
- [ ] C4. Simulate a mistake: set `FIREWALL_SSH_SOURCES` to a network you
      are not in, apply over SSH without confirming. Expect to lose new
      connections, then regain access after the timeout. Recover from the
      console if not, and report it.
- [ ] C5. Wi-Fi only: `sudo dsi wifi-add`, set `NETWORK_MANAGE=true`, apply,
      reboot with the Ethernet cable removed; the machine comes back on
      Wi-Fi and is reachable over SSH.

### D. Headless operation

- [ ] D1. Close the lid: the machine stays reachable over SSH (logind:
      `/etc/systemd/logind.conf.d/50-dsi-headless.conf`).
- [ ] D2. `systemctl suspend` is refused or does nothing (sleep targets
      masked); the machine does not sleep after an hour idle.
- [ ] D3. Unplug AC for 5 minutes and plug it back in: the machine keeps
      running, stays reachable, and does not suspend.
- [ ] D4. The power key still shuts the machine down cleanly (unless
      `HEADLESS_IGNORE_POWER_KEY=true`).
- [ ] D5. With the lid closed and under load (E3), temperatures stay in the
      expected range; some laptops vent through the keyboard area.
- [ ] D6. An external monitor shows the console if you connect one (see
      [ADMINISTRATION.md](ADMINISTRATION.md#console-and-external-monitor)).

### E. Power, cooling and monitoring

- [ ] E1. `sudo tlp-stat -s` shows TLP enabled; the settings in
      `/etc/tlp.d/50-dsi-power.conf` match the profile.
- [ ] E2. `dsi-sysmon show` lists plausible CPU temperatures, fans (where
      present), battery and disks; `systemctl list-timers dsi-sysmon.timer`
      shows the timer.
- [ ] E3. `sudo dsi-thermal-test --check` passes; a 10-minute
      `sudo dsi-thermal-test --duration 10m` completes. Watch it.
- [ ] E4. The thermal test stops cleanly when you unplug AC during the run
      (expect outcome `ac_lost`, all `stress-ng` processes gone).
- [ ] E5. On RAPL machines: `dsi-rapl-logger domains` lists domains; after an
      hour, `dsi-power-summary` shows plausible watts (idle laptop CPU
      package: roughly 1–10 W). Compare with a wall meter only to see the
      difference; RAPL is not wall power.
- [ ] E6. `journalctl -u smartmontools` shows the disk being monitored.
- [ ] E7. After a reboot, everything in D and E is still in effect
      (`sudo dsi verify`).

## MacBookPro11,5

Profile: headless, lid ignored, Turbo off, mbpfan curve, 60 % charge limit
target (SMC opt-in), dGPU kept on.

### Installation and firmware

- [ ] M1. The remastered medium boots on Apple EFI (hold Option at power-on,
      choose "EFI Boot").
- [ ] M2. After installation, the machine boots without holding Option.
      GRUB is also installed at `\EFI\BOOT\BOOTX64.EFI`
      (`INSTALL_EFI_REMOVABLE=true`). Note whether the NVRAM entry alone
      would have worked.

### Wi-Fi and networking

- [ ] M3. The BCM43602 Wi-Fi works with `firmware-brcm80211` (installed
      automatically). Note `lspci -nn | grep -i network` and whether it
      associates reliably over 24 hours.

### Turbo and thermals

- [ ] M4. `cat /sys/devices/system/cpu/intel_pstate/no_turbo` prints `1`
      after first boot and after every reboot.
- [ ] M5. Fans follow the profile: `cat
      /sys/devices/platform/applesmc.768/fan1_min` is 3000 (fan2: 3000);
      speeds rise above 50 °C and reach maximum by 80 °C.
- [ ] M6. Thermal test, 4 workers, 10 minutes: max should be near the
      reference (73 °C, average 70.9 °C).
- [ ] M7. Thermal test, 8 workers, 10 minutes: reference max 77 °C,
      average 74.2 °C.
- [ ] M8. Optional: 8 workers, 3 hours, lid closed. Reference: max 76 °C,
      average 72.8 °C, battery max 30 °C, GPU max 67 °C, all workers pass.
- [ ] M9. The CPU cut-off works: run a short test with
      `--cpu-cutoff 70`; it must stop with outcome `cpu_cutoff`.

### Battery (Apple SMC, opt-in)

Only if you choose to enable `BATTERY_APPLE_SMC_ENABLE=true`; read
[BATTERY.md](BATTERY.md) first.

- [ ] M10. `sudo dsi apply battery` builds and installs the helper;
      `sudo /usr/local/lib/dsi/dsi-apple-smc-charge-limit status` shows
      `BCLM=60 BFCL=60` and the recorded originals.
- [ ] M11. After the write, `applesmc` is loaded again
      (`lsmod | grep applesmc`) and `mbpfan` is running.
- [ ] M12. **Never validated:** discharge to about 45 %, connect AC, log
      capacity every minute. Charging must stop near 60 %. Report the
      level where it stops.
- [ ] M13. The limit survives a reboot and a full power-off.
- [ ] M14. `sudo dsi remove battery` restores the original values (status
      shows them) and charging resumes to 100 %.

### Discrete GPU

- [ ] M15. With `GPU_DGPU_POWER=keep` (default), an external display works
      on the Thunderbolt/HDMI ports.
- [ ] M16. Optional: with `GPU_DGPU_POWER=off` and no external display,
      `sudo /usr/local/lib/dsi/dsi-dgpu status` reports the dGPU off; idle
      power and temperature drop; `sudo /usr/local/lib/dsi/dsi-dgpu on`
      brings it back. Expected: external displays do not work while it is
      off (the ports are reported to be wired to the dGPU).
- [ ] M17. Note which GPU is active at boot (`dsi detect`, `gpus=` with
      `boot_vga=1`); the simulated fixture assumes the AMD GPU.

### Tailscale (owner decision)

- [ ] M18. Verify Tailscale's repository key fingerprint from a trusted
      source, set `TAILSCALE_ENABLE=true`, apply, run `sudo tailscale up`
      yourself, and check SSH over the tailnet address. DSI never joins
      automatically.

## HP EliteBook 8440p

Profile: legacy BIOS, no RAPL expected, no battery thresholds or fan
control expected; unsupported features should be skipped with a message.

- [ ] H1. The remastered medium boots in legacy BIOS mode and the
      installation completes; GRUB is in the MBR of the chosen disk.
- [ ] H2. `dsi detect`: `firmware=bios`, `cpufreq_driver=acpi-cpufreq`,
      empty `rapl_domains`; the profile is `hp-8440p`.
- [ ] H3. The battery module skips with "no supported charge-limit
      interface"; the monitoring module says the RAPL logger is not
      installed. Neither is reported as an error.
- [ ] H4. Wi-Fi: note the installed card (`lspci -nn`). If it is a Broadcom
      chip that needs `wl`, DSI warns and installs nothing; use Ethernet or
      install the driver yourself.
- [ ] H5. Thermal test, 10 minutes, all cores: the firmware's fan control
      keeps the CPU below the 90 °C cut-off. Report the maximum.
- [ ] H6. SATA disk SMART health appears in `dsi-sysmon show`.

## Acer Aspire V7

Profile: Insyde UEFI, Secure Boot possible, NVIDIA Optimus (nouveau runtime
PM), GRUB also at the removable path.

- [ ] V1. With Secure Boot **enabled**, the remastered medium boots
      (Debian's signed shim and GRUB are kept; only `grub.cfg` and the
      initrd change). Report if the firmware rejects it.
- [ ] V2. After installation, the machine boots on its own with Secure Boot
      on; `mokutil --sb-state` (package `mokutil`) says enabled; `dsi
      detect` shows a lockdown mode other than `none`.
- [ ] V3. With Insyde NVRAM quirks, check that the boot entry survives a
      firmware update or CMOS reset (the removable path is the fallback).
- [ ] V4. `dsi detect` lists the NVIDIA GPU with `pm=` showing runtime power
      management; `dsi verify gpu` reports it without trying to change it.
- [ ] V5. The battery module most likely skips (no mainline threshold
      interface). Report if `charge_control_end_threshold` exists.
- [ ] V6. Thermal test, 10 minutes: report max temperature and whether the
      fans keep up.

## Known gaps (not testable without hardware)

- Real hwmon labels and sensor names differ between firmware versions; the
  battery sensor for the thermal test (`THERMAL_BATTERY_SENSOR=auto`) may
  need to be set by hand.
- Firmware that rejects some charge-threshold values (read-back warnings).
- Long-term behaviour: days of uptime, Wi-Fi reconnects, battery ageing.
