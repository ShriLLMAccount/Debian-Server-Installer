# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# OpenSSH server hardening with lock-out protection (ADR-008).
MODULE_DESCRIPTION="OpenSSH server, public-key authentication, safe remote-access defaults"
MODULE_ENABLE_KEY=SSH_ENABLE
MODULE_REMOTE_RISK=1

SSH_DROPIN=/etc/ssh/sshd_config.d/20-dsi.conf
SSH_SOCKET_DROPIN=/etc/systemd/system/ssh.socket.d/50-dsi.conf

module_supported() { return 0; }

# Count valid public keys in the admin user's authorized_keys.
ssh_admin_key_count() {
    local user home ak n=0 line
    user=$(cfg BASE_ADMIN_USER)
    if [[ -z $user ]] || ! user_exists "$user"; then
        printf '0'
        return
    fi
    home=$(user_home "$user")
    ak=$(dsi_path "$home/.ssh/authorized_keys")
    [[ -r $ak ]] || {
        printf '0'
        return
    }
    while IFS= read -r line || [[ -n $line ]]; do
        line=$(trim "$line")
        [[ -z $line || $line == \#* ]] && continue
        if [[ $line =~ (^|[[:space:]])(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\ [A-Za-z0-9+/]+ ]]; then
            n=$((n + 1))
        fi
    done <"$ak"
    printf '%s' "$n"
}

# Decide PasswordAuthentication. Prints yes|no, fails if "no" would lock out.
ssh_password_auth_value() {
    local mode keys user
    mode=$(cfg SSH_PASSWORD_AUTH)
    user=$(cfg BASE_ADMIN_USER)
    keys=$(ssh_admin_key_count)
    case $mode in
        yes) printf 'yes' ;;
        no)
            if ((keys == 0)); then
                log_error "SSH_PASSWORD_AUTH=no but admin user '${user:-<unset>}' has no valid key in authorized_keys; refusing (lock-out risk)"
                return 1
            fi
            printf 'no'
            ;;
        auto)
            if ((keys > 0)); then
                printf 'no'
            else
                log_warn "keeping SSH password authentication: no public key found for admin user '${user:-<unset>}'"
                printf 'yes'
            fi
            ;;
    esac
}

ssh_render_dropin() {
    local pw=$1 root allow
    root=$(cfg SSH_PERMIT_ROOT_LOGIN)
    allow=$(cfg SSH_ALLOW_USERS)
    printf '# Managed by debian-server-installer (ssh module). Change /etc/dsi/dsi.conf instead.\n'
    printf '# sshd uses the FIRST value it reads; files in sshd_config.d are read in order.\n'
    printf 'Port %s\n' "$(cfg SSH_PORT)"
    printf 'PermitRootLogin %s\n' "$root"
    printf 'PubkeyAuthentication yes\n'
    printf 'PasswordAuthentication %s\n' "$pw"
    printf 'KbdInteractiveAuthentication no\n'
    printf 'PermitEmptyPasswords no\n'
    printf 'MaxAuthTries %s\n' "$(cfg SSH_MAX_AUTH_TRIES)"
    printf 'LoginGraceTime 30\n'
    printf 'X11Forwarding no\n'
    printf 'AllowAgentForwarding no\n'
    printf 'AllowTcpForwarding %s\n' "$(cfg SSH_TCP_FORWARDING)"
    printf 'ClientAliveInterval 300\n'
    printf 'ClientAliveCountMax 2\n'
    [[ -n $allow ]] && printf 'AllowUsers %s\n' "$allow"
    return 0
}

_ssh_test_config() {
    have_cmd sshd || [[ -x /usr/sbin/sshd ]] || return 0
    local sshd=/usr/sbin/sshd
    have_cmd sshd && sshd=$(command -v sshd)
    if [[ -n $DSI_ROOT ]]; then
        log_debug "alternate root: skipping sshd -t"
        return 0
    fi
    local out rc=0
    out=$("$sshd" -t 2>&1) || rc=$?
    [[ -n $out ]] && printf '%s\n' "$out" | sed 's/^/    sshd: /' >&2
    return "$rc"
}

