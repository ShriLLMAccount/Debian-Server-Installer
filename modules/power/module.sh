# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Power management with a single owner per tunable (ADR-007).
MODULE_DESCRIPTION="Power management: TLP (server-safe), turbo boost, CPU policy, PowerTOP diagnostics"
MODULE_ENABLE_KEY=POWER_ENABLE

TLP_DROPIN=/etc/tlp.d/50-dsi-power.conf
CPU_CONF=/etc/dsi/cpu-power.conf
CPU_UNIT=/etc/systemd/system/dsi-cpu-power.service
WIFI_UDEV=/etc/udev/rules.d/70-dsi-wifi-powersave.rules

module_supported() { return 0; }

# Governor requested and available?
_power_governor_ok() {
    local g=$1 avail
    avail=$(hw_available_governors)
    [[ -z $avail || " $avail " == *" $g "* ]]
}

power_tlp_render() {
    local turbo gov epp aspm rpm usb wifi
    turbo=$(cfg POWER_TURBO)
    gov=$(cfg POWER_CPU_GOVERNOR)
    epp=$(cfg POWER_CPU_EPP)
    aspm=$(cfg POWER_PCIE_ASPM)
    rpm=$(cfg POWER_RUNTIME_PM)
    usb=$(cfg POWER_USB_AUTOSUSPEND)
    wifi=$(cfg POWER_WIFI_POWERSAVE)
    printf '# Managed by debian-server-installer (power module).\n'
    printf '# Only settings that differ from "keep" are listed; TLP defaults apply otherwise.\n'
    printf 'TLP_ENABLE=1\n'
    if [[ $turbo != keep ]]; then
        if [[ $(hw_turbo_interface) == none ]]; then
            log_warn "POWER_TURBO=$turbo but no turbo/boost control was detected; TLP will ignore it" >&2
        fi
        local v=1
        [[ $turbo == disabled ]] && v=0
        printf 'CPU_BOOST_ON_AC=%s\nCPU_BOOST_ON_BAT=%s\n' "$v" "$v"
    fi
    if [[ $gov != keep ]]; then
        if _power_governor_ok "$gov"; then
            printf 'CPU_SCALING_GOVERNOR_ON_AC=%s\nCPU_SCALING_GOVERNOR_ON_BAT=%s\n' "$gov" "$gov"
        else
            log_warn "governor '$gov' not offered by $(hw_cpufreq_driver) ($(hw_available_governors)); not set" >&2
        fi
    fi
    if [[ $epp != keep ]]; then
        if hw_has_epp; then
            printf 'CPU_ENERGY_PERF_POLICY_ON_AC=%s\nCPU_ENERGY_PERF_POLICY_ON_BAT=%s\n' "$epp" "$epp"
        else
            log_warn "POWER_CPU_EPP=$epp but this CPU/driver has no EPP; not set" >&2
        fi
    fi
    [[ $aspm != keep ]] && printf 'PCIE_ASPM_ON_AC=%s\nPCIE_ASPM_ON_BAT=%s\n' "$aspm" "$aspm"
    [[ $rpm != keep ]] && printf 'RUNTIME_PM_ON_AC=%s\nRUNTIME_PM_ON_BAT=%s\n' "$rpm" "$rpm"
    printf 'RUNTIME_PM_DRIVER_DENYLIST="%s"\n' "$(cfg POWER_RUNTIME_PM_DENYLIST_DRIVERS)"
    case $usb in
        off) printf 'USB_AUTOSUSPEND=0\n' ;;
        on) printf 'USB_AUTOSUSPEND=1\n' ;;
    esac
    [[ $wifi != keep ]] && printf 'WIFI_PWR_ON_AC=%s\nWIFI_PWR_ON_BAT=%s\n' "$wifi" "$wifi"
    return 0
}

power_cpu_conf_render() {
    printf '# Managed by debian-server-installer (power module); read by scripts/dsi-cpu-power\n'
    printf 'TURBO=%s\nGOVERNOR=%s\nEPP=%s\n' "$(cfg POWER_TURBO)" "$(cfg POWER_CPU_GOVERNOR)" "$(cfg POWER_CPU_EPP)"
}

power_cpu_unit_render() {
    cat <<EOF
# Managed by debian-server-installer (power module).
# Used only when TLP is not the power owner (POWER_TLP_ENABLE=false).
[Unit]
Description=DSI CPU power policy (turbo/governor/EPP)
After=systemd-modules-load.service
ConditionPathExists=$CPU_CONF
Conflicts=tlp.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$DSI_HELPER_DIR/dsi-cpu-power apply $CPU_CONF

[Install]
WantedBy=multi-user.target
EOF
}

