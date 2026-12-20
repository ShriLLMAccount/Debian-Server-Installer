# Architecture Decision Records

Each record states the context, the decision, and its consequences. Records
are append-only; a superseded decision is marked as such rather than deleted.

---

## ADR-001 — Two independent pathways sharing one provisioning engine

**Context.** The project must support (A) a fresh Debian 13 installation and
(B) provisioning an already-installed Debian 13 system.

**Decision.** Pathway A (installer) only gets a minimal, bootable Debian onto
disk, then copies this repository and the operator's configuration into the
target and enables a one-shot `dsi-firstboot.service`. At first boot that
service runs the *same* provisioning engine used by pathway B
(`bin/dsi apply`). There is no separate provisioning logic inside the Debian
installer environment.

**Consequences.**
- One code path to test and audit for provisioning.
- Provisioning runs under real systemd with networking up, which the
  `d-i` `late_command` chroot cannot offer.
- A failed provisioning step never makes the base install unbootable.

---

## ADR-002 — Bash for provisioning, Python (stdlib only) for data-heavy tools

**Context.** The brief prefers Bash for straightforward OS provisioning and
Python where structured data and robust testing benefit.

**Decision.**
- Bash 5 (Debian 13 ships 5.2) for `bin/dsi`, `lib/`, `modules/`, installer
  scripts. Requires only `bash`, coreutils, `util-linux`, `findutils`, `gawk`
  or `mawk`, which are present on Debian minimal.
- Python 3 standard library only (Debian 13: 3.13; code kept compatible with
  3.9+) for the RAPL power logger, power summaries, the thermal stress harness
  and the monitoring snapshot. No pip packages at runtime.
- `python3` is installed by the `monitoring`/`diagnostics` modules, not
  required by the core.

**Consequences.** The core works on a freshly installed minimal system before
any package installation. Python tools are unit-testable with fixtures.

---

## ADR-003 — Single code path for dry-run

**Decision.** Every mutating operation (file writes, package installs,
`systemctl`, `modprobe`, sysfs writes) goes through a helper in `lib/` that
honours `DSI_DRY_RUN=1` by printing `[dry-run] would …` and returning success.
Modules call the same `module_apply` in both modes. Read-only inspection
happens for real in dry-run so the plan reflects the actual machine.

**Consequences.** Dry-run output is a faithful plan; there is no second,
drifting "plan" implementation. Modules must never mutate state directly.

---

## ADR-004 — Target-root prefix and sysfs-root prefix for testability

**Decision.** All file paths written by the engine are prefixed with
`DSI_ROOT` (default empty = `/`). All hardware reads use `DSI_SYSFS_ROOT`
(default empty) prefixed to `/sys`, `/proc`, and `/dev`-independent paths.
External commands are invoked through wrappers (`dsi_cmd`) so tests can put
stub executables first on `PATH`.

**Consequences.** Unit and container tests run modules against a scratch root
and fixture sysfs trees (MacBookPro11,5, EliteBook 8440p, Aspire V7,
generic, VM) without root privileges or real hardware.

---

## ADR-005 — Configuration: schema-validated `KEY=VALUE`, never sourced

**Context.** Configuration must be validated (hostnames, usernames, disk
paths, ports) and must never be an injection vector.

**Decision.**
- Format: one `KEY=VALUE` per line, `#` comments, optional matching single or
  double quotes. Files are **parsed, never `source`d or `eval`ed**.
- `configuration/schema.conf` is the single source of truth listing every key,
  its type, default and description. Unknown keys are errors (typo safety).
- Layering (later wins): schema defaults → profile `profile.conf` →
  `/etc/dsi/dsi.conf` (or `--config`) → `--set KEY=VALUE` on the command line.
- Types are validated in Bash (`lib/validate.sh`); Python tests cross-check
  that docs and example configs agree with the schema.

**Consequences.** No arbitrary code execution through config. Profiles are
plain config overlays plus a hardware match rule.

---

## ADR-006 — Backups, originals store and rollback

**Decision.** Two layers of protection for every file the engine touches:

1. **Originals store** — the first time DSI ever modifies or creates a path,
   the pristine file (or an "absent" marker) is saved under
   `/var/lib/dsi/originals/`. Never overwritten. Used by `dsi remove MODULE`
   to restore pre-DSI state.
2. **Per-run backups** — before the first change to a path within a run, its
   current content is saved under `/var/lib/dsi/runs/<run-id>/backup/` and a
   journal line is appended to `/var/lib/dsi/runs/<run-id>/journal.tsv`. Used
   by `dsi rollback --run ID` / `--last`.

Writes are atomic (temp file in the same directory + `rename`). Service state
changes (enable/disable/mask) are journalled and reverted on rollback.
Installed **packages are not removed** on rollback (removing e.g.
`openssh-server` on a remote host is more dangerous than leaving it); the
rollback prints the list instead.

**Consequences.** Interrupted runs leave either the old or the new version of
each file, never a partial one. The journal shows which run was incomplete.

---

## ADR-007 — One owner per hardware tunable

**Context.** TLP, custom systemd services, `mbpfan`, PowerTOP auto-tune and
the battery tools can fight over the same sysfs knobs.

**Decision.** Ownership table enforced by the `power`, `cooling`, `battery`
and `gpu` modules:

| Tunable | Owner when `POWER_TLP_ENABLE=true` | Owner when TLP disabled |
|---|---|---|
| Turbo/boost | TLP (`CPU_BOOST_ON_AC/BAT`) | `dsi-cpu-power.service` |
| CPU governor / EPP | TLP | `dsi-cpu-power.service` (only if configured) |
| PCIe ASPM / runtime PM, USB autosuspend, Wi-Fi power save | TLP | kernel defaults (untouched) |
| sysfs battery thresholds | `dsi-battery-threshold.service` (TLP thresholds left unset) | `dsi-battery-threshold.service` |
| Apple SMC `BCLM`/`BFCL` | `dsi-apple-smc-charge-limit.service` (TLP has no SMC support) | same |
| Fans (Apple) | `mbpfan` | `mbpfan` |
| Discrete GPU power | `dsi-dgpu.service` (TLP `RUNTIME_PM_DRIVER_DENYLIST` keeps `radeon`/`amdgpu`/`nouveau`) | same |

PowerTOP is **diagnostics only**; `--auto-tune` is never run.

*Revision (task 3):* kernel battery thresholds are owned by
`dsi-battery-threshold.service` in both columns. TLP maps its
`START/STOP_CHARGE_THRESH_BAT0/1` settings to battery names through
vendor-specific plugins, while the kernel interface DSI uses is generic; TLP
leaves thresholds untouched when they are not configured, so a single native
owner is simpler and testable. Writes are ordered so start < end always holds.
`power-profiles-daemon` and `laptop-mode-tools` are detected and reported as
conflicts.

---

## ADR-008 — Safety gates for destructive or hardware-level operations

**Decision.**
- **Disks:** the generated preseed never pre-confirms partitioning unless the
  ISO was built with `--mode vm-test-destructive` *and*
  `--i-understand-this-erases-disks`. That mode additionally embeds an
  installer guard that aborts unless the system is a QEMU/KVM guest and the
  target disk is a virtio disk. The build scripts only produce files; they
  never write to block devices.
- **Apple SMC writes:** require `BATTERY_APPLE_SMC_ENABLE=true` (false in every
  profile, including the MacBook profile), an allow-listed DMI model, no
  kernel lockdown, a checksum-verified vendored helper, and a successful
  non-forced `modprobe -r applesmc`. Original values are saved before the first
  write. Writes happen only when the current value differs.
- **dGPU power-down:** `GPU_DGPU_POWER=off` is opt-in, refuses to act while the
  discrete GPU is the active output or an external display is connected, and is
  reversible with `dsi rollback`/`dsi remove gpu`.
- **Thermal stress:** never run by provisioning; CLI only, with pre-flight
  checks and hard cutoffs.
- **Remote lock-out:** SSH password authentication is only disabled when a valid
  public key is installed for the admin user; `sshd -t` must pass before reload;
  firewall changes made over SSH are applied with an automatic revert timer
  (`dsi confirm` cancels it).

---