module_apply() {
    local pw port
    pkg_ensure openssh-server || return 1
    pw=$(ssh_password_auth_value) || return 1
    port=$(cfg SSH_PORT)

    if [[ $(cfg SSH_PERMIT_ROOT_LOGIN) == no ]] && is_remote_session && [[ $EUID -eq 0 && -z ${SUDO_USER:-} ]]; then
        if (($(ssh_admin_key_count) == 0)) && [[ $pw == no ]]; then
            log_error "you are logged in as root over SSH and the admin user has no key; refusing PermitRootLogin no"
            return 1
        fi
        log_warn "you are logged in as root over SSH; after this change log in as $(cfg BASE_ADMIN_USER) instead"
    fi

    local before_changed=0
    ssh_render_dropin "$pw" | ensure_file "$SSH_DROPIN" 0644 root:root || return 1
    before_changed=$DSI_LAST_CHANGED

    if [[ $before_changed == 1 ]] && ! is_dry_run; then
        if ! _ssh_test_config; then
            log_error "sshd -t rejected the configuration; restoring the previous drop-in"
            fs_restore_from "$SSH_DROPIN" "$DSI_RUN_DIR/backup$SSH_DROPIN" || true
            return 1
        fi
    fi

    # Socket activation (ssh.socket) listens on its own port list.
    local sock_state
    sock_state=$(svc_state ssh.socket)
    if [[ $sock_state == enabled* ]] || svc_is_active ssh.socket; then
        printf '# Managed by debian-server-installer (ssh module)\n[Socket]\nListenStream=\nListenStream=%s\n' "$port" |
            ensure_file "$SSH_SOCKET_DROPIN" 0644 root:root
        if [[ $DSI_LAST_CHANGED == 1 ]]; then
            svc_daemon_reload
            svc_restart ssh.socket
        fi
    else
        ensure_absent "$SSH_SOCKET_DROPIN"
        svc_enable ssh.service --now || log_warn "could not enable ssh.service"
        if [[ $before_changed == 1 ]]; then
            # reload keeps established sessions; new ones use the new settings.
            svc_reload_or_restart ssh.service
        fi
    fi

    if [[ $port != 22 ]]; then
        log_warn "SSH port is $port: ensure your client and any upstream firewall use it"
    fi
    if [[ $pw == no ]]; then
        log_info "password authentication disabled; key-based login for $(cfg BASE_ADMIN_USER) required"
    fi
}

module_verify() {
    local bad=0 eff want
    if ! pkg_is_installed openssh-server; then
        log_error "openssh-server not installed"
        return 1
    fi
    if [[ -f $(dsi_path "$SSH_DROPIN") ]]; then log_ok "drop-in $SSH_DROPIN present"; else
        log_error "drop-in $SSH_DROPIN missing"
        bad=1
    fi
    if is_live_system && is_root && have_cmd sshd; then
        if sshd -t 2>/dev/null; then log_ok "sshd -t passes"; else
            log_error "sshd -t fails"
            bad=1
        fi
        eff=$(sshd -T -C "user=$(cfg BASE_ADMIN_USER || echo root),host=localhost,addr=127.0.0.1" 2>/dev/null || true)
        want=$(cfg SSH_PORT)
        if grep -qx "port $want" <<<"$eff"; then log_ok "effective port $want"; else
            log_error "effective sshd port differs from SSH_PORT=$want (another sshd_config.d file may override)"
            bad=1
        fi
        local pw
        pw=$(ssh_password_auth_value 2>/dev/null) || pw=''
        if [[ -n $pw ]] && ! grep -qx "passwordauthentication $pw" <<<"$eff"; then
            log_error "effective PasswordAuthentication differs from the intended '$pw'"
            bad=1
        fi
    fi
    if systemd_running; then
        if svc_is_active ssh.service || svc_is_active ssh.socket; then log_ok "ssh service active"; else
            log_error "ssh service not active"
            bad=1
        fi
    fi
    return "$bad"
}

module_reconcile() {
    is_live_system || return 0
    if _ssh_test_config; then
        svc_daemon_reload
        # With socket activation, systemd owns the listening socket: the port
        # from a restored/removed ssh.socket drop-in only applies after the
        # socket is restarted (as module_apply does).
        local sock_state
        sock_state=$(svc_state ssh.socket)
        if [[ $sock_state == enabled* ]] || svc_is_active ssh.socket; then
            svc_restart ssh.socket
        fi
        svc_reload_or_restart ssh.service
    else
        log_error "sshd -t fails after rollback; inspect /etc/ssh/sshd_config.d manually"
        return 1
    fi
}
