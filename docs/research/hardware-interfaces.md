# Hardware interface research notes

These notes record the Linux interfaces the modules rely on, and what is
expected on each target. Items marked **(verify)** come from documentation,
kernel sources or community reports and have **not** been confirmed on the
physical machines by this project. They are tracked in
`docs/HARDWARE_VALIDATION_REQUIRED.md`.

Network access to debian.org was not available while writing these notes, so
they rely on the agent's knowledge of kernel interfaces and Debian packaging.

## Generic interfaces (runtime-detected)

| Feature | Interface | Notes |
|---|---|---|
| Firmware mode | `/sys/firmware/efi` exists → UEFI | |
| DMI | `/sys/class/dmi/id/{sys_vendor,product_name,product_version,board_name,bios_version,chassis_type}` | Readable without root except serials. |
| CPU frequency driver | `/sys/devices/system/cpu/cpu0/cpufreq/scaling_driver` | `intel_pstate`, `intel_cpufreq`, `acpi-cpufreq`, `amd-pstate`, `amd-pstate-epp`. |
| Turbo (intel_pstate) | `/sys/devices/system/cpu/intel_pstate/no_turbo` (1 = turbo off) | May be read-only if turbo is disabled in firmware. |
| Boost (acpi-cpufreq, amd-pstate passive) | `/sys/devices/system/cpu/cpufreq/boost` (1 = boost on) | |
| Boost (amd-pstate per policy, newer kernels) | `/sys/devices/system/cpu/cpufreq/policy*/boost` | (verify) on kernel 6.12. |
| EPP | `/sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference` | HWP/EPP capable CPUs only. |
| RAPL | `/sys/class/powercap/intel-rapl:*/{name,energy_uj,max_energy_range_uj}` (also `intel-rapl-mmio:*`) | Intel since Sandy Bridge; AMD Zen via the same powercap driver. `energy_uj` is root-only (0400) since 5.10 (CVE-2020-8694). |
| Temperatures | `/sys/class/hwmon/hwmon*/{name,temp*_input,temp*_label}`; for drivers using the legacy hwmon API (e.g. `applesmc`) attributes live under `hwmon*/device/` | millidegrees C. |
| Fans | `hwmon*/fan*_input` (+ `fan*_min`, `fan*_max` on applesmc) | RPM. |
| Battery | `/sys/class/power_supply/BAT*/{capacity,status,temp,charge_control_end_threshold,charge_control_start_threshold}` | `temp` in tenths of °C, rarely present on laptops. |
| AC | `/sys/class/power_supply/{AC,ADP*,ACAD}/online` and any supply with `type == Mains` | |
| GPUs | `/sys/bus/pci/devices/*/class` starting `0x0300`/`0x0302`/`0x0380`; `boot_vga`; `power/runtime_status` | |
| vga_switcheroo | `/sys/kernel/debug/vgaswitcheroo/switch` (debugfs, root) | `IGD`, `DIS`, `ON`, `OFF` commands. |
| Lid / sleep | systemd-logind `HandleLidSwitch*`; `systemd-sleep` `Allow*`; masking sleep targets | |
| Kernel lockdown | `/sys/kernel/security/lockdown` | `[integrity]`/`[confidentiality]` blocks `ioperm` and `/dev/port`. |

## Apple MacBookPro11,5 (Mid-2015 15", Radeon R9 M370X)

- DMI: `sys_vendor=Apple Inc.`, `product_name=MacBookPro11,5`.
- CPU: Haswell (Crystal Well) quad-core i7 → `intel_pstate`, RAPL package,
  core, uncore (and possibly dram) domains (verify domain list).
- Turbo control used successfully by the operator:
  `/sys/devices/system/cpu/intel_pstate/no_turbo = 1`.
- Fans: `applesmc` exposes `fan1_*` and `fan2_*` (`_input`, `_min`, `_max`,
  `_output`, `_manual`, `_label`). The operator's mbpfan config uses
  `max_fan1_speed=6156` and `max_fan2_speed=5700`, i.e. the two fans report
  different maxima, so the module reads `fanN_max` per fan.
- `mbpfan` is packaged in Debian (`mbpfan`, config `/etc/mbpfan.conf`,
  `mbpfan.service`). It requires `applesmc` and `coretemp`.
  mbpfan is expected to restore automatic fan control on SIGTERM (verify on
  hardware with `cat /sys/devices/platform/applesmc.768/fan1_manual` after
  `systemctl stop mbpfan`); the DSI wrapper forces `fanN_manual=0` regardless.
- Battery temperature: `applesmc` temperature sensors whose label begins with
  `TB` (`TB0T`, `TB1T`, `TB2T`). (verify labels)
- Wi-Fi: Broadcom BCM43602 → `brcmfmac`, firmware in Debian
  `firmware-brcm80211` (non-free-firmware). (verify `lspci -nn`)
