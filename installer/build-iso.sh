#!/usr/bin/env bash
# build-iso.sh — remaster an official Debian 13 netinst ISO into a DSI
# installation medium. Only files are produced: this script never writes to
# a block device (use installer/write-usb.sh for that, which asks first).
#
# What changes on the ISO:
#   + /install.amd/initrd-dsi.gz   extra initrd with /preseed.cfg (and, in VM
#                                  test mode, /dsi-vm-guard.sh); the original
#                                  initrd is untouched and loaded first
#   + /dsi/                        DSI snapshot, dsi.conf, admin public keys
#   + a "DSI" boot entry (first/default) in isolinux (BIOS) and GRUB (UEFI)
#   ~ /md5sum.txt                  updated for every added/changed file
# Boot records (El Torito BIOS + EFI, hybrid MBR/GPT) are replayed unchanged
# with `xorriso -boot_image any replay`.
set -Eeuo pipefail
DSI_HOME=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib.sh
source "$DSI_HOME/installer/lib.sh"

usage() {
    cat <<EOF
Usage: $0 --iso DEBIAN.iso --output OUT.iso [options]
  --iso FILE                 official Debian 13 amd64 netinst (or DVD) ISO
  --output FILE              ISO to create (must not exist unless --force)
  -c, --config FILE          DSI configuration for the installed system
  -p, --profile NAME         hardware profile
  -s, --set KEY=VALUE        configuration override (repeatable)
  --authorized-keys FILE     admin SSH *public* keys (recommended)
  --mode MODE                interactive (default) | vm-test-destructive
  --i-understand-this-erases-disks   required for vm-test-destructive
  --sha256sums FILE          Debian SHA256SUMS to verify the input ISO
  --signature FILE           SHA256SUMS.sign (needs --keyring)
  --keyring FILE             Debian CD signing keyring for gpgv
  --no-verify                build from an input ISO that was not verified
                             (without it, --sha256sums is required)
  --serial-console           installer on ttyS0 (always on in VM test mode)
  --allow-other-release      do not insist on Debian 13 media
  --force                    overwrite --output
EOF
}

IN='' OUT='' KEYS='' MODE=interactive ERASE_ACK=0 SUMS='' SIG='' KEYRING='' SERIAL=0 OTHER=0 FORCE=0 NOVERIFY=0
while (($# > 0)); do
    case $1 in
        --iso) IN=${2:?}; shift 2 ;;
        --output) OUT=${2:?}; shift 2 ;;
        -c | --config) OPT_CONFIG=${2:?}; shift 2 ;;
        -p | --profile) OPT_PROFILE=${2:?}; shift 2 ;;
        -s | --set) OPT_SETS+=("${2:?}"); shift 2 ;;
        --authorized-keys) KEYS=${2:?}; shift 2 ;;
        --mode) MODE=${2:?}; shift 2 ;;
        --i-understand-this-erases-disks) ERASE_ACK=1; shift ;;
        --sha256sums) SUMS=${2:?}; shift 2 ;;
        --signature) SIG=${2:?}; shift 2 ;;
        --keyring) KEYRING=${2:?}; shift 2 ;;
        --no-verify) NOVERIFY=1; shift ;;
        --serial-console) SERIAL=1; shift ;;
        --allow-other-release) OTHER=1; shift ;;
        --force) FORCE=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "unknown option $1" ;;
    esac
done # (one-line cases kept for readability of the option table)

# ------------------------------------------------------------ validation ----
for c in xorriso cpio gzip md5sum sha256sum find; do
    have_cmd "$c" || die "required tool '$c' not found (apt-get install xorriso cpio)"
