# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Headless operation: no sleep, lid switch handling, console blanking.
# Thermal protection is never touched.
MODULE_DESCRIPTION="Headless operation: disable sleep, lid-switch policy, console blanking"
MODULE_ENABLE_KEY=HEADLESS_ENABLE

LOGIND_DROPIN=/etc/systemd/logind.conf.d/50-dsi-headless.conf
SLEEP_DROPIN=/etc/systemd/sleep.conf.d/50-dsi-headless.conf
BLANK_UNIT=/etc/systemd/system/dsi-console-blank.service
SLEEP_TARGETS=(sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target)

module_supported() { return 0; }

headless_logind_render() {
    local lid power
    lid=$(cfg HEADLESS_LID_SWITCH)
    power=poweroff
    cfg_true HEADLESS_IGNORE_POWER_KEY && power=ignore
    printf '# Managed by debian-server-installer (headless module)\n[Login]\n'
    if [[ $lid != keep ]]; then
        printf 'HandleLidSwitch=%s\nHandleLidSwitchExternalPower=%s\nHandleLidSwitchDocked=%s\n' "$lid" "$lid" "$lid"
    fi
    if cfg_true HEADLESS_DISABLE_SLEEP; then
        printf 'HandleSuspendKey=ignore\nHandleHibernateKey=ignore\nIdleAction=ignore\n'
    fi
    printf 'HandlePowerKey=%s\n' "$power"
}

_headless_reload_logind() {
    systemd_running || return 0
    local can
    can=$(systemctl show -p CanReload --value systemd-logind 2>/dev/null || echo no)
    if [[ $can == yes ]]; then
        if is_dry_run; then log_dry "reload systemd-logind"; else
            run_cmd systemctl reload systemd-logind && log_change "reloaded systemd-logind"
        fi
    else
        log_info "systemd-logind cannot reload here; the lid/power-key policy applies after the next reboot"
    fi
}

# The last mask or unmask of UNIT journalled for this module, in run order
# (a rollback journals its unmask too): unit_mask, unit_unmask or nothing.
_headless_last_mask_event() {
    state_journal_for_module headless |
        awk -F'\t' -v u="$1" '($3 == "unit_mask" || $3 == "unit_unmask") && $4 == u { last = $3 } END { print last }'
}

# Unmask sleep targets that DSI masked (never ones the admin masked). A mask
# counts as DSI's only while DSI's last event for the unit is that mask: after
# DSI unmasked it (apply or rollback), a mask present now is the admin's.
_headless_unmask_ours() {
    local t
    for t in "${SLEEP_TARGETS[@]}"; do
        [[ $(svc_state "$t") == masked ]] || continue
        if [[ $(_headless_last_mask_event "$t") == unit_mask ]]; then
            svc_unmask "$t"
        else
            log_skip "$t is masked but not by DSI; leaving it"
        fi
    done
}

module_apply() {
    local changed_logind
    headless_logind_render | ensure_file "$LOGIND_DROPIN" 0644 root:root
    changed_logind=$DSI_LAST_CHANGED

    if cfg_true HEADLESS_DISABLE_SLEEP; then
        printf '# Managed by debian-server-installer (headless module)\n[Sleep]\nAllowSuspend=no\nAllowHibernation=no\nAllowSuspendThenHibernate=no\nAllowHybridSleep=no\n' |
            ensure_file "$SLEEP_DROPIN" 0644 root:root
        local t
        for t in "${SLEEP_TARGETS[@]}"; do
            svc_mask "$t" || log_warn "could not mask $t"
        done
    else
        ensure_absent "$SLEEP_DROPIN"
        _headless_unmask_ours
    fi
    [[ $changed_logind == 1 ]] && _headless_reload_logind

    local blank
    blank=$(cfg HEADLESS_CONSOLE_BLANK_MINUTES)
    if [[ $blank == -1 ]]; then
        svc_disable dsi-console-blank.service || true
        ensure_absent "$BLANK_UNIT"
    else
        cat <<EOF | ensure_file "$BLANK_UNIT" 0644 root:root
# Managed by debian-server-installer (headless module)
[Unit]
Description=DSI console blanking on tty1 (${blank} min, 0 = never)
ConditionPathExists=/dev/tty1
After=systemd-vconsole-setup.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/setterm --term linux --blank ${blank} --powerdown ${blank}
StandardOutput=tty
TTYPath=/dev/tty1

[Install]
WantedBy=multi-user.target
EOF
        if [[ $DSI_LAST_CHANGED == 1 ]]; then
            svc_daemon_reload
            svc_restart dsi-console-blank.service --start
        fi
        svc_enable dsi-console-blank.service || true
    fi
}

module_verify() {
    local bad=0 t
    if [[ -f $(dsi_path "$LOGIND_DROPIN") ]]; then log_ok "logind drop-in present"; else
        log_error "logind drop-in missing"
        bad=1
    fi
    if cfg_true HEADLESS_DISABLE_SLEEP; then
        for t in "${SLEEP_TARGETS[@]}"; do
            if [[ $(svc_state "$t") == masked ]]; then log_ok "$t masked"; else
                log_error "$t not masked"
                bad=1
            fi
        done
    fi
    return "$bad"
}

module_reconcile() {
    svc_daemon_reload
    _headless_reload_logind
}
