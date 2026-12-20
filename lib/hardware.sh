# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Runtime hardware detection. Read-only. All paths go through sys_path so
# tests can substitute fixture trees (DSI_SYSFS_ROOT).

hw_dmi() {
    local v
    v=$(read_sys "/sys/class/dmi/id/$1" 2>/dev/null) || v=''
    printf '%s' "$v"
}

hw_firmware_mode() {
    if [[ -d $(sys_path /sys/firmware/efi) ]]; then
        printf 'uefi'
    else
        printf 'bios'
    fi
}

# Chassis types 8,9,10,14,31,32 are portable/laptop/notebook/sub-notebook/convertible/detachable.
hw_is_laptop() {
    local t
    t=$(hw_dmi chassis_type)
    [[ $t =~ ^(8|9|10|14|31|32)$ ]] && return 0
    [[ -n $(hw_batteries) ]]
}

_hw_cpuinfo_field() {
    local field=$1 f
    f=$(sys_path /proc/cpuinfo)
    [[ -r $f ]] || return 0
    awk -F': *' -v k="$field" '$1 ~ "^"k"[ \t]*$" {print $2; exit}' "$f"
}

hw_cpu_vendor() { _hw_cpuinfo_field vendor_id; }
hw_cpu_model() { _hw_cpuinfo_field 'model name'; }

hw_cpu_count() {
    local f
    f=$(sys_path /proc/cpuinfo)
    [[ -r $f ]] || {
        printf '0'
        return
    }
    grep -c '^processor' "$f" || true
}

hw_cpu_has_flag() {
    local flags
    flags=$(_hw_cpuinfo_field flags)
    [[ " $flags " == *" $1 "* ]]
}

hw_cpufreq_driver() {
    local v
    v=$(read_sys /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null) || v=''
    printf '%s' "${v:-none}"
}

# Prints: intel_pstate | cpufreq_boost | none
hw_turbo_interface() {
    if [[ -e $(sys_path /sys/devices/system/cpu/intel_pstate/no_turbo) ]]; then
        printf 'intel_pstate'
    elif [[ -e $(sys_path /sys/devices/system/cpu/cpufreq/boost) ]]; then
        printf 'cpufreq_boost'
    else
        printf 'none'
    fi
}

# Current turbo state: enabled | disabled | unknown
hw_turbo_state() {
    local v
    case $(hw_turbo_interface) in
        intel_pstate)
            v=$(read_sys /sys/devices/system/cpu/intel_pstate/no_turbo 2>/dev/null) || v=''
            [[ $v == 1 ]] && printf 'disabled' && return
            [[ $v == 0 ]] && printf 'enabled' && return
            ;;
        cpufreq_boost)
            v=$(read_sys /sys/devices/system/cpu/cpufreq/boost 2>/dev/null) || v=''
            [[ $v == 1 ]] && printf 'enabled' && return
            [[ $v == 0 ]] && printf 'disabled' && return
            ;;
    esac
    printf 'unknown'
}

hw_has_epp() {
    [[ -e $(sys_path /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference) ]]
}

hw_available_governors() {
    read_sys /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors 2>/dev/null || true
}

# RAPL domains: "<dir-name> <domain-name>" per line (e.g. "intel-rapl:0 package-0").
hw_rapl_domains() {
    local d name base
    base=$(sys_path /sys/class/powercap)
    [[ -d $base ]] || return 0
    for d in "$base"/intel-rapl:* "$base"/intel-rapl-mmio:*; do
        [[ -e $d/energy_uj ]] || continue
        name=$(read_file "$d/name" 2>/dev/null) || name=unknown
        printf '%s %s\n' "$(basename "$d")" "$name"
    done
    return 0 # list functions succeed when the list is empty
}

# Resolve the attribute directory and name of a hwmon device. The legacy
# hwmon API (used by applesmc) keeps attributes under hwmonN/device/.
# Prints "<attrdir> <name>".
_hw_hwmon_resolve() {
    local h=$1 name='' attrdir=$1
    if [[ -r $h/name ]]; then
        name=$(read_file "$h/name")
    elif [[ -r $h/device/name ]]; then
        name=$(read_file "$h/device/name")
    fi
    if ! compgen -G "$h/temp*_input" >/dev/null && ! compgen -G "$h/fan*_input" >/dev/null; then
        if compgen -G "$h/device/temp*_input" >/dev/null || compgen -G "$h/device/fan*_input" >/dev/null; then
            attrdir=$h/device
        fi
    fi
    printf '%s %s' "$attrdir" "${name:-unknown}"
}

# List hwmon chips: "<attrdir> <name>"
hw_hwmon_list() {
    local h
    for h in "$(sys_path /sys/class/hwmon)"/hwmon*; do
        [[ -d $h ]] || continue
        _hw_hwmon_resolve "$h"
        printf '\n'
    done
    return 0 # list functions succeed when the list is empty
}