_power_conflicts() {
    local p
    for p in power-profiles-daemon laptop-mode-tools tuned auto-cpufreq; do
        if pkg_is_installed "$p"; then
            log_warn "$p is installed and may compete with the power settings (owner: $(cfg_true POWER_TLP_ENABLE && echo TLP || echo dsi-cpu-power)); consider removing it"
        fi
    done
}

_power_apply_tlp() {
    pkg_ensure tlp || return 1
    power_tlp_render | ensure_file "$TLP_DROPIN" 0644 root:root
    local changed=$DSI_LAST_CHANGED
    # Ownership switch: our CPU service must not run alongside TLP.
    svc_disable dsi-cpu-power.service --now || true
    ensure_absent "$CPU_UNIT"
    ensure_absent "$CPU_CONF"
    ensure_absent "$DSI_HELPER_DIR/dsi-cpu-power"
    ensure_absent "$WIFI_UDEV"
    svc_enable tlp.service --now || return 1
    if [[ $changed == 1 ]] && is_live_system && have_cmd tlp; then
        if is_dry_run; then log_dry "run 'tlp start' to apply settings"; else
            run_cmd tlp start || log_warn "tlp start reported an error"
        fi
    fi
}

_power_apply_native() {
    ensure_absent "$TLP_DROPIN"
    if svc_is_active tlp.service || [[ $(svc_state tlp.service) == enabled ]]; then
        log_warn "TLP is enabled on this system but POWER_TLP_ENABLE=false; DSI's CPU service conflicts with tlp.service and will not start while TLP runs"
    fi
    install_helper dsi-cpu-power || return 1
    local helper_changed=$DSI_LAST_CHANGED
    power_cpu_conf_render | ensure_file "$CPU_CONF" 0644 root:root
    local conf_changed=$DSI_LAST_CHANGED
    [[ $helper_changed == 1 ]] && conf_changed=1
    power_cpu_unit_render | ensure_file "$CPU_UNIT" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable dsi-cpu-power.service || return 1
    if [[ $conf_changed == 1 ]] && is_live_system; then
        if is_dry_run; then log_dry "apply CPU policy now (dsi-cpu-power apply)"; else
            run_cmd "$(helper_path dsi-cpu-power)" apply "$(dsi_path "$CPU_CONF")" || log_warn "CPU policy could not be fully applied"
        fi
    fi
    local wifi
    wifi=$(cfg POWER_WIFI_POWERSAVE)
    if [[ $wifi == keep ]]; then
        ensure_absent "$WIFI_UDEV"
    else
        # shellcheck disable=SC2016  # $name is a udev substitution, not a shell variable
        printf '# Managed by debian-server-installer (power module)\nACTION=="add", SUBSYSTEM=="net", KERNEL=="wl*", RUN+="/usr/sbin/iw dev $name set power_save %s"\n' "$wifi" |
            ensure_file "$WIFI_UDEV" 0644 root:root
    fi
}

module_apply() {
    _power_conflicts
    if cfg_true POWER_TLP_ENABLE; then
        _power_apply_tlp || return 1
    else
        _power_apply_native || return 1
    fi
    if cfg_true POWER_POWERTOP_INSTALL; then
        pkg_ensure powertop
        log_debug "PowerTOP installed for diagnostics only (auto-tune is never run)"
    fi
}

module_verify() {
    local want state bad=0
    want=$(cfg POWER_TURBO)
    if [[ $want != keep ]]; then
        state=$(hw_turbo_state)
        if [[ $state == unknown ]]; then
            log_skip "turbo state unknown (no control interface)"
        elif [[ $state == "$want" ]]; then
            log_ok "turbo $state"
        else
            log_error "turbo is $state, expected $want"
            bad=1
        fi
    fi
    if cfg_true POWER_TLP_ENABLE && systemd_running; then
        if [[ $(svc_state tlp.service) == enabled ]]; then log_ok "tlp.service enabled"; else
            log_error "tlp.service not enabled"
            bad=1
        fi
    fi
    return "$bad"
}

module_reconcile() {
    svc_daemon_reload
    if is_live_system && have_cmd tlp && [[ -f $(dsi_path "$TLP_DROPIN") ]]; then
        run_cmd tlp start || true
    fi
}
