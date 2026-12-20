# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Tailscale from its signed APT repository. Never joins a tailnet automatically.
MODULE_DESCRIPTION="Tailscale client from the official signed repository (manual 'tailscale up')"
MODULE_ENABLE_KEY=TAILSCALE_ENABLE

TS_KEYRING=/usr/share/keyrings/tailscale-archive-keyring.gpg
TS_SOURCES=/etc/apt/sources.list.d/tailscale.sources
TS_BASE_URL=https://pkgs.tailscale.com/stable/debian
TS_SUPPORTED_CODENAMES=" bookworm trixie "

module_supported() {
    local codename
    codename=$(os_release_get VERSION_CODENAME 2>/dev/null) || codename=''
    if [[ $TS_SUPPORTED_CODENAMES != *" $codename "* ]]; then
        if cfg_true DSI_ALLOW_UNSUPPORTED_OS && [[ -n $codename ]]; then
            log_warn "tailscale: codename '$codename' not in the tested list; continuing (DSI_ALLOW_UNSUPPORTED_OS)"
            return 0
        fi
        log_skip "tailscale: Debian codename '${codename:-unknown}' is not supported"
        return 1
    fi
    return 0
}

# Print the primary key fingerprint of a keyring file (binary or armored).
ts_key_fingerprint() {
    local f=$1 home
    home=$(mktemp -d "$(dsi_tmpdir)/gnupg.XXXXXX")
    GNUPGHOME=$home gpg --batch --quiet --show-keys --with-colons "$f" 2>/dev/null |
        awk -F: '$1 == "pub" {p=1; next} p && $1 == "fpr" {print $10; exit}'
    rm -rf -- "$home"
}

# Count primary keys in a keyring file.
ts_key_count() {
    local f=$1 home
    home=$(mktemp -d "$(dsi_tmpdir)/gnupg.XXXXXX")
    GNUPGHOME=$home gpg --batch --quiet --show-keys --with-colons "$f" 2>/dev/null | grep -c '^pub:' || true
    rm -rf -- "$home"
}

_ts_install_key() {
    local codename=$1 want tmp fpr n
    want=$(cfg TAILSCALE_REPO_KEY_FINGERPRINT)
    if [[ -f $(dsi_path "$TS_KEYRING") ]] && [[ $(ts_key_fingerprint "$(dsi_path "$TS_KEYRING")") == "$want" ]]; then
        log_debug "tailscale keyring present with expected fingerprint"
        return 0
    fi
    if is_dry_run; then
        log_dry "download $TS_BASE_URL/$codename.noarmor.gpg and verify fingerprint $want"
        mark_changed
        return 0
    fi
    tmp=$(mktemp "$(dsi_tmpdir)/ts-key.XXXXXX")
    if ! curl --proto '=https' --tlsv1.2 -fsSL --max-time 60 -o "$tmp" "$TS_BASE_URL/$codename.noarmor.gpg"; then
        log_error "could not download the Tailscale repository key"
        return 1
    fi
    n=$(ts_key_count "$tmp")
    fpr=$(ts_key_fingerprint "$tmp")
    if [[ $n != 1 || $fpr != "$want" ]]; then
        log_error "Tailscale key verification FAILED: got $n key(s), fingerprint '${fpr:-none}', expected $want"
        log_error "nothing installed; verify the fingerprint published by Tailscale and set TAILSCALE_REPO_KEY_FINGERPRINT"
        return 1
    fi
    log_ok "Tailscale repository key fingerprint verified ($fpr)"
    ensure_file "$TS_KEYRING" 0644 root:root <"$tmp"
}

module_apply() {
    local codename
    codename=$(os_release_get VERSION_CODENAME)
    pkg_ensure ca-certificates curl gnupg || return 1
    _ts_install_key "$codename" || return 1
    printf '# Managed by debian-server-installer (tailscale module)\nTypes: deb\nURIs: %s\nSuites: %s\nComponents: main\nSigned-By: %s\n' \
        "$TS_BASE_URL" "$codename" "$TS_KEYRING" | ensure_file "$TS_SOURCES" 0644 root:root
    if [[ $DSI_LAST_CHANGED == 1 ]] && ! is_dry_run && is_live_system; then
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update || return 1
    fi
    pkg_ensure tailscale || return 1
    svc_enable tailscaled.service --now || return 1
    if is_live_system && have_cmd tailscale && ! is_dry_run; then
        local st
        st=$(tailscale status --json 2>/dev/null | sed -n 's/.*"BackendState": *"\([A-Za-z]*\)".*/\1/p' | head -n1)
        if [[ $st != Running ]]; then
            log_info "Tailscale is installed but not connected (state: ${st:-unknown})."
            log_info "Join your tailnet manually when ready:  sudo tailscale up"
        fi
    fi
}

module_verify() {
    local bad=0
    if pkg_is_installed tailscale; then log_ok "tailscale installed"; else
        log_error "tailscale not installed"
        bad=1
    fi
    if systemd_running; then
        if svc_is_active tailscaled; then log_ok "tailscaled active"; else
            log_error "tailscaled not active"
            bad=1
        fi
    fi
    return "$bad"
}