hw_hwmon_names() {
    hw_hwmon_list | awk '{print $2}' | sort -u | tr '\n' ' '
}

hw_applesmc_dir() {
    local d
    d=$(sys_path /sys/devices/platform/applesmc.768)
    if [[ -d $d ]]; then printf '%s' "$d"; fi
    return 0 # empty output = no applesmc
}

hw_has_applesmc() { [[ -n $(hw_applesmc_dir) ]]; }

# Apple SMC fans: "<index> <min> <max> <label>" per fan.
hw_applesmc_fans() {
    local d i min max label
    d=$(hw_applesmc_dir) || return 0
    [[ -n $d ]] || return 0
    for ((i = 1; i <= 8; i++)); do
        [[ -e $d/fan${i}_input ]] || continue
        min=$(read_file "$d/fan${i}_min" 2>/dev/null) || min=0
        max=$(read_file "$d/fan${i}_max" 2>/dev/null) || max=0
        label=$(read_file "$d/fan${i}_label" 2>/dev/null) || label="fan$i"
        label=$(trim "$label")
        printf '%s %s %s %s\n' "$i" "$min" "$max" "${label// /_}"
    done
    return 0 # list functions succeed when the list is empty
}

# Battery supplies (names), e.g. "BAT0"
hw_batteries() {
    local p t
    for p in "$(sys_path /sys/class/power_supply)"/*; do
        [[ -d $p ]] || continue
        t=$(read_file "$p/type" 2>/dev/null) || continue
        [[ $t == Battery ]] || continue
        # Skip peripheral batteries (mice, keyboards) that report scope=Device.
        [[ $(read_file "$p/scope" 2>/dev/null) == Device ]] && continue
        basename "$p"
    done
    return 0 # list functions succeed when the list is empty
}

# hw_battery_threshold BAT end|start -> path if the kernel exposes it
hw_battery_threshold_path() {
    local bat=$1 which=$2 f
    f=$(sys_path "/sys/class/power_supply/$bat/charge_control_${which}_threshold")
    [[ -e $f ]] && printf '%s' "/sys/class/power_supply/$bat/charge_control_${which}_threshold"
    return 0
}

# AC adapter state: 1 online, 0 offline, unknown
hw_ac_online() {
    local p t v any=0
    for p in "$(sys_path /sys/class/power_supply)"/*; do
        [[ -d $p ]] || continue
        t=$(read_file "$p/type" 2>/dev/null) || continue
        [[ $t == Mains ]] || continue
        any=1
        v=$(read_file "$p/online" 2>/dev/null) || continue
        if [[ $v == 1 ]]; then
            printf '1'
            return
        fi
    done
    if [[ $any == 1 ]]; then printf '0'; else printf 'unknown'; fi
}

# Display controllers: "<slot> <vendor> <device> <class> <boot_vga> <driver> <runtime_status>"
hw_gpus() {
    local d cls ven dev bvga drv rt
    for d in "$(sys_path /sys/bus/pci/devices)"/*; do
        [[ -r $d/class ]] || continue
        cls=$(read_file "$d/class")
        [[ $cls == 0x0300* || $cls == 0x0302* || $cls == 0x0380* ]] || continue
        ven=$(read_file "$d/vendor" 2>/dev/null) || ven='?'
        dev=$(read_file "$d/device" 2>/dev/null) || dev='?'
        bvga=$(read_file "$d/boot_vga" 2>/dev/null) || bvga='?'
        drv='none'
        [[ -L $d/driver ]] && drv=$(basename "$(readlink "$d/driver")")
        rt=$(read_file "$d/power/runtime_status" 2>/dev/null) || rt='?'
        printf '%s %s %s %s %s %s %s\n' "$(basename "$d")" "$ven" "$dev" "$cls" "$bvga" "$drv" "$rt"
    done
    return 0 # list functions succeed when the list is empty
}

hw_gpu_vendor_name() {
    case $1 in
        0x8086) printf 'intel' ;;
        0x1002) printf 'amd' ;;
        0x10de) printf 'nvidia' ;;
        *) printf 'other' ;;
    esac
}

# Network controllers: "<slot> <vendor> <device> <class>"
hw_net_controllers() {
    local d cls
    for d in "$(sys_path /sys/bus/pci/devices)"/*; do
        [[ -r $d/class ]] || continue
        cls=$(read_file "$d/class")
        [[ $cls == 0x0200* || $cls == 0x0280* ]] || continue
        printf '%s %s %s %s\n' "$(basename "$d")" "$(read_file "$d/vendor")" "$(read_file "$d/device")" "$cls"
    done
    return 0 # list functions succeed when the list is empty
}

hw_vgaswitcheroo_path() { sys_path /sys/kernel/debug/vgaswitcheroo/switch; }

hw_vgaswitcheroo_available() { [[ -r $(hw_vgaswitcheroo_path) ]]; }

# External display connectors currently connected (DRM). Prints connector names.
hw_external_displays_connected() {
    local c st name
    for c in "$(sys_path /sys/class/drm)"/card*-*; do
        [[ -r $c/status ]] || continue
        name=$(basename "$c")
        case $name in
            *-eDP-* | *-LVDS-* | *-DSI-*) continue ;;
        esac
        st=$(read_file "$c/status" 2>/dev/null) || continue
        [[ $st == connected ]] && printf '%s\n' "$name"
    done
    return 0 # list functions succeed when the list is empty
}

hw_lockdown() {
    local v
    v=$(read_sys /sys/kernel/security/lockdown 2>/dev/null) || {
        printf 'unknown'
        return
    }
    if [[ $v =~ \[([a-z]+)\] ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        printf 'unknown'
    fi
}

# Virtualisation: systemd-detect-virt when available on the live system, else DMI hints.
hw_virt() {
    local v vendor product
    if [[ -z $DSI_SYSFS_ROOT ]] && have_cmd systemd-detect-virt; then
        v=$(systemd-detect-virt 2>/dev/null) || v=none
        printf '%s' "$v"
        return
    fi
    vendor=$(hw_dmi sys_vendor)
    product=$(hw_dmi product_name)
    case "$vendor $product" in
        *QEMU* | *KVM*) printf 'kvm' ;;
        *VirtualBox* | *innotek*) printf 'oracle' ;;
        *VMware*) printf 'vmware' ;;
        *Microsoft*Virtual*) printf 'microsoft' ;;
        *) printf 'none' ;;
    esac
}

# Key=value summary used by `dsi detect` and profile selection.
hw_summary() {
    local fans gpus bats rapl
    printf 'sys_vendor=%s\n' "$(hw_dmi sys_vendor)"
    printf 'product_name=%s\n' "$(hw_dmi product_name)"
    printf 'product_version=%s\n' "$(hw_dmi product_version)"
    printf 'board_name=%s\n' "$(hw_dmi board_name)"
    printf 'bios_version=%s\n' "$(hw_dmi bios_version)"
    printf 'chassis_type=%s\n' "$(hw_dmi chassis_type)"
    printf 'firmware=%s\n' "$(hw_firmware_mode)"
    printf 'virtualization=%s\n' "$(hw_virt)"
    printf 'cpu_vendor=%s\n' "$(hw_cpu_vendor)"
    printf 'cpu_model=%s\n' "$(hw_cpu_model)"
    printf 'cpu_count=%s\n' "$(hw_cpu_count)"
    printf 'cpufreq_driver=%s\n' "$(hw_cpufreq_driver)"
    printf 'turbo_interface=%s\n' "$(hw_turbo_interface)"
    printf 'turbo_state=%s\n' "$(hw_turbo_state)"
    printf 'epp=%s\n' "$(hw_has_epp && echo yes || echo no)"
    rapl=$(hw_rapl_domains | awk '{print $2}' | tr '\n' ' ')
    printf 'rapl_domains=%s\n' "$(trim "$rapl")"
    printf 'hwmon=%s\n' "$(trim "$(hw_hwmon_names)")"
    printf 'applesmc=%s\n' "$(hw_has_applesmc && echo yes || echo no)"
    fans=$(hw_applesmc_fans | awk '{printf "fan%s:%s-%s ", $1, $2, $3}')
    printf 'applesmc_fans=%s\n' "$(trim "$fans")"
    bats=$(hw_batteries | tr '\n' ' ')
    printf 'batteries=%s\n' "$(trim "$bats")"
    local b thr=''
    for b in $bats; do
        [[ -n $(hw_battery_threshold_path "$b" end) ]] && thr+="$b:end "
        [[ -n $(hw_battery_threshold_path "$b" start) ]] && thr+="$b:start "
    done
    printf 'battery_thresholds=%s\n' "$(trim "$thr")"
    printf 'ac_online=%s\n' "$(hw_ac_online)"
    gpus=$(hw_gpus | while read -r _ ven _ _ bvga drv rt; do
        printf '%s(driver=%s,boot_vga=%s,pm=%s) ' "$(hw_gpu_vendor_name "$ven")" "$drv" "$bvga" "$rt"
    done)
    printf 'gpus=%s\n' "$(trim "$gpus")"
    printf 'vgaswitcheroo=%s\n' "$(hw_vgaswitcheroo_available && echo yes || echo no)"
    printf 'lockdown=%s\n' "$(hw_lockdown)"
}

# JSON rendering of hw_summary (values are strings).
hw_summary_json() {
    local first=1 k v
    printf '{'
    while IFS='=' read -r k v; do
        v=${v//\\/\\\\}
        v=${v//\"/\\\"}
        if [[ $first == 1 ]]; then first=0; else printf ','; fi
        printf '"%s":"%s"' "$k" "$v"
    done < <(hw_summary)
    printf '}\n'
}
