# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Battery charge limits.
#   sysfs     kernel charge_control_{end,start}_threshold, applied at boot by
#             dsi-battery-threshold.service (single owner, ADR-007)
#   apple-smc direct Apple SMC BCLM/BFCL writes through the vendored helper,
#             separately gated (BATTERY_APPLE_SMC_ENABLE, ADR-008/ADR-009)
# Anything else: informational message and skip.
MODULE_DESCRIPTION="Battery charge limits (kernel thresholds; Apple SMC only with explicit opt-in)"
MODULE_ENABLE_KEY=BATTERY_ENABLE

BAT_CONF=/etc/dsi/battery-threshold.conf
BAT_UNIT=/etc/systemd/system/dsi-battery-threshold.service
BAT_STATE_DIR=/var/lib/dsi/battery
BAT_ORIG=$BAT_STATE_DIR/sysfs-original.env

SMC_CONF=/etc/dsi/apple-smc-charge-limit.conf
SMC_UNIT=/etc/systemd/system/dsi-apple-smc-charge-limit.service
SMC_TOOL=/usr/local/lib/dsi/macbook-charge-limit
SMC_TOOL_SUM=$BAT_STATE_DIR/macbook-charge-limit.sha256
SMC_ORIG=$BAT_STATE_DIR/apple-smc-original.env
SMC_VALIDATED_MODELS="MacBookPro11,5"

battery_sysfs_batteries() {
    local b
    for b in $(hw_batteries); do
        [[ -n $(hw_battery_threshold_path "$b" end) ]] && printf '%s\n' "$b"
    done
    return 0
}

battery_is_apple_macbook() {
    [[ $(hw_dmi sys_vendor) == "Apple Inc." && $(hw_dmi product_name) == MacBook* ]] && hw_has_applesmc
}

# Resolve the method: sysfs > apple-smc (opted in) > none.
battery_method() {
    local m
    m=$(cfg BATTERY_METHOD)
    if [[ $m == auto ]]; then
        if [[ -n $(battery_sysfs_batteries) ]]; then
            m=sysfs
        elif battery_is_apple_macbook; then
            m=apple-smc
        else
            m=none
        fi
    fi
    printf '%s' "$m"
}

# A boot service from an earlier opt-in is still installed. Turning a method
# off must stop it, not merely skip the module and leave it running.
battery_leftover_units() {
    [[ -e $(dsi_path "$SMC_UNIT") || -e $(dsi_path "$SMC_CONF") || -e $(dsi_path "$BAT_UNIT") ]]
}

module_supported() {
    if [[ -z $(hw_batteries) ]]; then
        log_skip "battery: no system battery detected"
        return 1
    fi
    case $(battery_method) in
        none)
            battery_leftover_units && return 0 # module_apply turns them off
            log_skip "battery: this machine exposes no supported charge-limit interface (kernel charge_control_end_threshold absent); skipping"
            return 1
            ;;
        sysfs)
            if [[ -z $(battery_sysfs_batteries) ]]; then
                log_skip "battery: BATTERY_METHOD=sysfs but no battery exposes charge_control_end_threshold; skipping"
                return 1
            fi
            ;;
        apple-smc)
            if ! battery_is_apple_macbook; then
                log_skip "battery: Apple SMC method requested but this is not an Apple MacBook with applesmc; skipping"
                return 1
            fi
            if ! cfg_true BATTERY_APPLE_SMC_ENABLE; then
                battery_leftover_units && return 0 # module_apply turns them off
                log_skip "battery: Apple SMC charge limit available but disabled. Direct SMC writes are opt-in:" \
                    "set BATTERY_APPLE_SMC_ENABLE=true after reading docs/BATTERY.md"
                return 1
            fi
            ;;
    esac
    return 0
}

# ------------------------------------------------------------------ sysfs ----

battery_sysfs_conf_render() {
    local bats
    bats=$(battery_sysfs_batteries | paste -sd, -)
    printf '# Managed by debian-server-installer (battery module); read by dsi-battery-threshold\n'
    printf 'STOP=%s\nSTART=%s\nBATTERIES=%s\n' "$(cfg BATTERY_CHARGE_STOP)" "$(cfg BATTERY_CHARGE_START)" "$bats"
}

