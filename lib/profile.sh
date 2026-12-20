# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Hardware profile discovery and selection.
#
# profiles/<name>/profile.meta  — PROFILE_* metadata and DMI match rules
# profiles/<name>/profile.conf  — configuration overlay (schema keys only)

DSI_PROFILE_FALLBACK=generic-x86_64

profile_dir() { printf '%s/profiles/%s' "$DSI_HOME" "$1"; }

profile_list() {
    local d
    for d in "$DSI_HOME"/profiles/*/; do
        [[ -f $d/profile.meta ]] && basename "$d"
    done
    return 0 # list functions succeed when the list is empty
}

profile_exists() {
    [[ $1 =~ ^[a-z0-9][a-z0-9_-]{0,63}$ && -f $(profile_dir "$1")/profile.meta ]]
}

# profile_meta PROFILE KEY -> value
profile_meta() {
    local profile=$1 want=$2 line rc file
    file="$(profile_dir "$profile")/profile.meta"
    [[ -r $file ]] || return 1
    while IFS= read -r line || [[ -n $line ]]; do
        rc=0
        config_parse_line "$line" || rc=$?
        ((rc == 0)) || continue
        if [[ $_CFG_KEY == "$want" ]]; then
            printf '%s' "$_CFG_VAL"
            return 0
        fi
    done <"$file"
    return 1
}

# Match "value" against ';'-separated glob patterns.
_profile_glob_match() {
    local value=$1 patterns=$2 p
    local IFS=';'
    for p in $patterns; do
        p=$(trim "$p")
        [[ -z $p ]] && continue
        # shellcheck disable=SC2053  # glob match intended
        [[ $value == $p ]] && return 0
    done
    return 1
}

# Print the best matching profile for the detected hardware.
profile_detect() {
    local vendor product p vp pp prio best='' best_prio=-1
    vendor=$(hw_dmi sys_vendor)
    product=$(hw_dmi product_name)
    for p in $(profile_list); do
        [[ $p == "$DSI_PROFILE_FALLBACK" ]] && continue
        vp=$(profile_meta "$p" PROFILE_MATCH_SYS_VENDOR) || continue
        pp=$(profile_meta "$p" PROFILE_MATCH_PRODUCT_NAME) || continue
        _profile_glob_match "$vendor" "$vp" || continue
        _profile_glob_match "$product" "$pp" || continue
        prio=$(profile_meta "$p" PROFILE_PRIORITY) || prio=50
        [[ $prio =~ ^[0-9]+$ ]] || prio=50
        if ((prio > best_prio)); then
            best=$p
            best_prio=$prio
        fi
    done
    printf '%s' "${best:-$DSI_PROFILE_FALLBACK}"
}

# profile_resolve CONFIGURED -> profile name (auto => detect). Dies on unknown profile.
profile_resolve() {
    local want=$1
    if [[ $want == auto || -z $want ]]; then
        profile_detect
        return 0
    fi
    profile_exists "$want" || die "unknown profile '$want' (available: $(profile_list | tr '\n' ' '))"
    printf '%s' "$want"
}
