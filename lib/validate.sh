# shellcheck shell=bash
# shellcheck disable=SC2034  # globals defined here are used by other sourced files
# Input validators. Each returns 0 if valid, 1 otherwise, and sets
# VALIDATE_ERR to a human-readable reason on failure. Validators never
# execute their input. All regular expressions assume LC_ALL=C.

VALIDATE_ERR=''

_verr() {
    VALIDATE_ERR=$1
    return 1
}

# No control characters (including newline, tab, DEL) anywhere.
v_no_control() {
    local s=$1
    if [[ $s =~ [[:cntrl:]] ]]; then
        _verr "contains control characters"
        return 1
    fi
    return 0
}

v_bool() {
    [[ $1 == true || $1 == false ]] || _verr "must be 'true' or 'false'"
}

# v_int VALUE MIN MAX
v_int() {
    local v=$1 min=$2 max=$3
    [[ $v =~ ^-?[0-9]{1,9}$ ]] || {
        _verr "must be an integer"
        return 1
    }
    # Strip leading zeros safely for arithmetic (10#).
    local n=$((10#${v#-}))
    [[ $v == -* ]] && n=$((-n))
    ((n >= min && n <= max)) || _verr "must be between $min and $max"
}

# v_enum VALUE "a,b,c"
v_enum() {
    local v=$1 allowed=$2 a
    local IFS=','
    for a in $allowed; do
        [[ $v == "$a" ]] && return 0
    done
    _verr "must be one of: ${allowed//,/, }"
}

# RFC 1123 single label, lower case.
v_hostname() {
    local v=$1
    [[ $v =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
        _verr "must be 1-63 chars of a-z, 0-9 and '-', not starting/ending with '-'"
}

# DNS domain (may be empty).
v_domain() {
    local v=$1 label
    [[ -z $v ]] && return 0
    ((${#v} <= 253)) || {
        _verr "longer than 253 characters"
        return 1
    }
    [[ $v =~ ^[a-z0-9.-]+$ ]] || {
        _verr "may contain only a-z, 0-9, '-' and '.'"
        return 1
    }
    local IFS='.'
    for label in $v; do
        v_hostname "$label" || {
            _verr "invalid label '$label'"
            return 1
        }
    done
    [[ $v != *..* && $v != .* && $v != *. ]] || _verr "empty label"
}

# Debian-compatible user name that is safe in shell and config contexts.
_DSI_RESERVED_USERS=" root daemon bin sys sync games man lp mail news uucp proxy www-data backup list irc gnats nobody _apt messagebus systemd-network systemd-resolve systemd-timesync sshd polkitd tss dnsmasq avahi docker tailscale "
v_username() {
    local v=$1
    [[ $v =~ ^[a-z][a-z0-9_-]{0,31}$ ]] || {
        _verr "must start with a-z and contain only a-z, 0-9, '_' or '-' (max 32)"
        return 1
    }
    [[ $_DSI_RESERVED_USERS != *" $v "* ]] || _verr "'$v' is a reserved system account name"
}

v_port() { v_int "$1" 1 65535; }

# Space-separated user names (may be empty).
v_userlist() {
    local v=$1 u
    for u in $v; do
        [[ $u =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || {
            _verr "invalid user name '$u'"
            return 1
        }
    done
    return 0
}

# Space-separated ports or port ranges (a-b), may be empty.
v_portlist() {
    local v=$1 p lo hi
    for p in $v; do
        if [[ $p =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]]; then
            lo=$((10#${BASH_REMATCH[1]}))
            hi=$((10#${BASH_REMATCH[2]}))
            ((lo >= 1 && hi <= 65535 && lo < hi)) || {
                _verr "invalid port range '$p'"
                return 1
            }
        else
            v_port "$p" || {
                _verr "invalid port '$p'"
                return 1
            }
        fi
    done
    return 0
}

# Absolute path without traversal, whitespace or shell metacharacters.
v_abspath() {
    local v=$1
    [[ $v == /* ]] || {
        _verr "must be an absolute path"
        return 1
    }
    [[ $v =~ ^/[A-Za-z0-9._/+@:-]*$ ]] || {
        _verr "contains unsupported characters"
        return 1
    }
    [[ /$v/ != */../* && /$v/ != */./* ]] || {
        _verr "must not contain '.' or '..' components"
        return 1
    }
    return 0
}

v_abspath_or_empty() {
    [[ -z $1 ]] && return 0
    v_abspath "$1"
}

# Whole-disk device path (never a partition) or "auto".
v_disk() {
    local v=$1
    [[ $v == auto ]] && return 0
    if [[ $v =~ ^/dev/(sd[a-z]{1,2}|vd[a-z]{1,2}|xvd[a-z]{1,2}|hd[a-z])$ ]] ||
        [[ $v =~ ^/dev/nvme[0-9]{1,2}n[0-9]{1,2}$ ]] ||
        [[ $v =~ ^/dev/mmcblk[0-9]{1,2}$ ]] ||
        [[ $v =~ ^/dev/disk/by-(id|path)/[A-Za-z0-9._:+-]{1,200}$ ]]; then
        if [[ $v =~ ^/dev/disk/by-(id|path)/.*-part[0-9]+$ ]]; then
            _verr "must be a whole disk, not a partition"
            return 1
        fi
        return 0
    fi
    _verr "must be 'auto' or a whole-disk path such as /dev/sda, /dev/nvme0n1, /dev/disk/by-id/..."
}

# Dotted-quad IPv4. Octets with leading zeros are refused: inet_aton reads
# them as octal, inet_pton rejects them.
_v_ipv4() {
    local ip=$1 o
    [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    local IFS='.'
    for o in $ip; do
        [[ $o == 0 || $o != 0* ]] || return 1
        ((10#$o <= 255)) || return 1
    done
    return 0
}

# IPv6 in standard notation: eight groups of 1-4 hex digits, or fewer with
# exactly one "::". Zone indexes and embedded IPv4 are not accepted.
_v_ipv6() {
    local ip=$1 part g n=0
    local -a groups
    [[ $ip =~ ^[0-9A-Fa-f:]{2,39}$ ]] || return 1
    if [[ $ip == *::* ]]; then
        [[ ${ip#*::} != *::* ]] || return 1
        for part in "${ip%%::*}" "${ip#*::}"; do
            [[ -n $part ]] || continue
            [[ $part != :* && $part != *: ]] || return 1
            IFS=: read -ra groups <<<"$part"
            for g in "${groups[@]}"; do
                [[ $g =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
                n=$((n + 1))
            done
        done
        ((n <= 7))
    else
        [[ $ip != :* && $ip != *: ]] || return 1
        IFS=: read -ra groups <<<"$ip"
        ((${#groups[@]} == 8)) || return 1
        for g in "${groups[@]}"; do
            [[ $g =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        done
    fi
}

# Single IPv4/IPv6 address or CIDR.
v_cidr() {
    local v=$1 addr pfx
    if [[ $v == */* ]]; then
        addr=${v%/*}
        pfx=${v#*/}
        [[ $pfx =~ ^(0|[1-9][0-9]{0,2})$ ]] || {
            _verr "invalid prefix length in '$v'"
            return 1
        }
    else
        addr=$v
        pfx=''
    fi
    if _v_ipv4 "$addr"; then
        [[ -z $pfx ]] || ((10#$pfx <= 32)) || {
            _verr "IPv4 prefix must be <= 32 in '$v'"
            return 1
        }
        return 0
    fi
    if _v_ipv6 "$addr"; then
        [[ -z $pfx ]] || ((10#$pfx <= 128)) || {
            _verr "IPv6 prefix must be <= 128 in '$v'"
            return 1
        }
        return 0
    fi
    _verr "'$v' is not an IPv4/IPv6 address or CIDR"
}

# Space-separated list of CIDRs, or the word "any".
v_cidr_list() {
    local v=$1 item
    [[ $v == any ]] && return 0
    [[ -n $v ]] || {
        _verr "must not be empty (use 'any' to allow all)"
        return 1
    }
    for item in $v; do
        v_cidr "$item" || return 1
    done
}

v_timezone() {
    local v=$1
    [[ $v =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){0,2}$ ]] || {
        _verr "must look like Region/City or Etc/UTC"
        return 1
    }
    local zi
    zi=$(dsi_path /usr/share/zoneinfo)
    if [[ -d $zi && ! -f $zi/$v ]]; then
        _verr "unknown time zone (no $zi/$v)"
        return 1
    fi
    return 0
}

v_locale() {
    [[ $1 =~ ^([a-z]{2,3}_[A-Z]{2}|C)\.UTF-8$ ]] || _verr "must look like en_US.UTF-8 or C.UTF-8"
}

v_keymap() {
    [[ $1 =~ ^[a-z]{2,8}$ ]] || _verr "must be an XKB layout name such as us, gb, de"
}

# Space-separated list of DNS names (FQDN or single label), may be empty.
v_hostlist() {
    local v=$1 h
    for h in $v; do
        v_domain "$h" || {
            _verr "invalid host name '$h'"
            return 1
        }
    done
    return 0
}

# Hostname for an APT mirror.
v_mirror_host() {
    if [[ -z $1 ]] || ! v_domain "$1"; then
        _verr "must be a host name such as deb.debian.org"
        return 1
    fi
    return 0
}

# Empty, or http://host[:port][/] (the installer's APT proxy).
v_proxy_url() {
    local v=$1 port
    [[ -z $v ]] && return 0
    if [[ $v =~ ^http://([a-z0-9.-]+|\[[0-9a-fA-F:]+\])(:([0-9]{1,5}))?/?$ ]]; then
        port=$((10#${BASH_REMATCH[3]:-80}))
        if ((port >= 1 && port <= 65535)); then
            [[ ${BASH_REMATCH[1]} == \[* ]] && return 0
            v_domain "${BASH_REMATCH[1]}" && return 0
        fi
    fi
    _verr "must be empty or http://host[:port]/ (no credentials, no path)"
    return 1
}

v_pkglist() {
    local v=$1 p
    for p in $v; do
        [[ $p =~ ^[a-z0-9][a-z0-9+.-]{1,62}$ ]] || {
            _verr "invalid package name '$p'"
            return 1
        }
    done
    return 0
}

# SHA-512 crypt or yescrypt hash, or empty (= installer prompts).
v_password_hash() {
    local v=$1
    [[ -z $v ]] && return 0
    [[ $v =~ ^\$6\$(rounds=[0-9]{4,9}\$)?[./A-Za-z0-9]{1,16}\$[./A-Za-z0-9]{86}$ ]] && return 0
    [[ $v =~ ^\$y\$[./A-Za-z0-9]{1,32}\$[./A-Za-z0-9]{1,86}\$[./A-Za-z0-9]{43}$ ]] && return 0
    _verr "must be a SHA-512 (\$6\$) or yescrypt (\$y\$) crypt hash, never a plain password"
}

# Network interface name or "auto".
v_ifname() {
    local v=$1
    [[ $v == auto ]] && return 0
    [[ $v =~ ^[A-Za-z0-9_.-]{1,15}$ && $v != . && $v != .. ]] || _verr "must be 'auto' or an interface name (max 15 chars)"
}

# 40-hex-character OpenPGP fingerprint (spaces not allowed).
v_fingerprint() {
    [[ $1 =~ ^[0-9A-F]{40}$ ]] || _verr "must be a 40-character upper-case hex OpenPGP fingerprint"
}

# Free text: printable, no control characters, bounded length, no quotes or backslashes.
v_text() {
    local v=$1
    v_no_control "$v" || return 1
    ((${#v} <= 200)) || {
        _verr "longer than 200 characters"
        return 1
    }
    [[ $v != *[\"\'\\\`\$]* ]] || _verr "must not contain quotes, backslashes, backticks or '\$'"
}

v_profile_name() {
    [[ $1 == auto || $1 =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || _verr "must be 'auto' or a profile directory name"
}

# Space-separated module names.
v_module_list() {
    local v=$1 m
    for m in $v; do
        [[ $m =~ ^[a-z][a-z0-9-]{0,31}$ ]] || {
            _verr "invalid module name '$m'"
            return 1
        }
    done
    return 0
}

# Space-separated kernel driver names (for deny lists).
v_driver_list() {
    local v=$1 d
    for d in $v; do
        [[ $d =~ ^[a-z0-9_-]{1,32}$ ]] || {
            _verr "invalid driver name '$d'"
            return 1
        }
    done
    return 0
}

# SMC/hwmon sensor selector: auto | none | label:<LABEL> | chip:<name>
v_sensor_selector() {
    [[ $1 == auto || $1 == none || $1 =~ ^(label|chip):[A-Za-z0-9\ _.-]{1,32}$ ]] ||
        _verr "must be 'auto', 'none', 'label:<text>' or 'chip:<name>'"
}

# Dispatch on a schema type string.
#   validate_type TYPE VALUE
validate_type() {
    local type=$1 value=$2
    VALIDATE_ERR=''
    v_no_control "$value" || return 1
    case $type in
        bool) v_bool "$value" ;;
        int:*)
            local spec=${type#int:}
            v_int "$value" "${spec%%:*}" "${spec#*:}"
            ;;
        enum:*) v_enum "$value" "${type#enum:}" ;;
        hostname) v_hostname "$value" ;;
        hostname_or_empty) [[ -z $value ]] || v_hostname "$value" ;;
        username_or_empty) [[ -z $value ]] || v_username "$value" ;;
        domain) v_domain "$value" ;;
        username) v_username "$value" ;;
        port) v_port "$value" ;;
        portlist) v_portlist "$value" ;;
        userlist) v_userlist "$value" ;;
        abspath) v_abspath "$value" ;;
        abspath_or_empty) v_abspath_or_empty "$value" ;;
        disk) v_disk "$value" ;;
        cidr_list) v_cidr_list "$value" ;;
        timezone) v_timezone "$value" ;;
        locale) v_locale "$value" ;;
        keymap) v_keymap "$value" ;;
        hostlist) v_hostlist "$value" ;;
        mirror_host) v_mirror_host "$value" ;;
        proxy_url) v_proxy_url "$value" ;;
        pkglist) v_pkglist "$value" ;;
        password_hash) v_password_hash "$value" ;;
        ifname) v_ifname "$value" ;;
        fingerprint) v_fingerprint "$value" ;;
        text) v_text "$value" ;;
        profile) v_profile_name "$value" ;;
        module_list) v_module_list "$value" ;;
        driver_list) v_driver_list "$value" ;;
        sensor) v_sensor_selector "$value" ;;
        *)
            _verr "unknown schema type '$type'"
            ;;
    esac
}

