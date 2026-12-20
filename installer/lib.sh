# shellcheck shell=bash
# shellcheck disable=SC2034  # globals are used by the installer scripts that source this file
# Shared code for the installer tools. Runs on the operator's workstation or
# a build host, never inside the Debian installer.

DSI_HOME=${DSI_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
# The installer tools never touch the build host's /etc/dsi or hardware.
DSI_ROOT=''
DSI_DRY_RUN=0
# shellcheck source=../lib/common.sh
source "$DSI_HOME/lib/common.sh"
# shellcheck source=../lib/validate.sh
source "$DSI_HOME/lib/validate.sh"
# shellcheck source=../lib/config.sh
source "$DSI_HOME/lib/config.sh"
# shellcheck source=../lib/hardware.sh
source "$DSI_HOME/lib/hardware.sh"
# shellcheck source=../lib/profile.sh
source "$DSI_HOME/lib/profile.sh"
# shellcheck source=../lib/load.sh
source "$DSI_HOME/lib/load.sh"

INSTALL_MODES="interactive vm-test-destructive"
# Disk serial the VM test harness gives its disposable disk. The installer
# guard refuses to partition any disk without it. virtio-blk carries at most
# 20 bytes of serial (VIRTIO_BLK_ID_BYTES) and silently truncates longer ones,
# so this must stay at 20 characters or fewer (checked by the ISO tests and
# by tests/virtual-machine/run-vm-tests.sh).
DSI_VM_DISK_SERIAL=DSI-DISPOSABLE-TEST

# Load the layered configuration for an installation. Profile auto-detection
# is meaningless on a build host, so a profile must be given (config file,
# --profile or DSI_PROFILE) or "generic-x86_64" is used.
installer_load_config() {
    OPT_NO_SYSTEM_CONFIG=1
    if [[ -z $OPT_PROFILE ]]; then
        local p=''
        if [[ -n $OPT_CONFIG ]]; then
            p=$(sed -n 's/^DSI_PROFILE=["'\'']\{0,1\}\([a-z0-9-]*\)["'\'']\{0,1\}$/\1/p' "$OPT_CONFIG" | tail -n1)
        fi
        local kv
        for kv in "${OPT_SETS[@]}"; do [[ $kv == DSI_PROFILE=* ]] && p=${kv#DSI_PROFILE=}; done
        if [[ -z $p || $p == auto ]]; then
            log_warn "no profile selected for the installation; using generic-x86_64 (set DSI_PROFILE or --profile)"
            OPT_PROFILE=generic-x86_64
        fi
    fi
    DSI_SYSFS_ROOT=/nonexistent-build-host
    load_configuration 1
    local hn user
    hn=$(cfg BASE_HOSTNAME)
    user=$(cfg BASE_ADMIN_USER)
    [[ -n $hn ]] || die "BASE_HOSTNAME must be set for an installation"
    [[ -n $user ]] || die "BASE_ADMIN_USER must be set for an installation (the installer creates this user)"
}

# Validate an authorized_keys file and print only the valid key lines (the
# exact lines the base module manages, so first boot finds them unchanged).
installer_read_pubkeys() {
    local file=$1
    (
        # shellcheck source=../modules/base/module.sh
        source "$DSI_HOME/modules/base/module.sh"
        base_read_pubkeys "$file"
    )
}

# Write the configuration installed as /etc/dsi/dsi.conf: the operator's file
# (minus keys set below and the password hash) + --set overrides + generated keys.
installer_render_installed_config() {
    local keys_present=$1 line key
    local -A drop=([INSTALL_USER_PASSWORD_HASH]=1 [BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE]=1 [DSI_PROFILE]=1)
    for line in "${OPT_SETS[@]}"; do drop[${line%%=*}]=1; done
    printf '# /etc/dsi/dsi.conf — written by the DSI installer (%s).\n' "$DSI_VERSION"
    printf '# Re-apply after editing: sudo dsi apply\n'
    if [[ -n $OPT_CONFIG ]]; then
        while IFS= read -r line || [[ -n $line ]]; do
            if [[ $line =~ ^[[:space:]]*([A-Z][A-Z0-9_]*)= ]]; then
                key=${BASH_REMATCH[1]}
                [[ -n ${drop[$key]:-} ]] && continue
            fi
            printf '%s\n' "$line"
        done <"$OPT_CONFIG"
    fi
    printf '\n# --- added by the installer ---\n'
    printf 'DSI_PROFILE=%s\n' "$DSI_PROFILE_RESOLVED"
    for line in "${OPT_SETS[@]}"; do
        [[ $line == INSTALL_USER_PASSWORD_HASH=* || $line == DSI_PROFILE=* ]] && continue
        key=${line%%=*}
        printf '%s="%s"\n' "$key" "${line#*=}"
    done
    if [[ $keys_present == 1 ]]; then
        printf 'BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE=/etc/dsi/admin_authorized_keys\n'
    fi
}