battery_sysfs_unit_render() {
    cat <<EOF
# Managed by debian-server-installer (battery module).
# Kernel battery thresholds are usually reset by firmware at boot; re-apply them.
[Unit]
Description=DSI battery charge thresholds
After=sysinit.target
ConditionPathExists=$BAT_CONF

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$DSI_HELPER_DIR/dsi-battery-threshold apply --config $BAT_CONF

[Install]
WantedBy=multi-user.target
EOF
}

# Record the values present before DSI first changed anything (once).
battery_sysfs_record_originals() {
    local b
    [[ -e $(dsi_path "$BAT_ORIG") ]] && return 0
    {
        printf '# Original thresholds recorded before the first DSI change\n'
        for b in $(battery_sysfs_batteries); do
            printf '%s_end=%s\n' "$b" "$(read_sys "/sys/class/power_supply/$b/charge_control_end_threshold" 2>/dev/null)"
            printf '%s_start=%s\n' "$b" "$(read_sys "/sys/class/power_supply/$b/charge_control_start_threshold" 2>/dev/null)"
        done
    } | ensure_file "$BAT_ORIG" 0644 root:root
}

# battery_sysfs_set BAT END [START] — journalled writes (so `dsi rollback`
# restores them), ordered so that start < end holds at every step.
battery_sysfs_set() {
    local b=$1 stop=$2 start=${3:-} base cur_start rc=0
    base=/sys/class/power_supply/$b
    if [[ -n $start && -n $(hw_battery_threshold_path "$b" start) ]]; then
        cur_start=$(read_sys "$base/charge_control_start_threshold" 2>/dev/null) || cur_start=''
        if [[ $cur_start =~ ^[0-9]+$ ]] && ((stop <= cur_start)); then
            sysfs_write "$base/charge_control_start_threshold" "$start" || rc=1
            sysfs_write "$base/charge_control_end_threshold" "$stop" || rc=1
        else
            sysfs_write "$base/charge_control_end_threshold" "$stop" || rc=1
            sysfs_write "$base/charge_control_start_threshold" "$start" || rc=1
        fi
    else
        sysfs_write "$base/charge_control_end_threshold" "$stop" || rc=1
    fi
    if ! is_dry_run; then
        local got
        got=$(read_sys "$base/charge_control_end_threshold" 2>/dev/null)
        if [[ $got != "$stop" ]]; then
            log_warn "battery $b: end threshold reads back '$got' (requested $stop); the firmware may accept only specific values"
            rc=1
        fi
    fi
    return "$rc"
}

battery_sysfs_write_live() {
    local stop start b rc=0
    stop=$(cfg BATTERY_CHARGE_STOP)
    start=$(cfg BATTERY_CHARGE_START)
    for b in $(battery_sysfs_batteries); do
        if ((start > 0)); then
            [[ -n $(hw_battery_threshold_path "$b" start) ]] ||
                log_info "battery $b: no start threshold interface; only the stop threshold is set"
            battery_sysfs_set "$b" "$stop" "$start" || rc=1
        else
            battery_sysfs_set "$b" "$stop" || rc=1
        fi
    done
    return "$rc"
}

battery_apply_sysfs() {
    battery_smc_disable
    battery_sysfs_record_originals
    install_helper dsi-battery-threshold || return 1
    battery_sysfs_conf_render | ensure_file "$BAT_CONF" 0644 root:root
    battery_sysfs_unit_render | ensure_file "$BAT_UNIT" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable dsi-battery-threshold.service || return 1
    if is_live_system; then
        battery_sysfs_write_live || log_warn "battery thresholds were not fully applied"
    fi
    log_info "battery: charge stops at $(cfg BATTERY_CHARGE_STOP)%; status: $DSI_HELPER_DIR/dsi-battery-threshold status"
}

battery_sysfs_disable() {
    svc_disable dsi-battery-threshold.service || true
    ensure_absent "$BAT_UNIT"
    ensure_absent "$BAT_CONF"
}

# -------------------------------------------------------------- apple-smc ----

