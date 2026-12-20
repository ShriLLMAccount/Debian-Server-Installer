# shellcheck shell=bash
# shellcheck disable=SC2034  # MODULE_* metadata is read by lib/module.sh
# Optional Docker Engine + Compose. Installs the runtime only: no containers,
# images or compose projects are created or started.
MODULE_DESCRIPTION="Optional Docker Engine and Compose (Debian archive or Docker's signed repository); no workloads"
MODULE_ENABLE_KEY=CONTAINERS_ENABLE

DOCKER_DAEMON_JSON=/etc/docker/daemon.json
DOCKER_KEYRING=/etc/apt/keyrings/docker.asc
DOCKER_SOURCES=/etc/apt/sources.list.d/docker.sources
DOCKER_BASE_URL=https://download.docker.com/linux/debian

DEBIAN_PKGS=(docker.io docker-compose apparmor)
DOCKERCE_PKGS=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)

module_supported() { return 0; }

containers_daemon_json() {
    cat <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
}

# daemon.json is JSON (no comment marker), so DSI only writes it when it is
# absent, already identical, or was created by DSI earlier.
containers_manage_daemon_json() {
    local target desired
    target=$(dsi_path "$DOCKER_DAEMON_JSON")
    if ! cfg_true CONTAINERS_LOG_ROTATION; then
        return 0
    fi
    if [[ -e $target ]]; then
        desired=$(containers_daemon_json)
        if [[ $(<"$target") == "$desired" ]]; then
            return 0
        fi
        if ! state_original_paths_for_module containers | grep -qxF "$DOCKER_DAEMON_JSON"; then
            log_warn "$DOCKER_DAEMON_JSON exists and was not created by DSI; leaving it unchanged." \
                "Recommended: json-file log rotation (max-size 10m, max-file 3)."
            DSI_LAST_CHANGED=0
            return 0
        fi
    fi
    containers_daemon_json | ensure_file "$DOCKER_DAEMON_JSON" 0644 root:root
}

containers_install_dockerce() {
    local codename p
    codename=$(os_release_get VERSION_CODENAME)
    for p in docker.io docker-compose podman-docker; do
        if pkg_is_installed "$p"; then
            log_error "$p (Debian packaging) is installed and conflicts with Docker CE. Remove it first" \
                "(apt-get remove $p) or set CONTAINERS_SOURCE=debian. Nothing changed."
            return 1
        fi
    done
    pkg_ensure ca-certificates curl gnupg || return 1
    ensure_dir /etc/apt/keyrings 0755 root:root
    apt_install_verified_key "$DOCKER_BASE_URL/gpg" "$DOCKER_KEYRING" \
        "$(cfg CONTAINERS_DOCKER_CE_KEY_FINGERPRINT)" Docker || return 1
    apt_sources_deb822 "$DOCKER_SOURCES" "$DOCKER_BASE_URL" "$codename" stable "$DOCKER_KEYRING" containers || return 1
    pkg_ensure "${DOCKERCE_PKGS[@]}"
}

containers_install_debian() {
    local p
    for p in docker-ce containerd.io; do
        if pkg_is_installed "$p"; then
            log_error "$p (Docker CE) is installed; set CONTAINERS_SOURCE=docker-ce or remove it first. Nothing changed."
            return 1
        fi
    done
    pkg_ensure "${DEBIAN_PKGS[@]}"
}

module_apply() {
    case $(cfg CONTAINERS_SOURCE) in
        debian) containers_install_debian || return 1 ;;
        docker-ce) containers_install_dockerce || return 1 ;;
    esac
    containers_manage_daemon_json
    local json_changed=$DSI_LAST_CHANGED
    svc_enable docker.service --now || return 1
    [[ $json_changed == 1 ]] && svc_restart docker.service

    local admin
    admin=$(cfg BASE_ADMIN_USER)
    if cfg_true CONTAINERS_ADD_ADMIN_TO_DOCKER_GROUP; then
        if [[ -n $admin ]] && user_exists "$admin"; then
            user_group_add "$admin" docker
            log_warn "membership of the docker group is equivalent to root access on this host ($admin)"
        else
            log_warn "CONTAINERS_ADD_ADMIN_TO_DOCKER_GROUP=true but BASE_ADMIN_USER '${admin:-unset}' does not exist"
        fi
    fi
    log_warn "ports published by containers (-p/ports:) bypass the DSI host firewall input chain;" \
        "bind them to 127.0.0.1 or the Tailscale address unless public exposure is intended (docs/SECURITY_MODEL.md)"
    log_info "Docker is installed; no containers or compose projects were created."
}

module_verify() {
    local bad=0
    if have_cmd docker || ! is_live_system; then :; else
        log_error "docker CLI not found"
        bad=1
    fi
    if systemd_running; then
        if svc_is_active docker.service; then log_ok "docker active"; else
            log_error "docker.service not active"
            bad=1
        fi
        if docker compose version >/dev/null 2>&1; then
            log_ok "docker compose: $(docker compose version --short 2>/dev/null)"
        elif have_cmd docker-compose; then
            log_ok "docker-compose: $(docker-compose version --short 2>/dev/null)"
        else
            log_warn "Docker Compose not found"
        fi
    fi
    return "$bad"
}

module_reconcile() {
    svc_daemon_reload
    svc_restart docker.service
}
