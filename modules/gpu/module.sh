# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# GPU reporting and optional discrete-GPU power-down (vga_switcheroo).
# Power-down is opt-in (GPU_DGPU_POWER=off), refused while the dGPU drives the
# output or an external display is connected, and reversible. It is NOT
# physically validated on any profile (docs/HARDWARE_VALIDATION_REQUIRED.md).
MODULE_DESCRIPTION="GPU report; optional, reversible discrete-GPU power-down via vga_switcheroo (off by default)"
MODULE_ENABLE_KEY=GPU_ENABLE

DGPU_CONF=/etc/dsi/dgpu.conf
DGPU_UNIT=/etc/systemd/system/dsi-dgpu.service

module_supported() {
    if [[ -z $(hw_gpus) ]]; then
        log_skip "gpu: no PCI display controller detected"
        return 1
    fi
    return 0
}

gpu_report() {
    local slot ven dev cls bvga drv rt n=0
    while read -r slot ven dev cls bvga drv rt; do
        [[ -n $slot ]] || continue
        n=$((n + 1))
        log_info "GPU $slot: $(hw_gpu_vendor_name "$ven") $ven:$dev driver=$drv boot_vga=$bvga runtime_pm=$rt"
    done < <(hw_gpus)
    if ((n > 1)); then
        if hw_vgaswitcheroo_available; then
            log_info "hybrid graphics: vga_switcheroo available"
        else
            log_info "hybrid graphics: vga_switcheroo not available (debugfs not mounted, or not run as root)"
        fi
    fi
    local ext
    ext=$(hw_external_displays_connected | paste -sd' ' -)
    [[ -n $ext ]] && log_info "external displays connected: $ext"
    return 0
}

# Prints "active|power|pci" for the DIS client, or fails.
gpu_dis_state() {
    local line client active power pci
    hw_vgaswitcheroo_available || return 1
    while IFS= read -r line; do
        IFS=: read -r _ client active power pci <<<"$line"
        if [[ $client == DIS ]]; then
            printf '%s|%s|%s\n' "$active" "$power" "$pci"
            return 0
        fi
    done <"$(hw_vgaswitcheroo_path)"
    return 1
}

gpu_unit_render() {
    cat <<EOF
# Managed by debian-server-installer (gpu module).
# Powers down the INACTIVE discrete GPU; stopping the unit powers it up again.
[Unit]
Description=DSI discrete GPU power-down (vga_switcheroo)
After=sys-kernel-debug.mount systemd-modules-load.service
Requires=sys-kernel-debug.mount
ConditionPathExists=$DGPU_CONF

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$DSI_HELPER_DIR/dsi-dgpu off --config $DGPU_CONF
ExecStop=$DSI_HELPER_DIR/dsi-dgpu on --config $DGPU_CONF

[Install]
WantedBy=multi-user.target
EOF
}

gpu_disable_powerdown() {
    if [[ -f $(dsi_path "$DGPU_UNIT") ]]; then
        # Stopping runs ExecStop, which powers the dGPU back up.
        svc_disable dsi-dgpu.service --now || true
    fi
    ensure_absent "$DGPU_UNIT"
    ensure_absent "$DGPU_CONF"
    ensure_absent "$DSI_HELPER_DIR/dsi-dgpu"
}

gpu_apply_powerdown() {
    local s active power pci ext
    # Refusals leave the dGPU untouched and report the module as skipped,
    # so one machine's hardware does not abort provisioning.
    if ! s=$(gpu_dis_state); then
        log_warn "GPU_DGPU_POWER=off but vga_switcheroo is unavailable (single GPU, iGPU hidden by firmware," \
            "or debugfs not mounted). dGPU left as is."
        return "$DSI_RC_SKIPPED"
    fi
    IFS='|' read -r active power pci <<<"$s"
    if [[ $active == + ]]; then
        log_warn "the discrete GPU ($pci) is the active output; refusing to power it down. dGPU left as is."
        return "$DSI_RC_SKIPPED"
    fi
    ext=$(hw_external_displays_connected | paste -sd' ' -)
    if [[ -n $ext ]] && ! cfg_true GPU_DGPU_ALLOW_WITH_EXTERNAL_DISPLAY; then
        log_warn "external display connected ($ext); powering down the dGPU could disable it. Refusing." \
            "Set GPU_DGPU_ALLOW_WITH_EXTERNAL_DISPLAY=true only if the display is known to use the iGPU."
        return "$DSI_RC_SKIPPED"
    fi
    if [[ $power == DynOff || $power == DynPwr ]]; then
        log_info "discrete GPU $pci is under kernel runtime power management ($power); it is powered down" \
            "automatically when idle. No service is installed."
        gpu_disable_powerdown
        return 0
    fi
    local lockdown
    lockdown=$(hw_lockdown)
    if [[ $lockdown != none && $lockdown != unknown ]]; then
        log_warn "kernel lockdown '$lockdown' may block writes to debugfs (vga_switcheroo)"
    fi
    install_helper dsi-dgpu || return 1
    printf '# Managed by debian-server-installer (gpu module); read by dsi-dgpu\nALLOW_WITH_EXTERNAL_DISPLAY=%s\n' \
        "$(cfg_true GPU_DGPU_ALLOW_WITH_EXTERNAL_DISPLAY && echo true || echo false)" |
        ensure_file "$DGPU_CONF" 0644 root:root
    gpu_unit_render | ensure_file "$DGPU_UNIT" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable dsi-dgpu.service --now || return 1
    log_warn "discrete GPU power-down is enabled but NOT physically validated. Undo with: dsi remove gpu" \
        "(or: systemctl disable --now dsi-dgpu)"
}

module_apply() {
    gpu_report
    case $(cfg GPU_DGPU_POWER) in
        keep) gpu_disable_powerdown ;;
        off) gpu_apply_powerdown ;;
    esac
}

module_verify() {
    local s bad=0
    gpu_report
    if [[ $(cfg GPU_DGPU_POWER) == off ]] && s=$(gpu_dis_state); then
        local active power pci
        IFS='|' read -r active power pci <<<"$s"
        case $power in
            Off | DynOff) log_ok "discrete GPU $pci power=$power" ;;
            DynPwr) log_info "discrete GPU $pci power=DynPwr (runtime PM; in use or not yet idle)" ;;
            *)
                log_error "discrete GPU $pci power=$power (expected Off)"
                bad=1
                ;;
        esac
    fi
    return "$bad"
}

module_remove() {
    local rc=0
    if [[ -f $(dsi_path "$DGPU_UNIT") ]]; then
        svc_disable dsi-dgpu.service --now || rc=1
    fi
    module_remove_default || rc=1
    gpu_power_up_if_off || rc=1
    return "$rc"
}

# After a rollback removed the unit, make sure the dGPU is not left off.
gpu_power_up_if_off() {
    local s active power pci
    s=$(gpu_dis_state) || return 0
    IFS='|' read -r active power pci <<<"$s"
    [[ $power == Off && ! -f $(dsi_path "$DGPU_UNIT") ]] || return 0
    is_live_system || return 0
    if is_dry_run; then
        log_dry "power up discrete GPU $pci"
        return 0
    fi
    if printf 'ON\n' >"$(hw_vgaswitcheroo_path)" 2>/dev/null; then
        log_change "powered up discrete GPU $pci"
    else
        log_error "could not power up discrete GPU $pci; run: echo ON > /sys/kernel/debug/vgaswitcheroo/switch"
        return 1
    fi
}

module_reconcile() {
    svc_daemon_reload
    gpu_power_up_if_off
}