battery_smc_build() {
    local src=$DSI_HOME/third_party/macbook-charge-limit tmp out sum
    if ! (cd "$src" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1; then
        log_error "vendored macbook-charge-limit source failed checksum verification; refusing to build"
        return 1
    fi
    if is_dry_run; then
        log_dry "build $SMC_TOOL from third_party/macbook-charge-limit (commit $(sed -n 's/^COMMIT=//p' "$src/UPSTREAM"))"
        mark_changed
        return 0
    fi
    have_cmd gcc || {
        log_error "gcc is required to build the SMC helper (pkg_ensure failed?)"
        return 1
    }
    tmp=$(dsi_tmpdir)
    out=$tmp/macbook-charge-limit
    run_cmd gcc -O2 -Wall -Wextra -o "$out" "$src/src/macbook-charge-limit.c" || {
        log_error "building the SMC helper failed"
        return 1
    }
    ensure_file "$SMC_TOOL" 0755 root:root <"$out" || return 1
    sum=$(sha256sum "$out" | awk '{print $1}')
    printf '%s  %s\n' "$sum" "$SMC_TOOL" | ensure_file "$SMC_TOOL_SUM" 0644 root:root
}

battery_smc_conf_render() {
    printf '# Managed by debian-server-installer (battery module); read by dsi-apple-smc-charge-limit\n'
    printf 'ENABLE=true\nLIMIT=%s\nALLOW_UNVALIDATED=%s\n' "$(cfg BATTERY_CHARGE_STOP)" \
        "$(cfg_true BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL && echo true || echo false)"
}

battery_smc_unit_render() {
    cat <<EOF
# Managed by debian-server-installer (battery module).
# Direct Apple SMC write (BCLM/BFCL). Explicitly opted in via
# BATTERY_APPLE_SMC_ENABLE=true. Runs before mbpfan because it briefly
# unloads applesmc; the helper always reloads applesmc and restarts mbpfan.
[Unit]
Description=DSI Apple SMC battery charge limit
After=systemd-modules-load.service
Before=mbpfan.service
ConditionPathExists=$SMC_CONF

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$DSI_HELPER_DIR/dsi-apple-smc-charge-limit apply --config $SMC_CONF
TimeoutStartSec=120

[Install]
WantedBy=multi-user.target
EOF
}

battery_apply_smc() {
    local product
    product=$(hw_dmi product_name)
    if [[ " $SMC_VALIDATED_MODELS " != *" $product "* ]] && ! cfg_true BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL; then
        log_error "Apple SMC writes are validated only on: $SMC_VALIDATED_MODELS (this is $product)."
        log_error "Set BATTERY_APPLE_SMC_ALLOW_UNVALIDATED_MODEL=true only after reviewing docs/BATTERY.md"
        return 1
    fi
    local lockdown
    lockdown=$(hw_lockdown)
    if [[ $lockdown != none && $lockdown != unknown ]]; then
        log_error "kernel lockdown is '$lockdown'; direct SMC port access is blocked (Secure Boot?). Not configuring."
        return 1
    fi
    battery_sysfs_disable
    pkg_ensure gcc libc6-dev || return 1
    battery_smc_build || return 1
    local tool_changed=$DSI_LAST_CHANGED
    install_helper dsi-apple-smc-charge-limit || return 1
    battery_smc_conf_render | ensure_file "$SMC_CONF" 0600 root:root
    local conf_changed=$DSI_LAST_CHANGED
    battery_smc_unit_render | ensure_file "$SMC_UNIT" 0644 root:root
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_daemon_reload
    svc_enable dsi-apple-smc-charge-limit.service || return 1
    if is_live_system && { [[ $conf_changed == 1 || $tool_changed == 1 ]] || ! svc_is_active dsi-apple-smc-charge-limit.service; }; then
        # The helper writes only when the SMC value differs from the target.
        svc_restart dsi-apple-smc-charge-limit.service --start ||
            log_warn "SMC charge limit service failed; see: journalctl -u dsi-apple-smc-charge-limit"
    fi
    log_warn "Apple SMC charge limit (BCLM/BFCL=$(cfg BATTERY_CHARGE_STOP)) is enabled. The exact cutoff when charging" \
        "from below has NOT been physically validated; see docs/HARDWARE_VALIDATION_REQUIRED.md"
}

battery_smc_disable() {
    svc_disable dsi-apple-smc-charge-limit.service || true
    ensure_absent "$SMC_UNIT"
    ensure_absent "$SMC_CONF"
}

# ------------------------------------------------------------ interface ----

# Stop the boot services of a method that was turned off. No SMC write: the
# operator has just withdrawn consent to them.
battery_turn_off() {
    local had_smc=0
    [[ -e $(dsi_path "$SMC_UNIT") || -e $(dsi_path "$SMC_CONF") ]] && had_smc=1
    battery_smc_disable
    battery_sysfs_disable
    log_info "battery: charge-limit boot services turned off ($1)"
    if ((had_smc)); then
        log_warn "the Apple SMC keeps its current charge limit until it is changed: 'sudo dsi remove battery'" \
            "restores the recorded original (one SMC write), or reset the SMC (docs/BATTERY.md)"
    fi
}

module_apply() {
    case $(battery_method) in
        sysfs) battery_apply_sysfs ;;
        apple-smc)
            if cfg_true BATTERY_APPLE_SMC_ENABLE; then
                battery_apply_smc
            else
                battery_turn_off "BATTERY_APPLE_SMC_ENABLE=false"
            fi
            ;;
        none) battery_turn_off "BATTERY_METHOD=none" ;;
    esac
}

