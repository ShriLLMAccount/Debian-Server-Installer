#!/usr/bin/env bash
# Interactively add a Wi-Fi network for ifupdown + wpa_supplicant.
# The passphrase is never stored in plain text or in DSI configuration: only
# the derived 256-bit PSK is written, to a root-only file.
set -Eeuo pipefail
export LC_ALL=C
umask 077

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

[[ $EUID -eq 0 ]] || die "run as root"
[[ -t 0 ]] || die "needs an interactive terminal"
command -v wpa_passphrase >/dev/null || die "wpa_passphrase not found: apt-get install wpasupplicant"

ifaces=()
for c in /sys/class/net/*; do
    [[ -d $c/wireless || -e $c/phy80211 ]] && ifaces+=("$(basename "$c")")
done
((${#ifaces[@]} > 0)) || die "no wireless interface found"
iface=${ifaces[0]}
if ((${#ifaces[@]} > 1)); then
    read -r -p "Wireless interface (${ifaces[*]}) [$iface]: " ans
    iface=${ans:-$iface}
fi
[[ $iface =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || die "invalid interface name"

IFS= read -r -p "SSID: " ssid # IFS=: keep leading and trailing spaces
((${#ssid} >= 1 && ${#ssid} <= 32)) || die "SSID must be 1-32 characters"
[[ $ssid != *[[:cntrl:]]* && $ssid != *\"* ]] || die "SSID contains unsupported characters"

IFS= read -r -s -p "Passphrase (8-63 characters, not echoed): " pass
printf '\n'
IFS= read -r -s -p "Repeat passphrase: " pass2
printf '\n'
[[ $pass == "$pass2" ]] || die "passphrases differ"
((${#pass} >= 8 && ${#pass} <= 63)) || die "passphrase must be 8-63 characters"
[[ $pass =~ ^[[:print:]]+$ ]] || die "passphrase must be printable ASCII"

# wpa_passphrase prints a commented plain-text "#psk=" line: strip it.
block=$(printf '%s\n' "$pass" | wpa_passphrase "$ssid" | grep -v '^[[:space:]]*#psk=') ||
    die "wpa_passphrase could not derive a key for this SSID and passphrase"
unset pass pass2
grep -q '^[[:space:]]*psk=[0-9a-f]\{64\}$' <<<"$block" || die "could not derive the PSK" # dsi-secret-scan: allow (validates a derived hash)

conf=/etc/wpa_supplicant/dsi-$iface.conf
mkdir -p /etc/wpa_supplicant
tmp=$(mktemp /etc/wpa_supplicant/.dsi-wifi.XXXXXX)
trap 'rm -f -- "$tmp"' EXIT
{
    printf '# Managed by debian-server-installer (dsi wifi-add). Root-only file.\n'
    printf 'ctrl_interface=DIR=/run/wpa_supplicant GROUP=netdev\nupdate_config=0\n\n'
    # Keep other networks, replace one with the same SSID. The SSID goes
    # through the environment: awk -v would turn a backslash in it into an
    # escape sequence, and the old block would never match.
    if [[ -f $conf ]]; then
        DSI_SSID_LINE="ssid=\"$ssid\"" awk '
            /^network=\{/ {buf=$0 "\n"; inblk=1; skip=0; next}
            inblk { buf = buf $0 "\n"; if (index($0, ENVIRON["DSI_SSID_LINE"])) skip=1;
                    if ($0 ~ /^\}/) { if (!skip) printf "%s", buf; inblk=0 } next }
        ' "$conf"
    fi
    printf '%s\n' "$block"
} >"$tmp"
chmod 0600 "$tmp"
mv -f -- "$tmp" "$conf"
trap - EXIT
printf 'Saved %s (mode 0600) for interface %s.\n' "$conf" "$iface"
printf 'To use it: set NETWORK_MANAGE=true and NETWORK_WIFI_INTERFACE=%s in /etc/dsi/dsi.conf,\n' "$iface"
printf 'run "dsi apply networking", then reboot or run "ifup %s" from the local console.\n' "$iface"
