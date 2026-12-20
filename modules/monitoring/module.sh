# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Lightweight local monitoring: periodic snapshots (temperatures, fans,
# battery, memory, disks, SMART, uptime), the RAPL CPU energy logger and
# smartd. No Grafana/Prometheus.
MODULE_DESCRIPTION="Local monitoring: sensor/disk/memory snapshots, SMART (smartd), RAPL CPU energy logger"
MODULE_ENABLE_KEY=MONITORING_ENABLE

MON_CONF=/etc/dsi/monitoring.conf
MON_DATA_DIR=/var/lib/dsi/monitoring
RAPL_DATA_DIR=/var/lib/dsi/rapl
SYSMON_SVC=/etc/systemd/system/dsi-sysmon.service
SYSMON_TIMER=/etc/systemd/system/dsi-sysmon.timer
RAPL_SVC=/etc/systemd/system/dsi-rapl-logger.service

module_supported() { return 0; }

# Whole disks that can report SMART (SATA/SAS/NVMe; not virtio, SD, loop...).
monitoring_smart_disks() {
    local d name
    for d in "$(sys_path /sys/block)"/*; do
        name=${d##*/}
        case $name in
            sd* | hd* | nvme*n*) ;;
            *) continue ;;
        esac
        [[ $(read_file "$d/removable" 2>/dev/null) == 1 ]] && continue
        printf '%s\n' "$name"
    done
    return 0
}

monitoring_conf_render() {
    cat <<EOF
# Managed by debian-server-installer (monitoring module).
SNAPSHOT_INTERVAL_MIN=$(cfg MONITORING_SNAPSHOT_INTERVAL_MIN)
RETENTION_DAYS=$(cfg MONITORING_RETENTION_DAYS)
DATA_DIR=$MON_DATA_DIR
SMART=$(cfg_true MONITORING_SMARTD && echo true || echo false)
RAPL_DATA_DIR=$RAPL_DATA_DIR
RAPL_SAMPLE_SECONDS=$(cfg MONITORING_RAPL_SAMPLE_SECONDS)
RAPL_RETENTION_DAYS=$(cfg MONITORING_RAPL_RETENTION_DAYS)
RAPL_MAX_PLAUSIBLE_WATTS=$(cfg MONITORING_RAPL_MAX_PLAUSIBLE_WATTS)
EOF
}

monitoring_rapl_wanted() {
    cfg_true MONITORING_RAPL_ENABLE && [[ -n $(hw_rapl_domains) ]]
}

module_apply() {
    local pkgs=(python3 lm-sensors) disks
    disks=$(monitoring_smart_disks)
    if cfg_true MONITORING_SMARTD && [[ -n $disks ]]; then
        pkgs+=(smartmontools)
    fi
    pkg_ensure "${pkgs[@]}" || return 1
    install_python_tools
    local tools_changed=$DSI_LAST_CHANGED

    ensure_dir "$MON_DATA_DIR" 0750 root:root
    ensure_dir "$RAPL_DATA_DIR" 0750 root:root
    monitoring_conf_render | ensure_file "$MON_CONF" 0644 root:root
    local conf_changed=$DSI_LAST_CHANGED units_changed=0

    render_template dsi-sysmon.service HELPER_DIR "$DSI_HELPER_DIR" CONF "$MON_CONF" DATA_DIR "$MON_DATA_DIR" |
        ensure_file "$SYSMON_SVC" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && units_changed=1
    render_template dsi-sysmon.timer INTERVAL "$(cfg MONITORING_SNAPSHOT_INTERVAL_MIN)" |
        ensure_file "$SYSMON_TIMER" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && units_changed=1

    if monitoring_rapl_wanted; then
        render_template dsi-rapl-logger.service HELPER_DIR "$DSI_HELPER_DIR" CONF "$MON_CONF" \
            RAPL_DATA_DIR "$RAPL_DATA_DIR" | ensure_file "$RAPL_SVC" 0644 root:root
        [[ $DSI_LAST_CHANGED == 1 ]] && units_changed=1
    else
        if cfg_true MONITORING_RAPL_ENABLE; then
            log_skip "RAPL energy counters not available on this CPU/kernel; energy logger not installed"
        fi
        if [[ -f $(dsi_path "$RAPL_SVC") ]]; then
            svc_disable dsi-rapl-logger.service --now || true
        fi
        ensure_absent "$RAPL_SVC"
        [[ $DSI_LAST_CHANGED == 1 ]] && units_changed=1
    fi
    [[ $units_changed == 1 ]] && svc_daemon_reload

    svc_enable dsi-sysmon.timer --now || return 1
    if monitoring_rapl_wanted; then
        svc_enable dsi-rapl-logger.service --now || return 1
        if [[ $conf_changed == 1 || $tools_changed == 1 || $units_changed == 1 ]]; then
            svc_restart dsi-rapl-logger.service
        fi
        log_info "RAPL values are CPU energy estimates, not wall power. Summaries: dsi-power-summary"
    fi

    if cfg_true MONITORING_SMARTD; then
        if [[ -n $disks ]]; then
            svc_enable smartmontools.service --now || log_warn "smartd could not be enabled"
        else
            log_skip "no SMART-capable disks (virtio/SD/eMMC only); smartd not enabled"
        fi
    fi
    log_info "current readings: dsi-sysmon show"
}

module_verify() {
    local bad=0
    if systemd_running; then
        if svc_is_active dsi-sysmon.timer; then log_ok "dsi-sysmon.timer active"; else
            log_error "dsi-sysmon.timer not active"
            bad=1
        fi
        if monitoring_rapl_wanted; then
            if svc_is_active dsi-rapl-logger.service; then log_ok "dsi-rapl-logger active"; else
                log_error "dsi-rapl-logger not active (journalctl -u dsi-rapl-logger)"
                bad=1
            fi
        fi
        if cfg_true MONITORING_SMARTD && [[ -n $(monitoring_smart_disks) ]]; then
            if svc_is_active smartmontools.service; then log_ok "smartd active"; else
                log_warn "smartd not active (no SMART-capable disk, or see journalctl -u smartmontools)"
            fi
        fi
    fi
    local latest
    latest=$(find "$(dsi_path "$MON_DATA_DIR")" -name 'sysmon-*.jsonl' -mmin -$(($(cfg MONITORING_SNAPSHOT_INTERVAL_MIN) * 3)) 2>/dev/null | head -n1)
    if [[ -n $latest ]]; then log_ok "recent snapshot: ${latest##*/}"; else
        log_info "no recent snapshot yet (first one runs 2 minutes after boot)"
    fi
    return "$bad"
}

module_reconcile() {
    svc_daemon_reload
}