done
[[ -n $IN && -n $OUT ]] || {
    usage >&2
    die "--iso and --output are required"
}
[[ -f $IN && -r $IN ]] || die "input ISO '$IN' is not a readable regular file"
case $OUT in
    /dev/* | /proc/* | /sys/*) die "--output must be a regular file path, not '$OUT' (use write-usb.sh for devices)" ;;
esac
[[ ! -e $OUT || $FORCE == 1 ]] || die "$OUT exists (use --force to overwrite)"
[[ ! -e $OUT || -f $OUT ]] || die "$OUT exists and is not a regular file"
[[ " $INSTALL_MODES " == *" $MODE "* ]] || die "unknown mode '$MODE'"
if [[ $MODE == vm-test-destructive ]]; then
    [[ $ERASE_ACK == 1 ]] || die "--mode vm-test-destructive builds media that ERASE /dev/vda; add --i-understand-this-erases-disks"
    [[ ${OUT##*/} == *vm-test* ]] || die "VM test media must have 'vm-test' in the file name so they are not mistaken for real install media"
    SERIAL=1
fi
[[ -z $KEYS || -r $KEYS ]] || die "cannot read $KEYS"
[[ -n $SUMS || $NOVERIFY == 1 ]] ||
    die "pass --sha256sums SHA256SUMS (and --signature/--keyring) from cdimage.debian.org, or --no-verify to build from an unverified ISO"

installer_load_config

# --------------------------------------------------- input verification ----
verified=no
if [[ -n $SUMS ]]; then
    want=$(awk -v f="${IN##*/}" '$2 == f || $2 == "*" f {print $1}' "$SUMS" | head -n1)
    [[ -n $want ]] || die "${IN##*/} is not listed in $SUMS"
    got=$(sha256sum "$IN" | awk '{print $1}')
    [[ $got == "$want" ]] || die "SHA-256 mismatch for $IN (got $got, expected $want)"
    log_ok "input ISO checksum matches $SUMS"
    verified=sha256
    if [[ -n $SIG ]]; then
        [[ -n $KEYRING ]] || die "--signature needs --keyring (Debian CD signing keys)"
        have_cmd gpgv || die "gpgv not found"
        gpgv --keyring "$KEYRING" "$SIG" "$SUMS" >/dev/null 2>&1 || die "signature on $SUMS did not verify with $KEYRING"
        log_ok "SHA256SUMS signature verified"
        verified=sha256+signature
    else
        log_warn "SHA256SUMS signature not checked (pass --signature and --keyring)"
    fi
else
    log_warn "input ISO NOT verified (--no-verify)"
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/dsi-iso.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/orig" "$WORK/new" "$WORK/initrd" "$WORK/dsi"

iso_extract() { # ISO_PATH LOCAL — returns 1 if the file is not on the ISO
    xorriso -osirrox on -indev "$IN" -extract "$1" "$2" >/dev/null 2>&1 && [[ -f $2 ]]
}

iso_extract /.disk/info "$WORK/orig/info" || die "$IN has no /.disk/info; not a Debian installer ISO"
info=$(<"$WORK/orig/info")
if [[ $info != "Debian GNU/Linux 13"* && $OTHER != 1 ]]; then
    die "input is '$info', not Debian 13 media (use --allow-other-release to override)"
fi
for f in /install.amd/vmlinuz /install.amd/initrd.gz /md5sum.txt; do
    iso_extract "$f" "$WORK/orig/${f##*/}" || die "$IN lacks $f; unsupported ISO layout"
done
HAVE_GRUB=0 HAVE_ISOLINUX=0
iso_extract /boot/grub/grub.cfg "$WORK/orig/grub.cfg" && HAVE_GRUB=1
iso_extract /isolinux/isolinux.cfg "$WORK/orig/isolinux.cfg" && HAVE_ISOLINUX=1
((HAVE_GRUB || HAVE_ISOLINUX)) || die "no boot menu found (neither /boot/grub/grub.cfg nor /isolinux/isolinux.cfg)"
((HAVE_GRUB)) || log_warn "no /boot/grub/grub.cfg: UEFI boot menu not modified"
((HAVE_ISOLINUX)) || log_warn "no /isolinux/isolinux.cfg: BIOS boot menu not modified"
log_info "input: $info"

