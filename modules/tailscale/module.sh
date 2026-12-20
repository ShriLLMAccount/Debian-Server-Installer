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

module_apply() {
    local codename
    codename=$(os_release_get VERSION_CODENAME)
    pkg_ensure ca-certificates curl gnupg || return 1
    apt_install_verified_key "$TS_BASE_URL/$codename.noarmor.gpg" "$TS_KEYRING" \
        "$(cfg TAILSCALE_REPO_KEY_FINGERPRINT)" Tailscale || return 1
    apt_sources_deb822 "$TS_SOURCES" "$TS_BASE_URL" "$codename" main "$TS_KEYRING" tailscale || return 1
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
