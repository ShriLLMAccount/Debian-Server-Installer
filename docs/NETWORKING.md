# Networking and remote administration

This guide covers the `networking`, `ssh`, `firewall` and `tailscale` modules
and how to administer a DSI server remotely without locking yourself out.
Configuration keys live in `/etc/dsi/dsi.conf`; `configuration/schema.conf`
is the complete reference with types and defaults.

If you are already locked out, go to [RECOVERY.md](RECOVERY.md).

## What runs by default

| Module | Default | What it does |
| --- | --- | --- |
| `networking` | on | Installs firmware packages for detected network controllers and Wi-Fi tools. **Leaves interface configuration alone** unless `NETWORK_MANAGE=true`. |
| `ssh` | on | Writes one sshd drop-in, `/etc/ssh/sshd_config.d/20-dsi.conf`, checks it with `sshd -t`, then reloads (does not restart) sshd. |
| `firewall` | on | Loads an nftables table `inet dsi_filter` (input policy drop) from `/etc/dsi/firewall.nft` through `dsi-firewall.service`. |
| `tailscale` | **off** | Installs the Tailscale client from Tailscale's signed APT repository. **Never joins a tailnet**; you run `sudo tailscale up` yourself. |

The `ssh` and `firewall` modules are marked as remote-access risks. Over SSH,
`dsi apply` asks before applying them and arms an automatic revert (see
[The remote-session safety net](#the-remote-session-safety-net)).

## Wired and Wi-Fi interfaces

### Default: keep the existing configuration

With `NETWORK_MANAGE=false` (the default), DSI does not touch
`/etc/network/interfaces`, NetworkManager or systemd-networkd. The Debian
installer has already configured the interface it installed through, and
that configuration stays as it is.

### Managed configuration (`NETWORK_MANAGE=true`)

DSI writes ifupdown drop-ins under `/etc/network/interfaces.d/`:

- `dsi-<wired>`: `allow-hotplug`, DHCPv4 and IPv6 autoconfiguration on the
  first wired interface (or `NETWORK_INTERFACE`).
- `dsi-<wifi>`: DHCP plus `wpa-conf /etc/wpa_supplicant/dsi-<wifi>.conf`, but
  only after you have added a Wi-Fi network (below).

Safeguards:

- An interface named in any ifupdown file DSI does not own
  (`/etc/network/interfaces` or another file in `interfaces.d/`, including
  as a bridge port, bond slave or VLAN raw device) is left alone, and an
  earlier `dsi-<iface>` file for it is removed: ifupdown would apply both
  stanzas together.
- DSI warns if `/etc/network/interfaces` does not source
  `/etc/network/interfaces.d/*` (its files would have no effect).
- A `dsi-<iface>` file for an interface that is no longer selected (after
  changing `NETWORK_INTERFACE`) is not removed automatically.
- If NetworkManager is installed and active, `NETWORK_MANAGE` is ignored.
- DSI never brings an interface down or up. New interface configuration
  takes effect at the next boot, or when you run `ifup <iface>` **on the
  console**.

### Adding a Wi-Fi network

```bash
sudo dsi wifi-add
```

The command asks for the SSID and passphrase on the terminal (the passphrase
is not echoed). It stores only the derived 256-bit PSK, never the passphrase,
in the root-only file `/etc/wpa_supplicant/dsi-<iface>.conf`. Wi-Fi
credentials are never part of `dsi.conf`, profiles or installer media.

### Firmware

`NETWORK_INSTALL_FIRMWARE=true` maps detected PCI network controllers to
Debian firmware packages: `firmware-iwlwifi` (Intel Wi-Fi),
`firmware-atheros`, `firmware-realtek` and `firmware-brcm80211` (Broadcom
FullMAC chips such as the BCM43602 in the MacBookPro11,5). These packages
come from the `non-free-firmware` component, which the installer enables.

Older Broadcom chips (for example BCM4331, BCM4360) need the proprietary
`wl` driver (`broadcom-sta-dkms`, in `non-free`). DSI prints a warning and
does **not** install it automatically: it builds a kernel module with DKMS
and is not something to add to a server without your decision. For a
server, a wired USB or Thunderbolt Ethernet adapter is often the more
reliable choice.

## SSH

The drop-in `/etc/ssh/sshd_config.d/20-dsi.conf` sets:

| Setting | Value |
| --- | --- |
| `Port` | `SSH_PORT` (22) |
| `PermitRootLogin` | `SSH_PERMIT_ROOT_LOGIN` (`no`) |
| `PubkeyAuthentication` | `yes` |
| `PasswordAuthentication` | from `SSH_PASSWORD_AUTH` (below) |
| `KbdInteractiveAuthentication`, `PermitEmptyPasswords`, `X11Forwarding`, `AllowAgentForwarding` | `no` |
| `AllowTcpForwarding` | `SSH_TCP_FORWARDING` (`local`) |
| `MaxAuthTries`, `LoginGraceTime` | `SSH_MAX_AUTH_TRIES` (4), 30 s |
| `ClientAliveInterval` / `CountMax` | 300 s / 2 |
| `AllowUsers` | `SSH_ALLOW_USERS`, if set |

Password authentication (`SSH_PASSWORD_AUTH`):

- `auto` (default): disabled **only if** the admin user
  (`BASE_ADMIN_USER`) has at least one valid public key in
  `~/.ssh/authorized_keys`; otherwise it stays enabled, with a warning.
- `no`: refused, and nothing is changed, when the admin user has no valid
  key. This prevents a lock-out.
- `yes`: always enabled.

Other safeguards:

- The new drop-in is checked with `sshd -t`. If that fails, the previous
  drop-in is restored and nothing is reloaded.
- sshd is **reloaded**, so established sessions survive and only new logins
  use the new settings. Keep your current session open and test a new login
  from a second terminal before you close it.
- If `ssh.socket` (socket activation) is in use, its listening port is
  updated through `/etc/systemd/system/ssh.socket.d/50-dsi.conf`.
- `dsi verify ssh` compares the effective port (`sshd -T`) with `SSH_PORT`
  and reports another `sshd_config.d` file overriding it (sshd uses the
  first value it reads).

Keys are installed from files you provide: `--authorized-keys` on the
installer, or the admin user's `authorized_keys`. DSI refuses files that
contain private keys.

## Firewall

The ruleset is generated from configuration, validated with `nft -c`, and
only then loaded. It lives in its own table, so it neither replaces nor
flushes other tables (Docker's, for example).

Input chain, policy **drop**:

- established/related traffic, loopback, and the ICMP/ICMPv6 types needed
  for path-MTU discovery and IPv6 neighbour discovery
- DHCPv6 client replies from link-local addresses
- ping, rate-limited, if `FIREWALL_ALLOW_PING=true` (default)
- SSH on `SSH_PORT`, from anywhere or only from `FIREWALL_SSH_SOURCES`
  (IPv4/IPv6 CIDRs)
- `FIREWALL_ALLOW_TCP_PORTS`, `FIREWALL_ALLOW_UDP_PORTS`, mDNS if enabled
- with Tailscale enabled: UDP 41641 (direct WireGuard connections) and,
  when `FIREWALL_TRUST_TAILSCALE=true`, everything arriving on `tailscale0`
- optional rate-limited logging of drops (`FIREWALL_LOG_DROPS`)

Output and forwarding are not filtered. `dsi-firewall.service` loads the
rules at boot; stopping it deletes the table.

If ufw or firewalld is active, DSI warns: packets then have to pass both
firewalls, which is a common source of confusion.

To open a port, add it to `/etc/dsi/dsi.conf`, for example
`FIREWALL_ALLOW_TCP_PORTS="8080 8443"`, then:

```bash
sudo dsi plan firewall    # shows the change without applying it
sudo dsi apply firewall
sudo dsi confirm          # only over SSH, from a new session, within the timeout
```

## Tailscale

Tailscale is off by default, including in the MacBook profile, until you
verify the repository key fingerprint (see below). To enable it:

1. Check the current fingerprint of Tailscale's Debian repository key from
   a source you trust, and compare it with `TAILSCALE_REPO_KEY_FINGERPRINT`
   in `configuration/schema.conf`. If they differ, set the verified value in
   `dsi.conf`.
2. Set `TAILSCALE_ENABLE=true` in `/etc/dsi/dsi.conf`, then run
   `sudo dsi apply tailscale firewall`.
3. Join your tailnet yourself: `sudo tailscale up`. DSI never runs this,
   never stores an auth key and never enables exit-node, subnet-router or
   `tailscale serve`/`funnel` features.

The key is downloaded over HTTPS and its OpenPGP fingerprint is compared
with the configured value before the repository is added. On a mismatch,
nothing is installed. No curl-to-shell installer is used.

Once you can reach the server over Tailscale, you can restrict public SSH,
for example `FIREWALL_SSH_SOURCES=192.168.1.0/24` for your LAN only. Keep
at least one path you have tested (LAN or console) before you narrow access.

## Exposure

DSI opens nothing to the internet by itself. Do not forward router ports to
the server unless you mean to. For remote access from outside your network,
use Tailscale (or another VPN you control) rather than exposing SSH
publicly. Ports that Docker containers publish (`-p`, `ports:`) are handled
by Docker's own nftables/iptables rules and **bypass the DSI input chain**;
the containers module warns about this. Bind published ports to
`127.0.0.1` or the Tailscale address when they should not be reachable from
the LAN.

## The remote-session safety net

When `dsi apply` runs over SSH (detected through `SSH_*` variables, an
sshd ancestor process, or a remote logind session, so it also works under
`sudo`):

1. It lists the remote-risk modules about to change (`ssh`, `firewall`)
   and asks for confirmation. Unconfirmed modules are skipped. `--yes`
   confirms non-interactively.
2. After applying them, it arms an automatic revert after
   `FIREWALL_CONFIRM_TIMEOUT` seconds (180 by default): a systemd timer, or
   a detached background process on systems without systemd.
3. Open a **new** SSH session. If it works, run `sudo dsi confirm`. If it
   does not, wait: the ssh and firewall changes of that run are rolled back
   when the timer fires.

The first-boot run after a fresh installation does not arm a revert (no
one is connected yet). The revert path was exercised in a Debian 13
container and is checked again in the QEMU tier; see
[TEST_RESULTS.md](TEST_RESULTS.md).

`DSI_REMOTE_SESSION=yes|no` overrides the detection, for example when you
work through a console server that DSI cannot recognise.