# ------------------------------------------------------ preseed + initrd ----
gen_args=(--mode "$MODE" --output "$WORK/initrd/preseed.cfg" --profile "$DSI_PROFILE_RESOLVED")
[[ -n $OPT_CONFIG ]] && gen_args+=(--config "$OPT_CONFIG")
for kv in "${OPT_SETS[@]}"; do gen_args+=(--set "$kv"); done
[[ $ERASE_ACK == 1 ]] && gen_args+=(--i-understand-this-erases-disks)
"$DSI_HOME/installer/generate-preseed.sh" "${gen_args[@]}" >/dev/null
if [[ $MODE == vm-test-destructive ]]; then
    sed "s/@DSI_VM_DISK_SERIAL@/$DSI_VM_DISK_SERIAL/" "$DSI_HOME/installer/d-i/dsi-vm-guard.sh" >"$WORK/initrd/dsi-vm-guard.sh"
    chmod 0755 "$WORK/initrd/dsi-vm-guard.sh"
fi
(cd "$WORK/initrd" && find . -mindepth 1 | LC_ALL=C sort | cpio --quiet -o -H newc -R 0:0 --reproducible) |
    gzip -9n >"$WORK/new/initrd-dsi.gz"

# ------------------------------------------------------------- /dsi tree ----
mkdir -p "$WORK/dsi/repo"
# Only tracked files (in their working-tree state) go onto the medium, never
# untracked ones: a stray private key or a filled-in dsi.conf in the checkout
# must not be copied onto every installation medium.
if git -C "$DSI_HOME" rev-parse --git-dir >/dev/null 2>&1; then
    files=()
    while IFS= read -r -d '' f; do
        case $f in tests/* | .github/*) continue ;; esac
        # a tracked file deleted in the working tree is simply left out
        [[ -e $DSI_HOME/$f || -L $DSI_HOME/$f ]] && files+=("$f")
    done < <(git -C "$DSI_HOME" ls-files -z -c)
    ((${#files[@]})) || die "git lists no tracked files in $DSI_HOME"
    # -P: a tracked symlink is copied as a link, never the file it points to
    (cd "$DSI_HOME" && printf '%s\0' "${files[@]}" | xargs -0 cp -P --parents -t "$WORK/dsi/repo" --) ||
        die "could not copy the repository snapshot"
    commit=$(git -C "$DSI_HOME" rev-parse HEAD 2>/dev/null || echo unknown)
    if st=$(git -C "$DSI_HOME" status --porcelain --untracked-files=no 2>/dev/null); then
        [[ -n $st ]] && dirty=yes || dirty=no
    else
        dirty=unknown
    fi
    untracked=$(git -C "$DSI_HOME" ls-files -o --exclude-standard | wc -l)
    ((untracked == 0)) || log_warn "$untracked untracked file(s) in $DSI_HOME were NOT copied to the medium (commit them if they are needed)"
else
    # No git metadata (e.g. an exported tarball): copy the known parts only.
    for item in AGENTS.md CHANGELOG.md LICENSE README.md SECURITY.md bin bootstrap.sh configuration docs \
        installer lib modules profiles pyproject.toml python scripts services third_party; do
        [[ -e $DSI_HOME/$item ]] && cp -a "$DSI_HOME/$item" "$WORK/dsi/repo/"
    done
    find "$WORK/dsi/repo" -name __pycache__ -type d -prune -exec rm -rf {} +
    commit=unknown dirty=unknown
fi
[[ -x $WORK/dsi/repo/bin/dsi ]] || die "repository snapshot is incomplete (bin/dsi missing)"

keys_present=0
if [[ -n $KEYS ]]; then
    installer_read_pubkeys "$KEYS" >"$WORK/dsi/authorized_keys" || die "no valid SSH public key in $KEYS"
    keys_present=1
    log_ok "$(wc -l <"$WORK/dsi/authorized_keys") admin SSH public key(s) included"
elif [[ $MODE == vm-test-destructive ]]; then
    die "VM test media need --authorized-keys (the admin account has no password)"
else
    log_warn "no --authorized-keys: SSH password login stays enabled until a key is configured"
fi
installer_render_installed_config "$keys_present" >"$WORK/dsi/dsi.conf"
chmod 0600 "$WORK/dsi/dsi.conf"
# Self-check: the installed configuration must load and validate.
(
    OPT_CONFIG=$WORK/dsi/dsi.conf OPT_SETS=() OPT_PROFILE='' OPT_NO_SYSTEM_CONFIG=1
    DSI_SYSFS_ROOT=/nonexistent-build-host
    load_configuration 1
) || die "the generated /etc/dsi/dsi.conf does not validate"

cat >"$WORK/dsi/BUILD-INFO" <<EOF
dsi_version=$DSI_VERSION
git_commit=$commit
git_uncommitted_changes=$dirty
built_utc=$(date -u +%FT%TZ)
mode=$MODE
profile=$DSI_PROFILE_RESOLVED
hostname=$(cfg BASE_HOSTNAME)
admin_user=$(cfg BASE_ADMIN_USER)
admin_ssh_keys=$keys_present
input_iso=${IN##*/}
input_iso_sha256=$(sha256sum "$IN" | awk '{print $1}')
input_iso_verified=$verified
EOF

