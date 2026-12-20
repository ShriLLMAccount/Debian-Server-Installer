# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Base system: packages, host name, admin user, sudo, time, locale.
MODULE_DESCRIPTION="Base system: packages, host name, admin user, sudo, time sync, locale"
MODULE_ENABLE_KEY=BASE_ENABLE

BASE_CORE_PACKAGES=(sudo ca-certificates)
BASE_ADMIN_PACKAGES=(curl wget less nano htop lsof pciutils usbutils dmidecode iproute2
    iputils-ping bind9-dnsutils rsync tmux bash-completion procps psmisc ethtool gnupg unzip)

module_supported() { return 0; }

_base_valid_pubkey_line() {
    [[ $1 =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\ [A-Za-z0-9+/]+={0,3}(\ [^[:cntrl:]]*)?$ ]]
}

# Validate a public key file; prints valid key lines. Fails on private keys
# or when no valid key is present.
base_read_pubkeys() {
    local file=$1 line n=0 valid=0
    if [[ ! -r $file ]]; then
        log_error "SSH public key file not readable: ${file#"$DSI_ROOT"}"
        return 1
    fi
    if grep -q 'PRIVATE KEY' "$file"; then
        log_error "${file#"$DSI_ROOT"} contains a PRIVATE key; refusing to use it (provide only *.pub content)"
        return 1
    fi
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        line=$(trim "$line")
        [[ -z $line || $line == \#* ]] && continue
        if ! _base_valid_pubkey_line "$line"; then
            log_warn "ignoring invalid public key on line $n of ${file#"$DSI_ROOT"}"
            continue
        fi
        if have_cmd ssh-keygen; then
            if ! ssh-keygen -l -f /dev/stdin <<<"$line" >/dev/null 2>&1; then
                log_warn "ssh-keygen rejected the key on line $n of ${file#"$DSI_ROOT"}"
                continue
            fi
        fi
        printf '%s\n' "$line"
        valid=$((valid + 1))
    done <"$file"
    ((valid > 0)) || {
        log_error "no valid SSH public key in ${file#"$DSI_ROOT"}"
        return 1
    }
}

_base_packages() {
    local -a pkgs=("${BASE_CORE_PACKAGES[@]}")
    cfg_true BASE_ADMIN_TOOLS && pkgs+=("${BASE_ADMIN_PACKAGES[@]}")
    local extra
    extra=$(cfg BASE_EXTRA_PACKAGES)
    # shellcheck disable=SC2206  # validated package names, word splitting intended
    [[ -n $extra ]] && pkgs+=($extra)
    pkg_ensure "${pkgs[@]}"
}

_base_hostname() {
    local name domain fqdn hosts tmp line
    name=$(cfg BASE_HOSTNAME)
    domain=$(cfg BASE_DOMAIN)
    if [[ -z $name ]] || ! cfg_true BASE_MANAGE_HOSTNAME; then
        log_skip "host name: keeping current (BASE_HOSTNAME empty or management disabled)"
        return 0
    fi
    fqdn=$name
    [[ -n $domain ]] && fqdn="$name.$domain"
    ensure_file /etc/hostname 0644 root:root <<<"$name"

    # /etc/hosts: drop unmanaged 127.0.1.1 lines, then manage our own block.
    hosts=$(dsi_path /etc/hosts)
    tmp=$(mktemp "$(dsi_tmpdir)/hosts.XXXXXX")
    if [[ -f $hosts ]]; then
        local in_block=0
        while IFS= read -r line || [[ -n $line ]]; do
            [[ $line == "# BEGIN DSI hostname "* ]] && in_block=1
            if [[ $in_block == 0 && $line =~ ^127\.0\.1\.1[[:space:]] ]]; then
                continue
            fi
            [[ $line == "# END DSI hostname" ]] && in_block=0
            printf '%s\n' "$line" >>"$tmp"
        done <"$hosts"
    else
        printf '127.0.0.1\tlocalhost\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' >"$tmp"
    fi
    if ! cmp -s "$tmp" "$hosts" 2>/dev/null; then
        ensure_file /etc/hosts 0644 root:root <"$tmp"
    fi
    rm -f -- "$tmp"
    if [[ $fqdn != "$name" ]]; then
        printf '127.0.1.1\t%s %s\n' "$fqdn" "$name" | ensure_block /etc/hosts hostname
    else
        printf '127.0.1.1\t%s\n' "$name" | ensure_block /etc/hosts hostname
    fi

    if is_live_system; then
        local cur
        cur=$(hostname 2>/dev/null || true)
        if [[ $cur != "$name" ]]; then
            if have_cmd hostnamectl && systemd_running; then
                run_cmd hostnamectl set-hostname "$name"
            else
                run_cmd hostname "$name"
            fi
            is_dry_run || log_change "host name set to $name (was $cur)"
            mark_changed
        fi
    fi
}

_base_timezone() {
    local tz zi
    tz=$(cfg BASE_TIMEZONE)
    zi="/usr/share/zoneinfo/$tz"
    if [[ ! -e $(dsi_path "$zi") ]]; then
        log_warn "time zone data for $tz not found; skipping (install tzdata)"
        return 0
    fi
    local cur
    cur=$(readlink "$(dsi_path /etc/localtime)" 2>/dev/null || true)
    if [[ $cur != "$zi" && $cur != "../usr/share/zoneinfo/$tz" ]]; then
        if [[ -e $(dsi_path /etc/localtime) && ! -L $(dsi_path /etc/localtime) ]]; then
            ensure_absent /etc/localtime
        fi
        ensure_symlink /etc/localtime "$zi"
    fi
    if [[ -f $(dsi_path /etc/timezone) ]]; then
        ensure_file /etc/timezone 0644 root:root <<<"$tz"
    fi
}

_base_locale() {
    local loc gen norm
    loc=$(cfg BASE_LOCALE)
    if [[ $loc != C.UTF-8 ]]; then
        pkg_ensure locales
        gen=$(dsi_path /etc/locale.gen)
        norm="${loc%.UTF-8}.utf8"
        if is_live_system && have_cmd locale && locale -a 2>/dev/null | grep -qx "$norm"; then
            log_debug "locale $loc already generated"
        elif [[ -f $gen ]]; then
            local tmp
            tmp=$(mktemp "$(dsi_tmpdir)/localegen.XXXXXX")
            if grep -Eq "^${loc//./\\.} UTF-8" "$gen"; then
                cp -- "$gen" "$tmp"
            elif grep -Eq "^#[[:space:]]*${loc//./\\.} UTF-8" "$gen"; then
                sed -E "s/^#[[:space:]]*(${loc//./\\.} UTF-8)/\\1/" "$gen" >"$tmp"
            else
                cp -- "$gen" "$tmp"
                printf '%s UTF-8\n' "$loc" >>"$tmp"
            fi
            ensure_file /etc/locale.gen "$(stat -c %a "$gen")" root:root <"$tmp"
            rm -f -- "$tmp"
            if [[ $DSI_LAST_CHANGED == 1 ]] && is_live_system && have_cmd locale-gen; then
                run_cmd locale-gen
            fi
        fi
    fi
    ensure_kv /etc/default/locale LANG "$loc"
}

_base_keymap() {
    local km
    km=$(cfg BASE_KEYMAP)
    if [[ -f $(dsi_path /etc/default/keyboard) ]]; then
        ensure_kv /etc/default/keyboard XKBLAYOUT "\"$km\""
    else
        log_skip "keyboard: /etc/default/keyboard absent (console-setup not installed)"
    fi
}

_base_admin_user() {
    local user keys_file home tmp
    user=$(cfg BASE_ADMIN_USER)
    if [[ -z $user ]]; then
        log_skip "admin user: not managed (BASE_ADMIN_USER empty)"
        return 0
    fi
    keys_file=$(cfg BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE)

    if ! user_exists "$user"; then
        if [[ -z $keys_file ]]; then
            log_error "admin user '$user' does not exist; create it, or set BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE so DSI can create a key-only account"
            return 1
        fi
        if is_dry_run; then
            log_dry "create user $user (locked password, SSH key login)"
        else
            local -a ua=(useradd -m -s /bin/bash -c "$(cfg INSTALL_USER_FULLNAME)" "$user")
            [[ -n $DSI_ROOT ]] && ua=(useradd --root "$DSI_ROOT" -m -s /bin/bash -c "$(cfg INSTALL_USER_FULLNAME)" "$user")
            run_cmd "${ua[@]}" || return 1
            state_journal user_create "$user" ''
            log_change "created user $user (password locked)"
            log_warn "set a password for sudo with: passwd $user (or BASE_SUDO_NOPASSWD=true)"
        fi
        mark_changed
    fi

    user_group_add "$user" sudo || return 1

    # Optional password-less sudo, validated with visudo before installation.
    if cfg_true BASE_SUDO_NOPASSWD; then
        tmp=$(mktemp "$(dsi_tmpdir)/sudoers.XXXXXX")
        printf '# Managed by debian-server-installer (BASE_SUDO_NOPASSWD=true)\n%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$user" >"$tmp"
        if have_cmd visudo && ! visudo -cqf "$tmp"; then
            rm -f -- "$tmp"
            log_error "generated sudoers drop-in failed visudo validation"
            return 1
        fi
        ensure_dir /etc/sudoers.d 0750 root:root
        ensure_file /etc/sudoers.d/50-dsi-admin 0440 root:root <"$tmp"
        rm -f -- "$tmp"
    else
        ensure_absent /etc/sudoers.d/50-dsi-admin
    fi

    if [[ -n $keys_file ]]; then
        local keys
        keys=$(base_read_pubkeys "$(dsi_path "$keys_file")") || return 1
        home=$(user_home "$user")
        if [[ -z $home ]]; then
            if is_dry_run; then home="/home/$user"; else
                log_error "cannot determine home directory of $user"
                return 1
            fi
        fi
        ensure_dir "$home/.ssh" 0700 "$user:$user"
        printf '%s\n' "$keys" | ensure_block "$home/.ssh/authorized_keys" admin-keys 0600 "$user:$user"
        # ensure_block keeps an existing file's mode; enforce 0600 anyway.
        local ak
        ak=$(dsi_path "$home/.ssh/authorized_keys")
        if [[ -f $ak ]] && ! is_dry_run && [[ $(stat -c %a "$ak") != 600 ]]; then
            chmod 0600 "$ak"
            log_change "permissions $home/.ssh/authorized_keys (0600)"
        fi
    fi
}

_base_timesync() {
    local p
    for p in chrony ntpsec ntp openntpd; do
        if pkg_is_installed "$p"; then
            log_skip "time sync: $p is installed; leaving it in charge"
            return 0
        fi
    done
    pkg_ensure systemd-timesyncd
    local servers
    servers=$(cfg BASE_NTP_SERVERS)
    if [[ -n $servers ]]; then
        printf '# Managed by debian-server-installer\n[Time]\nNTP=%s\n' "$servers" |
            ensure_file /etc/systemd/timesyncd.conf.d/50-dsi.conf 0644 root:root
    else
        ensure_absent /etc/systemd/timesyncd.conf.d/50-dsi.conf
    fi
    [[ $DSI_LAST_CHANGED == 1 ]] && svc_restart systemd-timesyncd
    svc_enable systemd-timesyncd.service --now || log_warn "could not enable systemd-timesyncd"
    if systemd_running && have_cmd timedatectl; then
        local ntp
        ntp=$(timedatectl show -p NTP --value 2>/dev/null || echo unknown)
        if [[ $ntp != yes ]]; then
            run_cmd timedatectl set-ntp true || log_warn "timedatectl set-ntp failed"
        fi
    fi
}

_base_record_hardware() {
    ensure_dir /var/lib/dsi 0700 root:root
    {
        printf '# Hardware detected by debian-server-installer\n'
        hw_summary
    } | ensure_file /var/lib/dsi/hardware.txt 0600 root:root
}

module_apply() {
    _base_packages
    _base_hostname
    _base_timezone
    _base_locale
    _base_keymap
    _base_admin_user
    _base_timesync
    _base_record_hardware
}

module_verify() {
    local ok=0 name user
    name=$(cfg BASE_HOSTNAME)
    if [[ -n $name ]] && cfg_true BASE_MANAGE_HOSTNAME; then
        if [[ $(read_file "$(dsi_path /etc/hostname)" 2>/dev/null) == "$name" ]]; then
            log_ok "host name $name"
        else
            log_error "/etc/hostname does not contain $name"
            ok=1
        fi
    fi
    if pkg_is_installed sudo; then log_ok "sudo installed"; else
        log_error "sudo not installed"
        ok=1
    fi
    user=$(cfg BASE_ADMIN_USER)
    if [[ -n $user ]]; then
        if user_in_group "$user" sudo; then log_ok "$user is in group sudo"; else
            log_error "$user is not in group sudo"
            ok=1
        fi
    fi
    if svc_is_active systemd-timesyncd || pkg_is_installed chrony || pkg_is_installed ntpsec; then
        log_ok "time synchronisation service present"
    else
        log_warn "no active time synchronisation service detected"
    fi
    return "$ok"
}

module_reconcile() {
    svc_restart systemd-timesyncd
}
