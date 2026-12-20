# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Diagnostic tools. The thermal stress test is installed and configured but
# NEVER run by provisioning; an operator starts it explicitly with
# `dsi-thermal-test`.
MODULE_DESCRIPTION="Diagnostics: stress-ng thermal test with safety cut-offs (never run automatically), PowerTOP, sensors"
MODULE_ENABLE_KEY=DIAGNOSTICS_ENABLE

THERMAL_CONF=/etc/dsi/thermal.conf
THERMAL_DATA_DIR=/var/lib/dsi/thermal

module_supported() { return 0; }

diagnostics_conf_render() {
    cat <<EOF2
# Managed by debian-server-installer (diagnostics module); read by dsi-thermal-test.
# Profile: ${DSI_PROFILE_RESOLVED:-unknown}
CPU_CUTOFF_C=$(cfg THERMAL_CPU_CUTOFF_C)
BATTERY_CUTOFF_C=$(cfg THERMAL_BATTERY_CUTOFF_C)
REQUIRE_AC=$(cfg_true THERMAL_REQUIRE_AC && echo true || echo false)
BATTERY_SENSOR=$(cfg THERMAL_BATTERY_SENSOR)
SAMPLE_SECONDS=$(cfg THERMAL_SAMPLE_SECONDS)
OUT_DIR=$THERMAL_DATA_DIR
EOF2
}

module_apply() {
    pkg_ensure python3 stress-ng lm-sensors || return 1
    install_python_tools
    ensure_dir "$THERMAL_DATA_DIR" 0750 root:root
    diagnostics_conf_render | ensure_file "$THERMAL_CONF" 0644 root:root
    log_info "thermal test (manual only): dsi-thermal-test --duration 600 --workers $(hw_cpu_count)" \
        "— cut-offs CPU $(cfg THERMAL_CPU_CUTOFF_C) C, battery $(cfg THERMAL_BATTERY_CUTOFF_C) C"
}

module_verify() {
    local bad=0 t
    for t in stress-ng sensors; do
        if is_live_system && ! have_cmd "$t"; then
            log_error "$t not installed"
            bad=1
        fi
    done
    [[ -x $(helper_path dsi-thermal-test) ]] || {
        log_error "dsi-thermal-test not installed"
        bad=1
    }
    return "$bad"
}
