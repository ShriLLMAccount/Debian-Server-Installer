# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Configuration loading and validation (ADR-005).
#
# Files are PARSED line by line and never sourced or evaluated.
# Layering (later wins): schema defaults < profile.conf < config file < --set.

declare -gA DSI_SCHEMA_TYPE=()
declare -gA DSI_SCHEMA_DEFAULT=()
declare -gA DSI_SCHEMA_DESC=()
declare -ga DSI_SCHEMA_KEYS=()
declare -gA DSI_CFG=()
declare -gA DSI_CFG_SRC=()
declare -ga DSI_CFG_ERRORS=()

# config_load_schema FILE
config_load_schema() {
    local file=$1 line key type def desc n=0
    [[ -r $file ]] || die "cannot read configuration schema: $file"
    DSI_SCHEMA_KEYS=()
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        [[ -z ${line//[[:space:]]/} || $line == \#* ]] && continue
        IFS='|' read -r key type def desc <<<"$line"
        if [[ ! $key =~ ^[A-Z][A-Z0-9_]*$ || -z $type ]]; then
            die "schema $file:$n: malformed line"
        fi
        DSI_SCHEMA_KEYS+=("$key")
        DSI_SCHEMA_TYPE[$key]=$type
        DSI_SCHEMA_DEFAULT[$key]=$def
        DSI_SCHEMA_DESC[$key]=$desc
    done <"$file"
    ((${#DSI_SCHEMA_KEYS[@]} > 0)) || die "schema $file is empty"
}

# Initialise DSI_CFG with schema defaults.
config_init_defaults() {
    local k
    DSI_CFG=()
    DSI_CFG_SRC=()
    DSI_CFG_ERRORS=()
    for k in "${DSI_SCHEMA_KEYS[@]}"; do
        DSI_CFG[$k]=${DSI_SCHEMA_DEFAULT[$k]}
        DSI_CFG_SRC[$k]=default
    done
}

# config_parse_line LINE -> sets _CFG_KEY/_CFG_VAL or returns 1 with VALIDATE_ERR
# Returns 2 for blank/comment lines.
config_parse_line() {
    local line=$1 key val
    _CFG_KEY='' _CFG_VAL=''
    line=$(trim "$line")
    [[ -z $line || $line == \#* ]] && return 2
    if [[ ! $line =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
        VALIDATE_ERR="expected KEY=VALUE"
        return 1
    fi
    key=${BASH_REMATCH[1]}
    val=${BASH_REMATCH[2]}
    if [[ $val == \"* || $val == \'* ]]; then
        local q=${val:0:1}
        if ((${#val} < 2)) || [[ ${val: -1} != "$q" ]]; then
            VALIDATE_ERR="unterminated quote"
            return 1
        fi
        val=${val:1:${#val}-2}
        if [[ $val == *"$q"* ]]; then
            VALIDATE_ERR="embedded quote characters are not supported"
            return 1
        fi
    elif [[ $val =~ [[:space:]#] ]]; then
        VALIDATE_ERR="values containing spaces or '#' must be quoted (inline comments are not supported)"
        return 1
    fi
    if [[ $val =~ [[:cntrl:]] ]]; then
        VALIDATE_ERR="control characters are not allowed"
        return 1
    fi
    _CFG_KEY=$key
    _CFG_VAL=$val
    return 0
}

# config_parse_file FILE LABEL  — merge FILE into DSI_CFG. Errors are collected.
config_parse_file() {
    local file=$1 label=${2:-$1} line n=0 rc
    if [[ ! -r $file ]]; then
        DSI_CFG_ERRORS+=("$label: cannot read file")
        return 1
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        rc=0
        config_parse_line "$line" || rc=$?
        ((rc == 2)) && continue
        if ((rc != 0)); then
            DSI_CFG_ERRORS+=("$label:$n: $VALIDATE_ERR")
            continue
        fi
        if [[ -z ${DSI_SCHEMA_TYPE[$_CFG_KEY]+x} ]]; then
            DSI_CFG_ERRORS+=("$label:$n: unknown key '$_CFG_KEY'")
            continue
        fi
        DSI_CFG[$_CFG_KEY]=$_CFG_VAL
        DSI_CFG_SRC[$_CFG_KEY]=$label
    done <"$file"
    return 0
}

# config_set_override "KEY=VALUE"  (from --set)
# The argument is already one shell word, so the value is taken literally
# (spaces allowed, no quote processing).
config_set_override() {
    local kv=$1
    if [[ ! $kv =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
        DSI_CFG_ERRORS+=("--set $kv: expected KEY=VALUE")
        return 1
    fi
    _CFG_KEY=${BASH_REMATCH[1]}
    _CFG_VAL=${BASH_REMATCH[2]}
    if [[ $_CFG_VAL =~ [[:cntrl:]] ]]; then
        DSI_CFG_ERRORS+=("--set $_CFG_KEY: control characters are not allowed")
        return 1
    fi
    if [[ -z ${DSI_SCHEMA_TYPE[$_CFG_KEY]+x} ]]; then
        DSI_CFG_ERRORS+=("--set: unknown key '$_CFG_KEY'")
        return 1
    fi
    DSI_CFG[$_CFG_KEY]=$_CFG_VAL
    DSI_CFG_SRC[$_CFG_KEY]=--set
}

# Validate every key against its type, then cross-field rules.
config_validate() {
    local k
    for k in "${DSI_SCHEMA_KEYS[@]}"; do
        if ! validate_type "${DSI_SCHEMA_TYPE[$k]}" "${DSI_CFG[$k]}"; then
            DSI_CFG_ERRORS+=("$k='${DSI_CFG[$k]}' (from ${DSI_CFG_SRC[$k]}): $VALIDATE_ERR")
            continue
        fi
        case ${DSI_SCHEMA_TYPE[$k]} in
            int:* | port | portlist | proxy_url)
                DSI_CFG[$k]=$(validate_canonical "${DSI_SCHEMA_TYPE[$k]}" "${DSI_CFG[$k]}")
                ;;
        esac
    done
    config_validate_cross
    ((${#DSI_CFG_ERRORS[@]} == 0))
}

_cfg_num() { printf '%d' "$((10#${DSI_CFG[$1]}))"; }

config_validate_cross() {
    # Only run numeric cross checks when the individual values are valid.
    local lo hi mx
    if validate_type 'int:30:90' "${DSI_CFG[COOLING_MBPFAN_LOW_TEMP]}" &&
        validate_type 'int:35:95' "${DSI_CFG[COOLING_MBPFAN_HIGH_TEMP]}" &&
        validate_type 'int:40:100' "${DSI_CFG[COOLING_MBPFAN_MAX_TEMP]}"; then
        lo=$(_cfg_num COOLING_MBPFAN_LOW_TEMP)
        hi=$(_cfg_num COOLING_MBPFAN_HIGH_TEMP)
        mx=$(_cfg_num COOLING_MBPFAN_MAX_TEMP)
        if ! ((lo < hi && hi < mx)); then
            DSI_CFG_ERRORS+=("COOLING_MBPFAN_*_TEMP: require LOW_TEMP < HIGH_TEMP < MAX_TEMP (got $lo/$hi/$mx)")
        fi
    fi
    local f mn mxs
    for f in 1 2; do
        mn=${DSI_CFG[COOLING_MBPFAN_MIN_FAN${f}_SPEED]}
        mxs=${DSI_CFG[COOLING_MBPFAN_MAX_FAN${f}_SPEED]}
        if [[ $mn =~ ^[0-9]+$ && $mxs =~ ^[0-9]+$ ]] && ((10#$mn > 0 && 10#$mxs > 0 && 10#$mn >= 10#$mxs)); then
            DSI_CFG_ERRORS+=("COOLING_MBPFAN_MIN_FAN${f}_SPEED must be lower than COOLING_MBPFAN_MAX_FAN${f}_SPEED")
        fi
    done
    local start=${DSI_CFG[BATTERY_CHARGE_START]} stop=${DSI_CFG[BATTERY_CHARGE_STOP]}
    if [[ $start =~ ^[0-9]+$ && $stop =~ ^[0-9]+$ ]] && ((10#$start > 0 && 10#$start >= 10#$stop)); then
        DSI_CFG_ERRORS+=("BATTERY_CHARGE_START ($start) must be lower than BATTERY_CHARGE_STOP ($stop)")
    fi
    local allow=${DSI_CFG[SSH_ALLOW_USERS]} admin=${DSI_CFG[BASE_ADMIN_USER]}
    if [[ -n $allow && " $allow " != *" $admin "* ]]; then
        DSI_CFG_ERRORS+=("SSH_ALLOW_USERS must include BASE_ADMIN_USER ($admin) to avoid locking the administrator out")
    fi
    # BATTERY_METHOD=apple-smc without BATTERY_APPLE_SMC_ENABLE=true is valid:
    # the battery module reports the missing opt-in and skips (ADR-008).
    return 0
}

# cfg KEY -> value (dies on unknown key: programming error)
cfg() {
    if [[ -z ${DSI_CFG[$1]+x} ]]; then
        die "internal error: unknown configuration key '$1'"
    fi
    printf '%s' "${DSI_CFG[$1]}"
}

cfg_true() { [[ $(cfg "$1") == true ]]; }

# Print the effective configuration (optionally with sources). Secrets are masked.
config_dump() {
    local with_src=${1:-0} k v
    for k in "${DSI_SCHEMA_KEYS[@]}"; do
        v=${DSI_CFG[$k]}
        if [[ $k == INSTALL_USER_PASSWORD_HASH && -n $v ]]; then
            v='<redacted>'
        fi
        if [[ $with_src == 1 ]]; then
            printf '%s=%s\t# %s\n' "$k" "$v" "${DSI_CFG_SRC[$k]}"
        else
            if [[ $v =~ [[:space:]] || -z $v ]]; then
                printf '%s="%s"\n' "$k" "$v"
            else
                printf '%s=%s\n' "$k" "$v"
            fi
        fi
    done
}

config_print_errors() {
    local e
    for e in "${DSI_CFG_ERRORS[@]}"; do
        log_error "config: $e"
    done
}
