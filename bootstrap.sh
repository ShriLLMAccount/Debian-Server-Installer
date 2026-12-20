#!/usr/bin/env bash
# bootstrap.sh — install this DSI checkout on an existing Debian 13 system
# (Pathway B) and optionally hand over to `dsi`.
#
#   sudo ./bootstrap.sh                      install/upgrade DSI, then print next steps
#   sudo ./bootstrap.sh -- detect            install, then run `dsi detect`
#   sudo ./bootstrap.sh -- plan --config /etc/dsi/dsi.conf
#   ./bootstrap.sh --check                   only report whether this system is suitable
#
# What it does: copies the files of this checkout (not .git, not tests) to
# /opt/debian-server-installer owned by root and not group/world-writable,
# keeps the previous copy as /opt/debian-server-installer.previous, and links
# /usr/local/sbin/dsi. It changes nothing else: no packages, no services, no
# network configuration. Provisioning only happens through `dsi apply`.
#
# Options:
#   --check                 report suitability and exit (no changes, no root needed)
#   --prefix DIR            install location (default /opt/debian-server-installer)
#   --allow-other-release   do not insist on Debian 13 (trixie)
set -Eeuo pipefail
export LC_ALL=C
umask 022

die() {
    printf 'bootstrap: ERROR: %s\n' "$*" >&2
    exit 1
}
info() { printf 'bootstrap: %s\n' "$*" >&2; }

SRC=$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd)
PREFIX=/opt/debian-server-installer CHECK=0 OTHER=0 DSI_ARGS=()
while (($# > 0)); do
    case $1 in
        --check) CHECK=1 ;;
        --prefix)
            PREFIX=${2:?--prefix needs a directory}
            shift
            ;;
        --allow-other-release) OTHER=1 ;;
        -h | --help)
            sed -n '2,20p' "$0"
            exit 0
            ;;
        --)
            shift
            DSI_ARGS=("$@")
            break
            ;;
        *) die "unknown option $1 (pass dsi arguments after --)" ;;
    esac
    shift
done

[[ $PREFIX == /* && $PREFIX != / && $PREFIX != *..* && $PREFIX =~ ^[A-Za-z0-9/._-]+$ ]] ||
    die "--prefix must be an absolute, plain path"
case $PREFIX in /bin | /boot | /dev | /etc | /home | /lib* | /proc | /root | /run | /sbin | /sys | /usr | /var | /opt | /tmp)
    die "refusing --prefix $PREFIX" ;;
esac

problems=0
check() { # check OK|WARN|FAIL message
    printf 'bootstrap: [%s] %s\n' "$1" "$2" >&2
    [[ $1 == FAIL ]] && problems=$((problems + 1))
    return 0
}
[[ -x $SRC/bin/dsi && -f $SRC/lib/common.sh ]] || die "$SRC does not look like a DSI checkout"
if ((BASH_VERSINFO[0] >= 5)); then check OK "bash $BASH_VERSION"; else check FAIL "bash 5 or newer required"; fi
arch=$(uname -m)
if [[ $arch == x86_64 ]]; then check OK "architecture $arch"; else check FAIL "architecture $arch (x86_64 only)"; fi
if [[ -r /etc/os-release ]]; then
    id=$(. /etc/os-release && echo "${ID:-}") ver=$(. /etc/os-release && echo "${VERSION_ID:-}")
    codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")
    if [[ $id == debian && ($ver == 13 || $codename == trixie) ]]; then
        check OK "Debian $ver ($codename)"
    elif ((OTHER)); then
        check WARN "$id $ver ($codename) is not Debian 13; continuing because of --allow-other-release"
    else
        check FAIL "$id $ver ($codename) is not Debian 13 (see --allow-other-release)"
    fi
else
    check FAIL "/etc/os-release missing"
fi
if [[ -d /run/systemd/system ]]; then check OK "systemd is running"; else check WARN "systemd is not PID 1 (container?): services cannot be started"; fi
for c in python3 flock sha256sum; do
    if command -v "$c" >/dev/null 2>&1; then check OK "$c present"; else check WARN "$c missing (the base module installs it)"; fi
done
if ((CHECK)); then
    if ((problems == 0)); then info "this system is suitable"; else info "$problems problem(s) found"; fi
    exit $((problems > 0))
fi
((problems == 0)) || die "$problems problem(s) found; nothing changed"
[[ $EUID == 0 ]] || die "run as root (sudo $0 ...)"

if [[ $(readlink -f -- "$PREFIX") == "$SRC" ]]; then
    info "running from $PREFIX itself; nothing to copy"
else
    stage=$PREFIX.new
    rm -rf -- "$stage"
    mkdir -p -- "$stage"
    if command -v git >/dev/null 2>&1 && git -C "$SRC" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        (cd "$SRC" && git ls-files -co --exclude-standard -z) |
            grep -zv -e '^tests/' -e '^\.github/' |
            (cd "$SRC" && xargs -0 cp --parents -P -t "$stage" --)
        git -C "$SRC" describe --always --dirty >"$stage/.dsi-version" 2>/dev/null || true
    else
        (cd "$SRC" && tar --exclude=./.git --exclude=./tests --exclude=./.github -cf - .) | (cd "$stage" && tar -xf -)
    fi
    chown -R 0:0 "$stage"
    chmod -R go-w "$stage"
    "$stage/bin/dsi" help >/dev/null || die "the staged copy does not run; $PREFIX left unchanged"
    if [[ -e $PREFIX ]]; then
        rm -rf -- "$PREFIX.previous"
        mv -- "$PREFIX" "$PREFIX.previous"
        info "previous installation kept as $PREFIX.previous"
    fi
    mv -- "$stage" "$PREFIX"
    info "installed DSI to $PREFIX"
fi
mkdir -p /usr/local/sbin
if [[ -e /usr/local/sbin/dsi && ! -L /usr/local/sbin/dsi ]]; then
    die "/usr/local/sbin/dsi exists and is not a symlink; not replacing it"
fi
ln -sfn -- "$PREFIX/bin/dsi" /usr/local/sbin/dsi

if ((${#DSI_ARGS[@]} > 0)); then
    exec "$PREFIX/bin/dsi" "${DSI_ARGS[@]}"
fi
cat >&2 <<EOF

DSI is installed. Nothing has been provisioned yet. Next steps:
  dsi detect                                 # hardware and suggested profile
  install -D -m 0600 $PREFIX/configuration/dsi.conf.example /etc/dsi/dsi.conf  # then edit
  # or: dsi configure --output /etc/dsi/dsi.conf   (interactive wizard)
  dsi plan --config /etc/dsi/dsi.conf        # dry run: what would change
  dsi apply --config /etc/dsi/dsi.conf       # apply (asks before remote-risk modules)
See $PREFIX/docs/ADMINISTRATION.md.
EOF
