#!/usr/bin/env bats
# The generated nftables ruleset is checked by the real nft parser
# (`nft -c -f`: check only, nothing is loaded) for representative settings.

load ../helpers/common
load ../helpers/lib

setup() {
    command -v nft >/dev/null || skip "nft not installed"
    nft -c -f - <<<'table inet dsi_probe { }' 2>/dev/null || skip "nft -c not permitted here (needs CAP_NET_ADMIN)"
    dsi_lib_load
    OPT_CONFIG='' OPT_NO_SYSTEM_CONFIG=1 OPT_PROFILE=generic-x86_64 OPT_KEEP_GOING=0
}

render() { # render KEY=VALUE... -> $BATS_TEST_TMPDIR/rules.nft
    OPT_SETS=(BASE_HOSTNAME=h BASE_ADMIN_USER=u "$@")
    load_configuration
    # shellcheck source=/dev/null
    source "$REPO/modules/firewall/module.sh"
    firewall_render >"$BATS_TEST_TMPDIR/rules.nft"
}

nft_check() {
    run nft -c -f "$BATS_TEST_TMPDIR/rules.nft"
    [[ $status == 0 ]] || {
        printf '%s\n' "$output" >&2
        cat -n "$BATS_TEST_TMPDIR/rules.nft" >&2
        return 1
    }
}

@test "default ruleset parses and always accepts SSH" {
    render
    nft_check
    grep -q 'tcp dport 22 .*accept' "$BATS_TEST_TMPDIR/rules.nft"
    grep -q 'policy drop' "$BATS_TEST_TMPDIR/rules.nft"
}

@test "SSH restricted to IPv4 and IPv6 source networks" {
    render 'FIREWALL_SSH_SOURCES=192.168.1.0/24 100.64.0.0/10 fd00::/8' SSH_PORT=2222
    nft_check
    grep -q 'ssh_sources_v4' "$BATS_TEST_TMPDIR/rules.nft"
    grep -q 'ssh_sources_v6' "$BATS_TEST_TMPDIR/rules.nft"
    grep -q '2222' "$BATS_TEST_TMPDIR/rules.nft"
}

@test "IPv4-only sources do not leave IPv6 SSH open" {
    render 'FIREWALL_SSH_SOURCES=10.0.0.0/8'
    nft_check
    [[ $(grep -c 'tcp dport 22' "$BATS_TEST_TMPDIR/rules.nft") == 1 ]]
    grep -q 'ip saddr @ssh_sources_v4 tcp dport 22 accept' "$BATS_TEST_TMPDIR/rules.nft"
}

@test "extra ports, ranges, mDNS, logging, no ping, Tailscale trust" {
    render 'FIREWALL_ALLOW_TCP_PORTS=80 443 8000-8010' 'FIREWALL_ALLOW_UDP_PORTS=51820' \
        FIREWALL_ALLOW_MDNS=true FIREWALL_LOG_DROPS=true FIREWALL_ALLOW_PING=false TAILSCALE_ENABLE=true
    nft_check
    grep -q 'tailscale0' "$BATS_TEST_TMPDIR/rules.nft"
    grep -q '5353' "$BATS_TEST_TMPDIR/rules.nft"
}

@test "only the dsi_filter table is touched (no flush ruleset)" {
    render
    refute_grep 'flush ruleset' "$BATS_TEST_TMPDIR/rules.nft"
    [[ $(grep -c '^table inet dsi_filter' "$BATS_TEST_TMPDIR/rules.nft") == 2 ]]
}

@test "an SSH port written with a leading zero opens the port sshd listens on" {
    # Regression: nft parses "022" as octal (port 18) while sshd parses 22.
    render SSH_PORT=022
    nft_check
    grep -q 'tcp dport 22 accept' "$BATS_TEST_TMPDIR/rules.nft"
    refute_grep 'dport 0' "$BATS_TEST_TMPDIR/rules.nft"
    # Compare the bytecode nft generates with that of a plain "22" rule.
    nft --debug=netlink -c -f "$BATS_TEST_TMPDIR/rules.nft" 2>&1 | grep -q 'cmp eq reg 1 0x00001600'
}