## ADR-009 — Apple charge limit: vendor upstream helper, wrap with coordination

**Context.** `jtbrough/macbook-charge-limit` (MIT, commit `9bb39ab`) writes
SMC keys through direct port I/O (`ioperm` on 0x300–0x31f). It performs no
locking and does not unload `applesmc`; the operator's earlier manual
procedure did unload it. See
`docs/research/apple-smc-charge-limit-review.md`.

**Decision.** Vendor the reviewed source unmodified under
`third_party/macbook-charge-limit/` with its licence, pinned commit, and SHA-256.
The `battery` module verifies the checksum, compiles it on the target, and
calls it only through `dsi-apple-smc-charge-limit` (our wrapper), which:
reads the current value non-invasively through the `applesmc` sysfs
`key_at_index_*` interface where available; returns early if already correct;
otherwise takes a lock, stops `mbpfan` (which restores automatic fan control),
forces fans back to automatic mode if still manual, unloads `applesmc` without
`-f`, writes, verifies, and always reloads `applesmc` and restarts `mbpfan`
from an `EXIT` trap. The boot unit is ordered `Before=mbpfan.service`.

**Consequences.** Needs a C compiler on the target when enabled (documented).
Upstream has a pending kernel patch adding `charge_control_end_threshold` to
`applesmc`; when that lands, the module's generic sysfs path takes precedence
automatically.

---

## ADR-010 — Firewall: dedicated nftables table, not `/etc/nftables.conf`

**Decision.** The firewall module installs `/etc/dsi/firewall.nft` defining
`table inet dsi_filter` with an `input` chain only (policy drop; established,
loopback, ICMP/ICMPv6, SSH from configured sources, optional Tailscale
interface/UDP port). It is loaded by `dsi-firewall.service`. The operator's
`/etc/nftables.conf` is left untouched, and the `forward` path is not
filtered so Docker networking keeps working.

**Consequences.** Removing the module is `nft delete table inet dsi_filter`
plus disabling the unit. Docker-published ports bypass the input chain
(documented in `docs/SECURITY_MODEL.md`).

---

## ADR-011 — Installer media: separate DSI initrd, original boot preserved

**Decision.** `installer/build-iso.sh` remasters an official
`debian-13.*-amd64-netinst.iso` with `xorriso … -boot_image any replay`,
which preserves the original El Torito BIOS (isolinux) and UEFI (efi.img)
boot records. The preseed is injected into a **copy** of the installer
initrd (`/install.amd/initrd-dsi.gz`) used only by a new "DSI automated
install" menu entry in both `isolinux` and GRUB; the stock entries remain
untouched. `md5sum.txt` is updated for changed files.

**Consequences.** The stock interactive installer is still available on the
same media as a fallback. Questions are pre-answered from the very start
(locale, keyboard), because d-i reads `/preseed.cfg` from the initrd before
anything else.

---

## ADR-012 — Module set deviates slightly from the suggested tree

**Decision.** The suggested `modules/security/` is split into `ssh`,
`firewall` and `updates`, and `headless`, `gpu`, `base`, `tailscale` are
separate modules. Each module has one responsibility so it can be applied,
verified and removed individually.

---

## ADR-013 — Network configuration default is "keep"

**Decision.** `NETWORK_MANAGE=false` by default: the networking module only
installs Wi-Fi tooling and firmware and reports the current configuration.
Rewriting `/etc/network/interfaces` on a remote machine is opt-in, validated,
and Wi-Fi passphrases are only ever entered interactively (`dsi wifi-add`) and
stored as a hashed PSK in a root-only file, never in DSI configuration.

---

## ADR-014 — Testing tiers are labelled explicitly

Every test result in `docs/TEST_RESULTS.md` is labelled as one of:
`static`, `unit-mocked` (fixtures/stubs), `container` (Debian 13 userland in
Docker, packages and systemd stubbed), `vm-proxy` (real systemd VM of a
Debian-family distribution other than Debian 13), `vm-debian` (real Debian 13
install in QEMU), or `physical` (real hardware — none performed by the agent).

---

## ADR-015 — Shared program files and service templates

