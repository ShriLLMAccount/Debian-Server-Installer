# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Fan control for Apple hardware with mbpfan. Fan limits are validated
# against the per-fan minimum/maximum that applesmc reports.
MODULE_DESCRIPTION="Fan control (mbpfan on Apple SMC hardware), validated against detected fan limits"
MODULE_ENABLE_KEY=COOLING_ENABLE

MBPFAN_CONF=/etc/mbpfan.conf
MBPFAN_DROPIN=/etc/systemd/system/mbpfan.service.d/50-dsi.conf
COOLING_MODULES_LOAD=/etc/modules-load.d/dsi-cooling.conf

cooling_method() {
    local m
    m=$(cfg COOLING_METHOD)
    if [[ $m == auto ]]; then
        if [[ -n $(hw_applesmc_fans) ]]; then m=mbpfan; else m=none; fi
    fi
    printf '%s' "$m"
}

module_supported() {
    case $(cooling_method) in
        none)
            log_skip "cooling: no supported fan controller detected (fans stay under firmware control)"
            return 1
            ;;
        mbpfan)
            if [[ -z $(hw_applesmc_fans) ]]; then
                log_skip "cooling: mbpfan requested but no applesmc fans detected; skipping"
                return 1
            fi
            ;;
    esac
    return 0
}

# Compute and validate per-fan limits. Prints "idx min max" lines.
cooling_fan_limits() {
    local idx hwmin hwmax label cmin cmax rc=0
    while read -r idx hwmin hwmax label; do
        [[ -n $idx ]] || continue
        cmin=0 cmax=0
        if ((idx <= 2)); then
            cmin=$(cfg "COOLING_MBPFAN_MIN_FAN${idx}_SPEED")
            cmax=$(cfg "COOLING_MBPFAN_MAX_FAN${idx}_SPEED")
        fi
        ((cmin == 0)) && cmin=$hwmin
        ((cmax == 0)) && cmax=$hwmax
        if ((hwmax <= 0 || hwmin < 0)); then
            log_error "fan $idx ($label): hardware limits unreadable (min=$hwmin max=$hwmax); refusing to configure"
            rc=1
            continue
        fi
        if ((cmin < hwmin)); then
            log_error "fan $idx ($label): configured minimum $cmin RPM is below the hardware minimum $hwmin"
            rc=1
        fi
        if ((cmax > hwmax)); then
            log_error "fan $idx ($label): configured maximum $cmax RPM exceeds the hardware maximum $hwmax"
            rc=1
        fi
        if ((cmin >= cmax)); then
            log_error "fan $idx ($label): minimum $cmin must be below maximum $cmax"
            rc=1
        fi
        printf '%s %s %s\n' "$idx" "$cmin" "$cmax"
    done < <(hw_applesmc_fans)
    return "$rc"
}

cooling_render_mbpfan() {
    local limits=$1 idx mn mx
    printf '# Managed by debian-server-installer (cooling module, profile %s).\n' "${DSI_PROFILE_RESOLVED:-?}"
    printf '# Fan limits validated against applesmc fanN_min/fanN_max at generation time.\n'
    printf '[general]\n'
    while read -r idx mn mx; do
        [[ -n $idx ]] || continue
        printf 'min_fan%s_speed = %s\nmax_fan%s_speed = %s\n' "$idx" "$mn" "$idx" "$mx"
    done <<<"$limits"
    printf 'low_temp = %s\nhigh_temp = %s\nmax_temp = %s\npolling_interval = %s\n' \
        "$(cfg COOLING_MBPFAN_LOW_TEMP)" "$(cfg COOLING_MBPFAN_HIGH_TEMP)" \
        "$(cfg COOLING_MBPFAN_MAX_TEMP)" "$(cfg COOLING_MBPFAN_POLLING_INTERVAL)"
}

module_apply() {
    local limits
    limits=$(cooling_fan_limits) || return 1
    pkg_ensure mbpfan || return 1
    printf '# Managed by debian-server-installer (cooling module)\napplesmc\ncoretemp\n' |
        ensure_file "$COOLING_MODULES_LOAD" 0644 root:root
    cooling_render_mbpfan "$limits" | ensure_file "$MBPFAN_CONF" 0644 root:root
    local conf_changed=$DSI_LAST_CHANGED
    cat <<'EOF' | ensure_file "$MBPFAN_DROPIN" 0644 root:root
# Managed by debian-server-installer (cooling module).
# Start after the Apple SMC charge-limit helper, which may briefly unload applesmc.
[Unit]
After=dsi-apple-smc-charge-limit.service systemd-modules-load.service

[Service]
Restart=on-failure
RestartSec=5
EOF
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable mbpfan.service --now || return 1
    if [[ $conf_changed == 1 ]]; then
        svc_restart mbpfan.service
    fi
    log_info "restore firmware fan control at any time with: systemctl stop mbpfan"
}

module_verify() {
    local d bad=0 i m
    if systemd_running; then
        if svc_is_active mbpfan; then log_ok "mbpfan active"; else
            log_error "mbpfan not active"
            bad=1
        fi
    fi
    d=$(hw_applesmc_dir)
    if [[ -n $d ]]; then
        for ((i = 1; i <= 8; i++)); do
            [[ -e $d/fan${i}_input ]] || continue
            m=$(read_file "$d/fan${i}_manual" 2>/dev/null || echo '?')
            log_info "fan$i: $(read_file "$d/fan${i}_input" 2>/dev/null || echo '?') RPM (manual=$m)"
        done
    fi
    return "$bad"
}

module_reconcile() {
    svc_daemon_reload
    svc_restart mbpfan.service
}