module_verify() {
    local b got want bad=0
    want=$(cfg BATTERY_CHARGE_STOP)
    case $(battery_method) in
        sysfs)
            for b in $(battery_sysfs_batteries); do
                got=$(read_sys "/sys/class/power_supply/$b/charge_control_end_threshold" 2>/dev/null)
                if [[ $got == "$want" ]]; then log_ok "battery $b: end threshold $got%"; else
                    log_error "battery $b: end threshold is '$got' (expected $want)"
                    bad=1
                fi
            done
            ;;
        apple-smc)
            if ! cfg_true BATTERY_APPLE_SMC_ENABLE; then
                if [[ -e $(dsi_path "$SMC_UNIT") ]]; then
                    log_error "Apple SMC charge limit service is installed although BATTERY_APPLE_SMC_ENABLE=false (run: dsi apply battery)"
                    bad=1
                else
                    log_ok "Apple SMC charge limit service off (BATTERY_APPLE_SMC_ENABLE=false)"
                fi
                return "$bad"
            fi
            if systemd_running; then
                if svc_is_active dsi-apple-smc-charge-limit.service; then
                    log_ok "dsi-apple-smc-charge-limit.service active"
                else
                    log_error "dsi-apple-smc-charge-limit.service is not active"
                    bad=1
                fi
            fi
            if [[ -x $(helper_path dsi-apple-smc-charge-limit) ]]; then
                "$(helper_path dsi-apple-smc-charge-limit)" status --config "$(dsi_path "$SMC_CONF")" 2>&1 |
                    sed 's/^/      /' >&2 || true
            fi
            ;;
    esac
    return "$bad"
}

# Removal: restore the recorded original limits, then files and units.
module_remove() {
    local rc=0 line b
    if [[ -f $(dsi_path "$SMC_ORIG") && -x $(helper_path dsi-apple-smc-charge-limit) ]] && is_live_system; then
        if is_dry_run; then log_dry "restore original Apple SMC charge limit from $SMC_ORIG"; else
            run_cmd "$(helper_path dsi-apple-smc-charge-limit)" restore --config "$(dsi_path "$SMC_CONF")" || {
                log_error "could not restore the original SMC values; an SMC reset restores factory values"
                rc=1
            }
        fi
    fi
    if [[ -f $(dsi_path "$BAT_ORIG") ]] && is_live_system; then
        local -A ends=() starts=()
        while IFS= read -r line; do
            if [[ $line =~ ^([A-Za-z0-9_]+)_end=([0-9]+)$ ]]; then
                ends[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
            elif [[ $line =~ ^([A-Za-z0-9_]+)_start=([0-9]+)$ ]]; then
                starts[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
            fi
        done <"$(dsi_path "$BAT_ORIG")"
        for b in "${!ends[@]}"; do
            [[ -n $(hw_battery_threshold_path "$b" end) ]] || continue
            battery_sysfs_set "$b" "${ends[$b]}" "${starts[$b]:-}" || rc=1
        done
    fi
    module_remove_default || rc=1
    return "$rc"
}

module_reconcile() {
    svc_daemon_reload
    if [[ -f $(dsi_path "$SMC_ORIG") && ! -f $(dsi_path "$SMC_UNIT") ]]; then
        log_info "note: an Apple SMC charge limit stays in the SMC until it is changed. 'dsi remove battery'" \
            "restores the recorded original; 'dsi rollback' does not write to the SMC."
    fi
}
