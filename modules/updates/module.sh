# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Security updates only; never release upgrades; kernels excluded by default.
MODULE_DESCRIPTION="Unattended Debian security updates (no release upgrades, kernels excluded)"
MODULE_ENABLE_KEY=UPDATES_ENABLE

UPDATES_CONF=/etc/apt/apt.conf.d/52dsi-unattended-upgrades

module_supported() { return 0; }

updates_render() {
    local periodic=0 reboot=false
    cfg_true UPDATES_UNATTENDED_SECURITY && periodic=1
    cfg_true UPDATES_AUTO_REBOOT && reboot=true
    cat <<EOF
// Managed by debian-server-installer (updates module).
// Security updates only. Debian's own 50unattended-upgrades also allows the
// main archive of the release (point-release updates); this file replaces
// that list. Matching is by codename, so a release upgrade never happens.
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=\${distro_codename},label=Debian-Security";
    "origin=Debian,codename=\${distro_codename}-security,label=Debian-Security";
};
APT::Periodic::Update-Package-Lists "$periodic";
APT::Periodic::Unattended-Upgrade "$periodic";
Unattended-Upgrade::Automatic-Reboot "$reboot";
Unattended-Upgrade::MinimalSteps "true";
EOF
    if cfg_true UPDATES_EXCLUDE_KERNEL; then
        cat <<'EOF'
// Kernels are updated manually after testing (project policy).
Unattended-Upgrade::Package-Blacklist {
    "^linux-image-";
    "^linux-headers-";
    "^linux-kbuild-";
    "^linux-modules-";
};
EOF
    fi
}

module_apply() {
    if cfg_true UPDATES_UNATTENDED_SECURITY; then
        pkg_ensure unattended-upgrades || return 1
    fi
    updates_render | ensure_file "$UPDATES_CONF" 0644 root:root
    if cfg_true UPDATES_UNATTENDED_SECURITY; then
        svc_enable apt-daily.timer || true
        svc_enable apt-daily-upgrade.timer || true
    fi
}

module_verify() {
    local val
    [[ -f $(dsi_path "$UPDATES_CONF") ]] || {
        log_error "$UPDATES_CONF missing"
        return 1
    }
    if is_live_system && have_cmd apt-config; then
        val=$(apt-config shell V APT::Periodic::Unattended-Upgrade 2>/dev/null | sed -n "s/^V='\(.*\)'$/\1/p")
        local want=0
        cfg_true UPDATES_UNATTENDED_SECURITY && want=1
        if [[ $val == "$want" ]]; then log_ok "APT::Periodic::Unattended-Upgrade=$val"; else
            log_error "APT::Periodic::Unattended-Upgrade is '$val', expected $want (another apt.conf.d file may override)"
            return 1
        fi
        if [[ $want == 1 ]]; then
            local extra
            extra=$(apt-config dump 2>/dev/null | sed -n 's/^Unattended-Upgrade::Origins-Pattern:: "\(.*\)";$/\1/p' |
                grep -v 'label=Debian-Security$' || true)
            if [[ -n $extra ]]; then
                log_error "unattended-upgrades also allows non-security origins: $(paste -sd' ' - <<<"$extra")"
                return 1
            fi
            log_ok "unattended-upgrades limited to Debian-Security origins"
        fi
    fi
    return 0
}
