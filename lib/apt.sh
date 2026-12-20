# shellcheck shell=bash
# Third-party APT repositories with pinned signing-key fingerprints.
# A key is downloaded over HTTPS, must contain exactly one primary key, and
# that key's fingerprint must equal the configured value; otherwise nothing is
# installed. Repositories are written in deb822 format with Signed-By, so the
# key is trusted only for that repository.

# apt_key_fingerprint FILE — primary key fingerprint of a keyring (binary or armored).
apt_key_fingerprint() {
    local f=$1 home
    home=$(mktemp -d "$(dsi_tmpdir)/gnupg.XXXXXX")
    GNUPGHOME=$home gpg --batch --quiet --show-keys --with-colons "$f" 2>/dev/null |
        awk -F: '$1 == "pub" {p=1; next} p && $1 == "fpr" {print $10; exit}'
    rm -rf -- "$home"
}

# apt_key_count FILE — number of primary keys in a keyring file.
apt_key_count() {
    local f=$1 home
    home=$(mktemp -d "$(dsi_tmpdir)/gnupg.XXXXXX")
    GNUPGHOME=$home gpg --batch --quiet --show-keys --with-colons "$f" 2>/dev/null | grep -c '^pub:' || true
    rm -rf -- "$home"
}

# apt_verify_key FILE FINGERPRINT LABEL — 0 when FILE holds exactly that one key.
apt_verify_key() {
    local f=$1 want=$2 label=$3 n fpr
    n=$(apt_key_count "$f")
    fpr=$(apt_key_fingerprint "$f")
    if [[ $n != 1 || $fpr != "$want" ]]; then
        log_error "$label key verification FAILED: got $n key(s), fingerprint '${fpr:-none}', expected $want"
        log_error "nothing installed; check the fingerprint published by the vendor and update the configuration"
        return 1
    fi
    log_ok "$label repository key fingerprint verified ($fpr)"
}

# apt_install_verified_key URL KEYRING FINGERPRINT LABEL
apt_install_verified_key() {
    local url=$1 keyring=$2 want=$3 label=$4 tmp
    if [[ -f $(dsi_path "$keyring") ]] && [[ $(apt_key_fingerprint "$(dsi_path "$keyring")") == "$want" ]] &&
        [[ $(apt_key_count "$(dsi_path "$keyring")") == 1 ]]; then
        log_debug "$label keyring present with the expected fingerprint"
        DSI_LAST_CHANGED=0
        return 0
    fi
    if is_dry_run; then
        log_dry "download $url and verify fingerprint $want"
        mark_changed
        return 0
    fi
    tmp=$(mktemp "$(dsi_tmpdir)/apt-key.XXXXXX")
    if ! curl --proto '=https' --tlsv1.2 -fsSL --max-time 60 -o "$tmp" "$url"; then
        log_error "could not download the $label repository key from $url"
        return 1
    fi
    apt_verify_key "$tmp" "$want" "$label" || return 1
    ensure_file "$keyring" 0644 root:root <"$tmp"
}

# apt_sources_deb822 FILE URI SUITE COMPONENTS KEYRING MODULE
apt_sources_deb822() {
    local file=$1 uri=$2 suite=$3 comps=$4 keyring=$5 module=$6 arch f others=()
    # Do not duplicate a repository the administrator already configured.
    for f in "$(dsi_path /etc/apt/sources.list)" "$(dsi_path /etc/apt/sources.list.d)"/*.list \
        "$(dsi_path /etc/apt/sources.list.d)"/*.sources; do
        [[ -f $f && $f != "$(dsi_path "$file")" ]] || continue
        grep -v '^[[:space:]]*#' -- "$f" | grep -qF -- "$uri" && others+=("${f#"${DSI_ROOT}"}")
    done
    if ((${#others[@]} > 0)); then
        log_warn "$uri is already configured in ${others[*]}; not adding $file (remove the other entry to let DSI manage it)"
        DSI_LAST_CHANGED=0
        return 0
    fi
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    printf '# Managed by debian-server-installer (%s module)\nTypes: deb\nURIs: %s\nSuites: %s\nComponents: %s\nArchitectures: %s\nSigned-By: %s\n' \
        "$module" "$uri" "$suite" "$comps" "$arch" "$keyring" | ensure_file "$file" 0644 root:root
    if [[ $DSI_LAST_CHANGED == 1 ]] && ! is_dry_run && is_live_system; then
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update || return 1
    fi
    return 0
}