- No built-in Ethernet: use a Thunderbolt or USB Ethernet adapter during
  installation, or Wi-Fi (netinst includes non-free firmware since Debian 12).
- Graphics: Intel Iris Pro 5200 + AMD Radeon R9 M370X (GCN 1.0 "Cape Verde",
  `radeon` driver by default; `amdgpu` SI support is opt-in) with Apple
  `apple-gmux` display multiplexer and `vga_switcheroo`.
  - **Critical:** on dual-GPU MacBook Pros the external Thunderbolt/mini
    DisplayPort and HDMI outputs are widely reported to be wired to the
    *discrete* GPU only. Powering down the Radeon is therefore expected to
    disable external displays. The internal panel on this unit is partially
    damaged and an external monitor may be required. (verify on hardware)
  - Apple firmware may hide or power off the integrated GPU unless the OS
    identifies as macOS (`apple_set_os`). Newer kernels call this protocol
    from the EFI stub on dual-GPU Intel Macs (verify whether Debian 13's
    6.12 kernel makes the Intel GPU visible: `lspci | grep VGA` should list
    two devices).
  - Community methods that poke the gmux from GRUB (`outb 0x728 …`) or modify
    EFI variables are **not implemented** (brief: avoid risky firmware
    manipulation).
- Firmware: UEFI only in practice. Apple firmware may ignore NVRAM boot
  entries; installing GRUB to the removable path
  (`grub-installer/force-efi-extra-removable=true`) is used for reliability.
- Battery charge limit: no standard sysfs threshold in Debian 13's kernel;
  SMC `BCLM`/`BFCL` via the vendored helper (see the review document).

## HP EliteBook 8440p (2010)

- DMI: `sys_vendor=Hewlett-Packard`, `product_name=HP EliteBook 8440p`.
- CPU: 1st-gen Core i5/i7 (Arrandale/Westmere) → **no RAPL**, `intel_pstate`
  does not support this generation → `acpi-cpufreq` with
  `/sys/devices/system/cpu/cpufreq/boost` for Turbo Boost. (verify)
- Firmware: legacy BIOS only (no UEFI) → BIOS install path, msdos label.
- Ethernet: Intel 82577LM (`e1000e`). Wi-Fi: Intel Centrino (iwlwifi →
  `firmware-iwlwifi`) or Broadcom, varies by unit.
- GPU: Intel HD (Ironlake) or NVIDIA NVS 3100M (not switchable). (verify)
- Fans: firmware-controlled; no fan speed in hwmon expected.
- Battery thresholds: none expected in mainline `hp-wmi` for this generation.
- Max RAM 8 GiB; consider swap and conservative workloads.

## Acer Aspire V7 (approx. 2014; V7-482P(G)/V7-582P(G))

- DMI: `sys_vendor=Acer`, `product_name` like `Aspire V7-582PG`. (verify)
- CPU: Haswell ULT (e.g. i5-4200U/i7-4500U) → `intel_pstate`, RAPL.
- Firmware: Insyde UEFI with legacy (CSM) option and Secure Boot. Debian's
  signed shim boots with Secure Boot. Some Acer firmware requires a supervisor
  password before "Select an UEFI file as trusted" or Secure Boot changes are
  allowed. Removable-path GRUB install helps with NVRAM quirks.
- GPU: Intel HD 4400 plus NVIDIA GeForce GT 750M (Optimus) on `PG` models;
  `nouveau` runtime PM powers the NVIDIA GPU off when idle ("DynOff" in
  vgaswitcheroo). Do not blacklist `nouveau` without verifying the card stays
  in D3cold.
- Wi-Fi: Atheros or Intel depending on unit → firmware chosen at runtime by PCI
  vendor.
- Fans and battery thresholds: no mainline interface expected.

## Debian 13 ("trixie") installer automation

- Preseeding via `/preseed.cfg` inside the initrd is read first, before
  localisation questions, so it can answer everything.
- `partman/confirm`, `partman/confirm_nooverwrite`,
  `partman-partitioning/confirm_write_new_label` and `partman/choose_partition`
  control the destructive confirmation. DSI leaves them unanswered except in
  VM test mode.
- `hw-detect/load_firmware` and the non-free-firmware component are enabled by
  default since Debian 12.
- `grub-installer/force-efi-extra-removable` installs `\EFI\BOOT\BOOTX64.EFI`.
- `preseed/late_command` runs in the installer environment with the target
  mounted at `/target` and the media at `/cdrom`.
- The amd64 netinst ISO keeps kernel/initrd at `/install.amd/{vmlinuz,initrd.gz}`
  (graphical: `/install.amd/gtk/`), BIOS menu under `/isolinux/`, GRUB menu at
  `/boot/grub/grub.cfg`. `xorriso -boot_image any replay` keeps both boot
  records when remastering.