# ------------------------------------------------------------ boot menus ----
params=""
[[ $MODE == vm-test-destructive ]] && params="auto=true priority=critical"
[[ $SERIAL == 1 ]] && params="$params console=tty0 console=ttyS0,115200n8"
params=${params# }
label="DSI automated install - $DSI_PROFILE_RESOLVED - asks before partitioning"
[[ $MODE == vm-test-destructive ]] && label="DSI VM TEST - ERASES /dev/vda WITHOUT ASKING"

maps=(-map "$WORK/new/initrd-dsi.gz" /install.amd/initrd-dsi.gz -map "$WORK/dsi" /dsi)
changed=(/install.amd/initrd-dsi.gz)

if ((HAVE_GRUB)); then
    awk -v label="$label" -v params="$params" -v vmtest="$([[ $MODE == vm-test-destructive ]] && echo 1 || echo 0)" '
        !done && /^[[:space:]]*menuentry/ {
            print "set default=0"
            if (vmtest == 1) print "set timeout=3"
            print "menuentry \x27" label "\x27 {"
            print "    set background_color=black"
            print "    linux    /install.amd/vmlinuz " params " --- quiet"
            print "    initrd   /install.amd/initrd.gz /install.amd/initrd-dsi.gz"
            print "}"
            done = 1
        }
        { print }
        END { if (!done) exit 3 }' "$WORK/orig/grub.cfg" >"$WORK/new/grub.cfg" ||
        die "could not find a menuentry in /boot/grub/grub.cfg"
    maps+=(-map "$WORK/new/grub.cfg" /boot/grub/grub.cfg)
    changed+=(/boot/grub/grub.cfg)
fi

if ((HAVE_ISOLINUX)); then
    cat >"$WORK/new/dsi.cfg" <<EOF
label dsi
	menu label ^$label
	menu default
	kernel /install.amd/vmlinuz
	append initrd=/install.amd/initrd.gz,/install.amd/initrd-dsi.gz $params --- quiet
EOF
    awk -v vmtest="$([[ $MODE == vm-test-destructive ]] && echo 1 || echo 0)" '
        /^[[:space:]]*include[[:space:]]+menu\.cfg/ && !inc { print "include dsi.cfg"; inc = 1 }
        vmtest == 1 && /^[[:space:]]*timeout[[:space:]]/ { print "timeout 30"; next }
        { print }
        END { if (!inc) print "include dsi.cfg" }' "$WORK/orig/isolinux.cfg" >"$WORK/new/isolinux.cfg"
    maps+=(-map "$WORK/new/isolinux.cfg" /isolinux/isolinux.cfg -map "$WORK/new/dsi.cfg" /isolinux/dsi.cfg)
    changed+=(/isolinux/isolinux.cfg /isolinux/dsi.cfg)
    # The DSI entry must be the only default and isolinux.cfg the only
    # timeout. Debian's menu files carry their own: gtk.cfg/drk*.cfg set
    # "default <label>" (read after dsi.cfg, so it would win) and "menu
    # default"; spkgtk.cfg sets "timeout 300" + "ontimeout", which auto-starts
    # the speech-synthesis installer after 30 s. Those lines are commented
    # out; the speech entry stays available from the menu (hotkey s).
    mkdir -p "$WORK/orig/isolinux-dir"
    xorriso -osirrox on -indev "$IN" -extract /isolinux "$WORK/orig/isolinux-dir" >/dev/null 2>&1 ||
        die "could not extract /isolinux from $IN"
    for src in "$WORK/orig/isolinux-dir"/*.cfg; do
        f=${src##*/}
        [[ $f == isolinux.cfg || $f == dsi.cfg ]] && continue
        if grep -Eiq '^[[:space:]]*(menu[[:space:]]+default|default|timeout|ontimeout|menu[[:space:]]+autoboot)([[:space:]]|$)' "$src"; then
            sed -E 's/^([[:space:]]*)((menu[[:space:]]+default|default|timeout|ontimeout|menu[[:space:]]+autoboot)([[:space:]].*)?)$/\1# disabled by DSI: \2/I' \
                "$src" >"$WORK/new/$f"
            maps+=(-map "$WORK/new/$f" "/isolinux/$f")
            changed+=("/isolinux/$f")
        fi
    done