# Canonical form of a value that already passed validate_type. Numbers are
# rewritten in plain decimal: consumers disagree about leading zeros (sshd
# reads "022" as 22, nftables as octal 18), so a port written with a leading
# zero must never reach them as typed. Other types are returned unchanged.
#   validate_canonical TYPE VALUE
validate_canonical() {
    local type=$1 v=$2 p out='' sep=''
    case $type in
        int:* | port)
            if [[ $v == -* ]]; then printf '%d' "$((-10#${v#-}))"; else printf '%d' "$((10#$v))"; fi
            ;;
        portlist)
            for p in $v; do
                if [[ $p =~ ^([0-9]+)-([0-9]+)$ ]]; then
                    p="$((10#${BASH_REMATCH[1]}))-$((10#${BASH_REMATCH[2]}))"
                else
                    p=$((10#$p))
                fi
                out+="$sep$p" sep=' '
            done
            printf '%s' "$out"
            ;;
        proxy_url)
            if [[ $v =~ ^(http://([a-z0-9.-]+|\[[0-9a-fA-F:]+\])):([0-9]{1,5})(/?)$ ]]; then
                printf '%s:%d%s' "${BASH_REMATCH[1]}" "$((10#${BASH_REMATCH[3]}))" "${BASH_REMATCH[4]}"
            else
                printf '%s' "$v"
            fi
            ;;
        *) printf '%s' "$v" ;;
    esac
}
