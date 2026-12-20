# shellcheck shell=bash
# shellcheck disable=SC2034  # globals are consumed by bin/dsi and installer scripts
# Configuration loading shared by bin/dsi and the installer tools.
# Layers: schema defaults < profile.conf < config file < --set overrides.
#
# Inputs (set by the caller before load_configuration):
#   OPT_CONFIG            explicit config file ('' = /etc/dsi/dsi.conf if present)
#   OPT_NO_SYSTEM_CONFIG  1 = never read /etc/dsi/dsi.conf implicitly (installer)
#   OPT_SETS              array of KEY=VALUE overrides
#   OPT_PROFILE           profile override ('' = from config / auto-detect)
#   OPT_KEEP_GOING        1 = force DSI_KEEP_GOING=true
: "${OPT_CONFIG:=}"
: "${OPT_NO_SYSTEM_CONFIG:=0}"
: "${OPT_PROFILE:=}"
: "${OPT_KEEP_GOING:=0}"
if ! declare -p OPT_SETS >/dev/null 2>&1; then OPT_SETS=(); fi

load_configuration() {
    local strict=${1:-1}
    config_load_schema "$DSI_HOME/configuration/schema.conf"

    DSI_CONFIG_FILE=$OPT_CONFIG
    if [[ -z $DSI_CONFIG_FILE && ${OPT_NO_SYSTEM_CONFIG:-0} != 1 && -f $DSI_ETC_DIR/dsi.conf ]]; then
        DSI_CONFIG_FILE=$DSI_ETC_DIR/dsi.conf
    fi

    # Pass 1: find the configured profile.
    config_init_defaults
    [[ -n $DSI_CONFIG_FILE ]] && config_parse_file "$DSI_CONFIG_FILE" "$DSI_CONFIG_FILE"
    local kv
    for kv in "${OPT_SETS[@]}"; do config_set_override "$kv" || true; done
    [[ -n $OPT_PROFILE ]] && config_set_override "DSI_PROFILE=$OPT_PROFILE"
    if ((${#DSI_CFG_ERRORS[@]} > 0)); then
        config_print_errors
        die "configuration has errors"
    fi
    validate_type profile "${DSI_CFG[DSI_PROFILE]}" || die "DSI_PROFILE: $VALIDATE_ERR"
    # profile_resolve dies on an unknown profile, but only inside $(...), so
    # the failure is handled here: strict callers stop; non-strict callers
    # (validate, status, rollback, remove) get an error recorded below and
    # continue with the fallback profile so recovery commands keep working.
    local profile_err=''
    if ! DSI_PROFILE_RESOLVED=$(profile_resolve "${DSI_CFG[DSI_PROFILE]}") || [[ -z $DSI_PROFILE_RESOLVED ]]; then
        [[ $strict == 1 ]] && exit 1
        profile_err="DSI_PROFILE='${DSI_CFG[DSI_PROFILE]}': unknown profile"
        DSI_PROFILE_RESOLVED=$DSI_PROFILE_FALLBACK
        log_warn "continuing with the $DSI_PROFILE_FALLBACK profile"
    fi

    # Pass 2: defaults < profile < config file < --set.
    config_init_defaults
    local pconf
    pconf="$(profile_dir "$DSI_PROFILE_RESOLVED")/profile.conf"
    [[ -f $pconf ]] && config_parse_file "$pconf" "profile:$DSI_PROFILE_RESOLVED"
    [[ -n $DSI_CONFIG_FILE ]] && config_parse_file "$DSI_CONFIG_FILE" "$DSI_CONFIG_FILE"
    for kv in "${OPT_SETS[@]}"; do config_set_override "$kv" || true; done
    [[ -n $OPT_PROFILE ]] && config_set_override "DSI_PROFILE=$OPT_PROFILE"
    ((OPT_KEEP_GOING == 1)) && DSI_CFG[DSI_KEEP_GOING]=true

    local valid=0
    config_validate || valid=1
    if [[ -n $profile_err ]]; then
        DSI_CFG_ERRORS+=("$profile_err")
        valid=1
    fi
    if ((valid != 0)); then
        config_print_errors
        if [[ $strict == 1 ]]; then
            die "configuration is invalid (${#DSI_CFG_ERRORS[@]} error(s))"
        fi
        return 1
    fi
    return 0
}
