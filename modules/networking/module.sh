# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Networking: firmware and Wi-Fi tooling; optional ifupdown management (ADR-013).
# Never brings interfaces down; changes to interface configuration apply at
# the next boot or when the operator runs ifup.
MODULE_DESCRIPTION="Network firmware, Wi-Fi tools, optional ifupdown configuration (default: keep)"
MODULE_ENABLE_KEY=NETWORK_ENABLE

NET_DROPIN_DIR=/etc/network/interfaces.d

module_supported() { return 0; }

# Map detected network controllers to Debian firmware packages.
# Prints package names; warns about chips that need non-free drivers.
net_firmware_packages() {
    local slot ven dev cls
    local -A pk=()
    while read -r slot ven dev cls; do
        [[ -n $slot ]] || continue
        case $ven in
            0x8086) [[ $cls == 0x0280* ]] && pk[firmware-iwlwifi]=1 ;;
            0x168c) pk[firmware-atheros]=1 ;;
            0x10ec) pk[firmware-realtek]=1 ;;
            0x14e4)
                case $dev in
                    # brcmfmac PCIe chips (e.g. BCM43602 in MacBookPro11,4/11,5)
                    0x43ba | 0x43bb | 0x43bc | 0x43a3 | 0x43ec | 0x43ef | 0x4464 | 0x440d)
                        pk[firmware-brcm80211]=1
                        ;;
                    0x4331 | 0x4353 | 0x4357 | 0x4358 | 0x4359 | 0x4365 | 0x43a0 | 0x43b1 | 0x43b2)
                        log_warn "Broadcom $dev ($slot) needs the non-free 'wl' driver (broadcom-sta-dkms); not installed automatically (see docs/NETWORKING.md)"
                        ;;
                esac
                ;;
        esac
    done < <(hw_net_controllers)
    ((${#pk[@]} > 0)) && printf '%s\n' "${!pk[@]}" | sort
    return 0
}

net_has_wireless() {
    local c
    hw_net_controllers | awk '{print $4}' | grep -q '^0x0280' && return 0
    for c in "$(sys_path /sys/class/net)"/*; do
        [[ -d $c/wireless || -e $c/phy80211 ]] && return 0
    done
    return 1
}

# First interface of a kind: wired | wireless
net_first_iface() {
    local kind=$1 c name
    for c in "$(sys_path /sys/class/net)"/*; do
        [[ -e $c ]] || continue
        name=$(basename "$c")
        [[ $name == lo || $name == docker* || $name == veth* || $name == tailscale* || $name == br-* || $name == virbr* ]] && continue
        if [[ -d $c/wireless || -e $c/phy80211 ]]; then
            [[ $kind == wireless ]] && printf '%s' "$name" && return 0
        else
            [[ $kind == wired && -e $c/device ]] && printf '%s' "$name" && return 0
        fi
    done
    return 1
}

_net_iface_defined_elsewhere() {
    local iface=$1 f
    f=$(dsi_path /etc/network/interfaces)
    [[ -f $f ]] && grep -Eq "^[[:space:]]*(iface|auto|allow-hotplug)[[:space:]]+${iface}([[:space:]]|$)" "$f"
}

_net_manage() {
    local wired wifi wpaconf
    if pkg_is_installed network-manager && svc_is_active NetworkManager; then
        log_skip "NetworkManager manages networking; NETWORK_MANAGE is ignored"
        return 0
    fi
    pkg_ensure ifupdown isc-dhcp-client || pkg_ensure ifupdown || return 1
    wired=$(cfg NETWORK_INTERFACE)
    [[ $wired == auto ]] && wired=$(net_first_iface wired || true)
    if [[ -n $wired ]]; then
        if _net_iface_defined_elsewhere "$wired"; then
            log_skip "$wired is already configured in /etc/network/interfaces; leaving it"
            ensure_absent "$NET_DROPIN_DIR/dsi-$wired"
        else
            printf '# Managed by debian-server-installer (networking module)\nallow-hotplug %s\niface %s inet dhcp\niface %s inet6 auto\n' \
                "$wired" "$wired" "$wired" | ensure_file "$NET_DROPIN_DIR/dsi-$wired" 0644 root:root
        fi
    fi
    wifi=$(cfg NETWORK_WIFI_INTERFACE)
    [[ $wifi == auto ]] && wifi=$(net_first_iface wireless || true)
    if [[ -n $wifi ]]; then
        wpaconf=/etc/wpa_supplicant/dsi-$wifi.conf
        if [[ ! -f $(dsi_path "$wpaconf") ]]; then
            log_info "no Wi-Fi credentials for $wifi; add a network interactively with: sudo dsi wifi-add"
        elif _net_iface_defined_elsewhere "$wifi"; then
            log_skip "$wifi is already configured in /etc/network/interfaces; leaving it"
        else
            printf '# Managed by debian-server-installer (networking module)\nallow-hotplug %s\niface %s inet dhcp\n    wpa-conf %s\n' \
                "$wifi" "$wifi" "$wpaconf" | ensure_file "$NET_DROPIN_DIR/dsi-$wifi" 0644 root:root
        fi
    fi
    if [[ $DSI_CHANGED == 1 ]]; then
        log_info "interface configuration changed; it takes effect at the next boot (or run 'ifup <iface>' on the console)"
    fi
}

module_apply() {
    local -a pkgs=()
    if cfg_true NETWORK_INSTALL_FIRMWARE; then
        mapfile -t pkgs < <(net_firmware_packages)
        if ((${#pkgs[@]} > 0)); then
            local p avail=()
            for p in "${pkgs[@]}"; do
                if pkg_is_installed "$p" || pkg_has_candidate "$p" || is_dry_run; then
                    avail+=("$p")
                else
                    log_warn "$p is not available: enable the 'non-free-firmware' APT component"
                fi
            done
            ((${#avail[@]} > 0)) && pkg_ensure "${avail[@]}"
        fi
    fi
    if cfg_true NETWORK_WIFI_TOOLS && net_has_wireless; then
        pkg_ensure wpasupplicant iw wireless-regdb
    fi
    if cfg_true NETWORK_MANAGE; then
        _net_manage
    else
        log_skip "network configuration: keeping current (NETWORK_MANAGE=false)"
    fi
}

module_verify() {
    local default_if
    if is_live_system && have_cmd ip; then
        default_if=$(ip route show default 2>/dev/null | awk '{for (i=1;i<NF;i++) if ($i=="dev") {print $(i+1); exit}}')
        if [[ -n $default_if ]]; then log_ok "default route via $default_if"; else
            log_warn "no IPv4 default route"
        fi
    fi
    return 0
}