**Context.** The Python tools (`dsi-sysmon`, `dsi-rapl-logger`,
`dsi-power-summary`, `dsi-thermal-test`) are used by more than one module.
Journalling them per module would let `dsi remove monitoring` delete files
that `diagnostics` still needs. Units also must not reference the location of
the repository checkout (which may move, and is wrong under `--root`).

**Decision.**
- Helpers used by one module's unit (`dsi-cpu-power`, `dsi-battery-threshold`,
  `dsi-apple-smc-charge-limit`, `dsi-dgpu`) are copied to `/usr/local/lib/dsi/`
  with `install_helper` and journalled to that module.
- The shared Python package and its entry points are installed as *program
  files* (`install_python_tools`): written atomically when different, not
  journalled, kept on rollback/remove like packages, linked from
  `/usr/local/sbin`. Remove `/usr/local/lib/dsi` to uninstall them.
- DSI's own long-running services (`dsi-sysmon.service/.timer`,
  `dsi-rapl-logger.service`) are kept as reviewable templates in `services/`
  and rendered with `render_template` (plain `@KEY@` substitution of
  schema-validated values). Short hardware-control oneshot units stay inline
  in their modules.


---

## ADR-016 — Each module action runs in its own bash process

**Context.** Modules were run as `( set -Eeuo pipefail; ... ) || rc=$?`.
Bash ignores errexit for every command run from an `||`/`&&`/`if` context,
including commands inside subshells and functions, even after an explicit
`set -e` there (verified: subshell, background job and nested function
variants all continue after `false`). Modules therefore did not stop at a
failing command, and a failure that was not the module's last command was
reported as success. Separately, `render | ensure_file ...` ran
`ensure_file` in a pipeline subshell, so its change flags were lost: dependent
reloads (sshd, daemon-reload, mbpfan, `apt-get update`) could be skipped and
SSH/firewall changes were not seen as "changed", which disarmed the
auto-revert safety net for remote sessions.

**Decision.**
- `module_exec` starts `lib/run-module.sh` as a new `bash` process for every
  module action. A new process has working errexit regardless of how the
  caller invoked `module_exec`.
- The effective configuration and engine state are passed as a `declare -p`
  snapshot (`_module_state_save`) in the parent's private `mktemp -d`
  directory (mode 0700, owner checked by the runner). This is internal state
  produced by bash itself from validated values; user configuration files
  are still only parsed (ADR-005).
- `shopt -s lastpipe` is set in `bin/dsi`, in the runner and in the test
  helpers, so the last element of a pipeline (`... | ensure_file`) runs in
  the current shell. Scripts run without job control, which lastpipe needs.
- List-printing helpers end with an explicit `return 0`; predicates keep
  their status semantics. Callers check for empty output.

**Consequences.** Latent failures hidden by the old runner now surface as
module failures (two were found by dry runs on fixtures and fixed).
`tests/unit/runner.bats` asserts that a failing command stops a module and
that piped writes count as changes.

## ADR-017 — First boot does not hold up multi-user.target

**Context.** A real Debian 13 install in QEMU (BIOS run 5) hung for good in
the power module: `dsi-firstboot.service` is wanted by multi-user.target,
so systemd orders the target after it, and `systemctl start tlp.service`
(ordered after multi-user.target) waited for a job that could only run once
first boot had finished.

**Decision.**
- `dsi-firstboot.service` sets `DefaultDependencies=no` and lists the
  ordering it needs (`After=sysinit.target basic.target
  network-online.target time-sync.target`, `Conflicts=`/`Before=
  shutdown.target`). Boot reaches multi-user.target (console login, SSH)
  while provisioning runs.
- Blocking systemctl jobs started by DSI (`svc_enable --now`,
  `svc_disable --now`, `svc_restart`, `svc_reload_or_restart`) have a time
  limit (`DSI_SVC_JOB_TIMEOUT`, 300 s). On a timeout DSI warns and
  continues; the job stays queued and `dsi verify` shows the outcome.

**Consequences.** A later ordering cycle can delay a run by minutes but not
hang it. The administrator can log in during first boot; `dsi status` and
`journalctl -u dsi-firstboot` show progress.
