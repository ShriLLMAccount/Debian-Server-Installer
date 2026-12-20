# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# nftables firewall in a dedicated table (ADR-010).
MODULE_DESCRIPTION="nftables input firewall (table inet dsi_filter) with SSH always reachable"
MODULE_ENABLE_KEY=FIREWALL_ENABLE
MODULE_REMOTE_RISK=1

FW_RULES=/etc/dsi/firewall.nft
FW_UNIT=/etc/systemd/system/dsi-firewall.service

module_supported() { return 0; }

# Split a CIDR list into v4/v6 comma-separated element lists.
_fw_split_sources() {
    local list=$1 item v4='' v6=''
    for item in $list; do
        if [[ $item == *:* ]]; then v6+="${v6:+, }$item"; else v4+="${v4:+, }$item"; fi
    done
    printf '%s|%s' "$v4" "$v6"
}

_fw_ports_set() {
    local ports=$1
    printf '%s' "${ports// /, }"
}

firewall_render() {
    local port sources v4 v6 tcp udp ts=0
    port=$(cfg SSH_PORT)
    sources=$(cfg FIREWALL_SSH_SOURCES)
    tcp=$(cfg FIREWALL_ALLOW_TCP_PORTS)
    udp=$(cfg FIREWALL_ALLOW_UDP_PORTS)
    cfg_true TAILSCALE_ENABLE && ts=1
    cat <<EOF
#!/usr/sbin/nft -f
# Managed by debian-server-installer (firewall module).
# Change /etc/dsi/dsi.conf and run 'dsi apply firewall' instead of editing.
# Only the input path is filtered; forwarding (e.g. Docker) is untouched.

table inet dsi_filter
delete table inet dsi_filter

table inet dsi_filter {
EOF
    if [[ $sources != any ]]; then
        IFS='|' read -r v4 v6 <<<"$(_fw_split_sources "$sources")"
        [[ -n $v4 ]] && printf '    set ssh_sources_v4 {\n        type ipv4_addr\n        flags interval\n        elements = { %s }\n    }\n\n' "$v4"
        [[ -n $v6 ]] && printf '    set ssh_sources_v6 {\n        type ipv6_addr\n        flags interval\n        elements = { %s }\n    }\n\n' "$v6"
    fi
    cat <<'EOF'
    chain input {
        type filter hook input priority filter; policy drop;

        ct state established,related accept
        ct state invalid drop
        iifname "lo" accept

        # ICMP/ICMPv6 needed for path MTU discovery and IPv6 neighbour discovery.
        ip protocol icmp icmp type { destination-unreachable, time-exceeded, parameter-problem } accept
        ip6 nexthdr icmpv6 icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem, nd-router-solicit, nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert, mld-listener-query } accept
        # DHCPv6 client replies.
        ip6 saddr fe80::/10 udp dport 546 accept
EOF
    if cfg_true FIREWALL_ALLOW_PING; then
        printf '        ip protocol icmp icmp type echo-request limit rate 10/second accept\n'
        printf '        ip6 nexthdr icmpv6 icmpv6 type echo-request limit rate 10/second accept\n'
    fi
    printf '\n        # SSH\n'
    if [[ $sources == any ]]; then
        printf '        tcp dport %s accept\n' "$port"
    else
        [[ -n $v4 ]] && printf '        ip saddr @ssh_sources_v4 tcp dport %s accept\n' "$port"
        [[ -n $v6 ]] && printf '        ip6 saddr @ssh_sources_v6 tcp dport %s accept\n' "$port"
    fi
    [[ -n $tcp ]] && printf '        tcp dport { %s } accept\n' "$(_fw_ports_set "$tcp")"
    [[ -n $udp ]] && printf '        udp dport { %s } accept\n' "$(_fw_ports_set "$udp")"
    cfg_true FIREWALL_ALLOW_MDNS && printf '        udp dport 5353 accept\n'
    if ((ts == 1)); then
        printf '\n        # Tailscale: direct WireGuard connections\n        udp dport 41641 accept\n'
        cfg_true FIREWALL_TRUST_TAILSCALE && printf '        iifname "tailscale0" accept\n'
    fi
    if cfg_true FIREWALL_LOG_DROPS; then
        printf '\n        limit rate 5/minute log prefix "dsi-drop: " level info\n'
    fi
    printf '    }\n}\n'
}

firewall_unit() {
    cat <<'EOF'
# Managed by debian-server-installer (firewall module).
[Unit]
Description=DSI nftables firewall (table inet dsi_filter)
Documentation=file:///opt/debian-server-installer/docs/SECURITY_MODEL.md
DefaultDependencies=no
Wants=network-pre.target
Before=network-pre.target shutdown.target
Conflicts=shutdown.target
ConditionPathExists=/etc/dsi/firewall.nft

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/dsi/firewall.nft
ExecReload=/usr/sbin/nft -f /etc/dsi/firewall.nft
ExecStop=-/usr/sbin/nft delete table inet dsi_filter

[Install]
WantedBy=sysinit.target
EOF
}

_fw_check_conflicts() {
    local svc
    for svc in firewalld ufw; do
        if svc_is_active "$svc"; then
            log_warn "$svc is active: packets must pass BOTH firewalls; consider disabling one"
        fi
    done
}

_fw_ssh_port_consistent() {
    local want eff
    want=$(cfg SSH_PORT)
    if is_live_system && is_root && have_cmd sshd; then
        eff=$(sshd -T 2>/dev/null | awk '$1 == "port" {print $2}' | tr '\n' ' ')
        if [[ -n $eff && " $eff " != *" $want "* ]]; then
            log_error "sshd listens on port(s) $eff but the firewall would allow SSH_PORT=$want; refusing (lock-out risk)"
            return 1
        fi
    fi
    return 0
}

module_apply() {
    local tmp
    pkg_ensure nftables || return 1
    _fw_check_conflicts
    _fw_ssh_port_consistent || return 1

    tmp=$(mktemp "$(dsi_tmpdir)/fw.XXXXXX")
    firewall_render >"$tmp"
    if have_cmd nft && is_live_system && ! is_dry_run; then
        local out rc=0
        out=$(nft -c -f "$tmp" 2>&1) || rc=$?
        if ((rc != 0)); then
            printf '%s\n' "$out" | sed 's/^/    nft: /' >&2
            rm -f -- "$tmp"
            log_error "generated ruleset failed 'nft -c' validation; nothing changed"
            return 1
        fi
    fi
    ensure_dir /etc/dsi 0755 root:root
    ensure_file "$FW_RULES" 0644 root:root <"$tmp"
    local rules_changed=$DSI_LAST_CHANGED
    rm -f -- "$tmp"
    firewall_unit | ensure_file "$FW_UNIT" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable dsi-firewall.service || return 1

    if is_live_system && have_cmd nft; then
        local loaded=0
        nft list table inet dsi_filter >/dev/null 2>&1 && loaded=1
        if [[ $rules_changed == 1 || $loaded == 0 ]]; then
            if is_dry_run; then
                log_dry "load firewall rules (nft -f $FW_RULES)"
            else
                run_cmd nft -f "$(dsi_path "$FW_RULES")" || return 1
                log_change "firewall rules loaded (SSH port $(cfg SSH_PORT) allowed from $(cfg FIREWALL_SSH_SOURCES))"
            fi
            mark_changed
        fi
    fi
}

module_verify() {
    local bad=0
    if [[ -f $(dsi_path "$FW_RULES") ]]; then log_ok "rules file present"; else
        log_error "rules file $FW_RULES missing"
        bad=1
    fi
    if is_live_system && is_root && have_cmd nft; then
        if nft list table inet dsi_filter >/dev/null 2>&1; then
            log_ok "table inet dsi_filter loaded"
            if nft list chain inet dsi_filter input 2>/dev/null | grep -q "tcp dport $(cfg SSH_PORT) accept"; then
                log_ok "SSH port $(cfg SSH_PORT) allowed"
            else
                log_error "SSH port $(cfg SSH_PORT) not found in the loaded ruleset"
                bad=1
            fi
        else
            log_error "table inet dsi_filter not loaded"
            bad=1
        fi
    fi
    if [[ $(svc_state dsi-firewall.service) == enabled ]]; then log_ok "dsi-firewall.service enabled"; else
        log_warn "dsi-firewall.service not enabled"
        bad=1
    fi
    return "$bad"
}

module_reconcile() {
    is_live_system && have_cmd nft || return 0
    if [[ -f $(dsi_path "$FW_RULES") ]]; then
        run_cmd nft -f "$(dsi_path "$FW_RULES")"
    else
        if nft list table inet dsi_filter >/dev/null 2>&1; then
            run_cmd nft delete table inet dsi_filter
        fi
    fi
}
