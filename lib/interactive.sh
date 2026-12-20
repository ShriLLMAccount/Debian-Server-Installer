# shellcheck shell=bash
# Interactive configuration wizard (`dsi configure`).
# Every answer is validated with the schema type before it is accepted.

# _ask KEY "Question" DEFAULT  -> sets _ANSWERS[KEY]
_ask() {
    local key=$1 question=$2 def=$3 type ans
    type=${DSI_SCHEMA_TYPE[$key]}
    while true; do
        if [[ -n $def ]]; then
            read -r -p "$question [$def]: " ans || die "input closed"
        else
            read -r -p "$question: " ans || die "input closed"
        fi
        ans=$(trim "${ans:-$def}")
        if validate_type "$type" "$ans"; then
            _ANSWERS[$key]=$ans
            _ANSWER_ORDER+=("$key")
            return 0
        fi
        printf '  invalid: %s\n' "$VALIDATE_ERR" >&2
    done
}

_ask_bool() {
    local key=$1 question=$2 def=$3 ans
    while true; do
        read -r -p "$question [$([[ $def == true ]] && echo Y/n || echo y/N)]: " ans || die "input closed"
        case ${ans:-$def} in
            y | Y | yes | true) ans=true ;;
            n | N | no | false) ans=false ;;
            *)
                printf '  please answer y or n\n' >&2
                continue
                ;;
        esac
        _ANSWERS[$key]=$ans
        _ANSWER_ORDER+=("$key")
        return 0
    done
}

interactive_configure() {
    local out=$1 k
    declare -gA _ANSWERS=()
    declare -ga _ANSWER_ORDER=()
    [[ -t 0 ]] || die "dsi configure needs an interactive terminal"

    config_init_defaults
    if [[ -f $out ]]; then
        log_info "Existing values in $out are offered as defaults."
        config_parse_file "$out" "$out"
    fi
    local detected
    detected=$(profile_detect)
    printf '\nDebian Server Installer — configuration wizard\n'
    printf 'Detected hardware profile: %s\n\n' "$detected"

    local cur_profile=${DSI_CFG[DSI_PROFILE]}
    [[ $cur_profile == auto ]] && cur_profile=auto
    _ask DSI_PROFILE "Hardware profile (auto or: $(profile_list | tr '\n' ' '))" "$cur_profile"

    local cur_host=${DSI_CFG[BASE_HOSTNAME]}
    [[ -z $cur_host ]] && cur_host=$(hostname -s 2>/dev/null || true)
    _ask BASE_HOSTNAME "Host name" "$cur_host"

    local cur_user=${DSI_CFG[BASE_ADMIN_USER]}
    [[ -z $cur_user ]] && cur_user=${SUDO_USER:-}
    _ask BASE_ADMIN_USER "Administrator user name" "$cur_user"
    _ask BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE "File with SSH public keys to install (empty = none)" \
        "${DSI_CFG[BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE]}"
    _ask BASE_TIMEZONE "Time zone" "${DSI_CFG[BASE_TIMEZONE]}"

    _ask SSH_PASSWORD_AUTH "SSH password login (auto = off once a key is installed; yes; no)" \
        "${DSI_CFG[SSH_PASSWORD_AUTH]}"
    _ask_bool FIREWALL_ENABLE "Enable the nftables firewall" "${DSI_CFG[FIREWALL_ENABLE]}"
    if [[ ${_ANSWERS[FIREWALL_ENABLE]} == true ]]; then
        _ask FIREWALL_SSH_SOURCES "Networks allowed to reach SSH (CIDRs separated by spaces, or any)" \
            "${DSI_CFG[FIREWALL_SSH_SOURCES]}"
    fi
    _ask_bool TAILSCALE_ENABLE "Install Tailscale (you join the tailnet manually later)" \
        "${DSI_CFG[TAILSCALE_ENABLE]}"
    _ask_bool CONTAINERS_ENABLE "Install Docker Engine and Compose" "${DSI_CFG[CONTAINERS_ENABLE]}"
    _ask_bool HEADLESS_DISABLE_SLEEP "Disable suspend/hibernate (headless server)" \
        "${DSI_CFG[HEADLESS_DISABLE_SLEEP]}"
    _ask HEADLESS_LID_SWITCH "Lid close action (ignore, lock, poweroff, keep)" "${DSI_CFG[HEADLESS_LID_SWITCH]}"
    _ask POWER_TURBO "CPU turbo boost (keep, enabled, disabled)" "${DSI_CFG[POWER_TURBO]}"

    local bat
    bat=$(hw_batteries | head -n1)
    if [[ -n $bat ]]; then
        if [[ -n $(hw_battery_threshold_path "$bat" end) ]]; then
            printf 'Battery %s supports a kernel charge limit.\n' "$bat"
        elif hw_has_applesmc; then
            printf 'Apple SMC detected: charge limiting needs direct SMC writes (opt-in).\n'
        else
            printf 'No supported battery charge-limit interface detected; the setting will be skipped.\n'
        fi
        _ask BATTERY_CHARGE_STOP "Stop charging at percent (100 = no limit)" "${DSI_CFG[BATTERY_CHARGE_STOP]}"
        if hw_has_applesmc; then
            _ask_bool BATTERY_APPLE_SMC_ENABLE "Allow direct Apple SMC writes for the charge limit" \
                "${DSI_CFG[BATTERY_APPLE_SMC_ENABLE]}"
        fi
    fi

    printf '\nConfiguration to write to %s:\n\n' "$out"
    for k in "${_ANSWER_ORDER[@]}"; do
        printf '  %s=%s\n' "$k" "${_ANSWERS[$k]}"
    done
    printf '\n'
    if is_dry_run; then
        log_info "dry-run: not writing $out"
        return 0
    fi
    confirm "Write this configuration?" || die "aborted; nothing written"

    local tmp
    tmp=$(mktemp "$(dsi_tmpdir)/conf.XXXXXX")
    {
        printf '# DSI configuration written by dsi configure on %s\n' "$(date -u +%F)"
        printf '# Keys and types: configuration/schema.conf. Validate with: dsi validate\n'
        for k in "${!DSI_CFG_SRC[@]}"; do
            # Keep keys from an existing file that the wizard did not ask about.
            if [[ ${DSI_CFG_SRC[$k]} == "$out" && -z ${_ANSWERS[$k]+x} ]]; then
                printf '%s="%s"\n' "$k" "${DSI_CFG[$k]}"
            fi
        done
        for k in "${_ANSWER_ORDER[@]}"; do
            printf '%s="%s"\n' "$k" "${_ANSWERS[$k]}"
        done
    } >"$tmp"
    mkdir -p "$(dirname "$out")"
    install -m 0600 "$tmp" "$out"
    log_ok "wrote $out — review it, then run: dsi plan"
}