fi

# ------------------------------------------------------------ md5sum.txt ----
declare -A sums=()
local_for() { # ISO path -> local staged file
    case $1 in
        /install.amd/initrd-dsi.gz) printf '%s' "$WORK/new/initrd-dsi.gz" ;;
        /boot/grub/grub.cfg) printf '%s' "$WORK/new/grub.cfg" ;;
        /isolinux/*) printf '%s' "$WORK/new/${1##*/}" ;;
    esac
}
for p in "${changed[@]}"; do sums[".$p"]=$(md5sum <"$(local_for "$p")" | awk '{print $1}'); done
while IFS= read -r -d '' f; do
    sums["./dsi/${f#"$WORK/dsi/"}"]=$(md5sum <"$f" | awk '{print $1}')
done < <(find "$WORK/dsi" -type f -print0)
{
    while IFS= read -r line; do
        path=${line#*  }
        if [[ -n ${sums[$path]:-} ]]; then
            printf '%s  %s\n' "${sums[$path]}" "$path"
            unset "sums[$path]"
        else
            printf '%s\n' "$line"
        fi
    done <"$WORK/orig/md5sum.txt"
    for path in "${!sums[@]}"; do printf '%s  %s\n' "${sums[$path]}" "$path"; done | LC_ALL=C sort -k2
} >"$WORK/new/md5sum.txt"
maps+=(-map "$WORK/new/md5sum.txt" /md5sum.txt)

# --------------------------------------------------------------- write ISO ----
rm -f -- "$OUT"
log_step "writing $OUT"
xorriso -indev "$IN" -outdev "$OUT" -boot_image any replay \
    "${maps[@]}" \
    -chown_r 0 /dsi /install.amd/initrd-dsi.gz -- -chgrp_r 0 /dsi /install.amd/initrd-dsi.gz -- \
    -chmod_r go-w /dsi -- -chmod 0600 /dsi/dsi.conf -- \
    >"$WORK/xorriso.log" 2>&1 || {
    tail -n 20 "$WORK/xorriso.log" >&2
    die "xorriso failed"
}
xorriso -indev "$OUT" -report_el_torito plain 2>/dev/null | sed -n 's/^El Torito boot img *: */boot image: /p' >&2 || true
sha256sum "$OUT" | sed "s|  .*|  ${OUT##*/}|" >"$OUT.sha256"
cp "$WORK/dsi/BUILD-INFO" "$OUT.BUILD-INFO"
log_ok "created $OUT ($(du -h "$OUT" | cut -f1)), mode $MODE, profile $DSI_PROFILE_RESOLVED"
log_info "checksum: $OUT.sha256; build info: $OUT.BUILD-INFO"
if [[ $MODE == vm-test-destructive ]]; then
    log_warn "VM TEST medium: boots straight into an installation that erases /dev/vda. Never write it to USB."
else
    log_info "write to USB with: sudo installer/write-usb.sh $OUT /dev/sdX   (asks for confirmation)"
fi
