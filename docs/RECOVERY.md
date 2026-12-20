# Recovery

Most problems can be undone with DSI itself, because every change is
journalled with a backup (`/var/lib/dsi/runs/<id>/`). This page goes from the
least to the most invasive fix.

## Commands to know

```bash
sudo dsi runs                       # runs with status (success, failed, interrupted,
                                    #   partially-rolled-back, rolled-back)
sudo dsi status                     # profile, recent runs, key services, first-boot result
sudo dsi rollback --last            # revert what is left of the newest run
sudo dsi rollback --run ID --module ssh,firewall   # revert part of a run
sudo dsi remove MODULE...           # restore the state before DSI managed MODULE
sudo dsi verify                     # check what DSI manages
journalctl -u dsi-firstboot         # first-boot provisioning log
less /var/log/dsi/dsi-<run>.log     # per-run log
```

`rollback --last` picks the newest run that is not yet entirely rolled
back; rollback runs themselves are never picked. A module is reverted only
once per run: rolling back the same run again leaves already-reverted
modules alone, so a later `dsi apply` is not undone by an old backup. After
an automatic revert (which covers only `ssh` and `firewall`) the run is
`partially-rolled-back`, and `rollback --last` reverts the rest of it.

## Locked out after an SSH or firewall change

1. **Within the revert window.** Changes to `ssh` or `firewall` made over SSH
   are reverted automatically after `FIREWALL_CONFIRM_TIMEOUT` seconds
   (default 180) unless `sudo dsi confirm` is run. Wait, then reconnect.
   Without systemd, the revert's output is in
   `/var/lib/dsi/runs/<id>/revert.log`.
2. **After confirming, or on the console.** Log in on the laptop's own
   keyboard and screen (or over a serial console) as the admin user, then:

   ```bash
   sudo dsi rollback --last                      # or: sudo dsi remove firewall ssh
   sudo nft delete table inet dsi_filter         # immediate; until the next boot
   sudo systemctl disable --now dsi-firewall     # keep the firewall off across boots
   sudo rm /etc/ssh/sshd_config.d/20-dsi.conf && sudo systemctl restart ssh
   ```

   DSI's firewall is a separate nftables table, so deleting it leaves other
   rules (e.g. Docker's) intact.
3. **Wrong `SSH_PORT` or `FIREWALL_SSH_SOURCES`.** Fix
   `/etc/dsi/dsi.conf` on the console and run `sudo dsi apply ssh firewall`.
   Remember that `ssh -p PORT` is needed for a non-default port.

## No working sudo

- Password unknown: boot the GRUB entry "Advanced options → recovery mode"
  (root shell; on Debian 13 the root account is locked, so use the next
  option if recovery mode asks for a root password), or boot the installer
  medium and choose **Advanced options → Rescue mode**, open a shell in the
  installed system and run `passwd ADMINUSER`.
- `BASE_SUDO_NOPASSWD=true` writes `/etc/sudoers.d/50-dsi-admin`, checked with
  `visudo` before it is installed; `sudo dsi remove base` or
  `rm /etc/sudoers.d/50-dsi-admin` (from rescue mode) removes it.

## First-boot provisioning failed

`dsi-firstboot.service` retries every 5 minutes and stops after three failed
attempts; `/var/lib/dsi/firstboot.done` then says `failed ...`. SSH with the
admin key works even then, because the installer's late command installs the
key directly.

```bash
journalctl -u dsi-firstboot           # what failed
sudo dsi apply                        # fix the cause, then converge manually
# or re-run the service from scratch:
sudo rm /var/lib/dsi/firstboot.done /var/lib/dsi/firstboot.attempts
sudo systemctl start dsi-firstboot
```

Typical causes: no network at first boot (Wi-Fi needs `dsi wifi-add` or the
installer's network settings), a Debian mirror not reachable, an enabled
third-party repository whose key fingerprint does not match (fails closed by
design; see `KNOWN_ISSUES.md`, KI-004).

## Interrupted or failed run

Files are written atomically, so an interrupted run never leaves half-written
files. The next `dsi apply` reports the interrupted run, marks it, and
converges again. To return to the state before it instead:
`sudo dsi rollback --run ID`.

## Hardware features

| Problem | Fix |
|---|---|
| Battery stays at the limit and you need a full charge | `sudo dsi -s BATTERY_CHARGE_STOP=100 apply battery`, or `sudo dsi remove battery` (restores the saved original thresholds / SMC values) |
| Fans behave oddly after mbpfan | `sudo dsi remove cooling` (firmware/kernel control resumes), reboot |
| No picture after the dGPU was powered down | `sudo dsi remove gpu`, reboot |
| Laptop sleeps when the lid closes | `sudo dsi apply headless`, check `HEADLESS_LID_SWITCH` and `systemd-analyze cat-config systemd/logind.conf` |
| Machine runs hot | Check vents and fans (`dsi-sysmon`, `sensors`); MacBook profile keeps Turbo off; never disable thermal protection |

## Reinstall

Build new installation media (`docs/INSTALLATION.md`) and reinstall; the
interactive medium asks before partitioning. Keep a copy of
`/etc/dsi/dsi.conf` and of the admin public keys: together they reproduce
the server's configuration.
