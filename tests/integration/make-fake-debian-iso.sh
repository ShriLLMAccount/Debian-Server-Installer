#!/usr/bin/env bash
# make-fake-debian-iso.sh OUT.iso — build a small ISO with the layout and boot
# records of a Debian 13 amd64 netinst (isolinux + GRUB EFI image, hybrid
# MBR/GPT), but dummy kernel/initrd. Used to test installer/build-iso.sh
# without downloading Debian media. It does not boot an installer.
set -Eeuo pipefail
out=${1:?usage: $0 OUT.iso}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
t=$work/tree
mkdir -p "$t/.disk" "$t/install.amd" "$t/isolinux" "$t/boot/grub" "$t/EFI/boot" "$t/pool/main"
printf 'Debian GNU/Linux 13.2.0 "Trixie" - Official amd64 NETINST with firmware 20261115-10:00\n' >"$t/.disk/info"
printf 'dummy kernel\n' >"$t/install.amd/vmlinuz"
(cd "$work" && mkdir -p ird && printf 'x\n' >ird/init && cd ird && find . | cpio --quiet -o -H newc) | gzip -9n >"$t/install.amd/initrd.gz"
first_file() {
    local f
    for f in "$@"; do [[ -f $f ]] && printf '%s' "$f" && return 0; done
    return 0
}
isolinux_bin=$(first_file /usr/lib/ISOLINUX/isolinux.bin /usr/lib/syslinux/isolinux.bin)
mbr=$(first_file /usr/lib/ISOLINUX/isohdpfx.bin /usr/lib/syslinux/mbr/isohdpfx.bin)
ldlinux=$(first_file /usr/lib/syslinux/modules/bios/ldlinux.c32)
[[ -n $isolinux_bin && -n $mbr ]] || {
    echo "isolinux not installed (apt-get install isolinux syslinux-common)" >&2
    exit 2
}
cp "$isolinux_bin" "$t/isolinux/isolinux.bin"
[[ -n $ldlinux ]] && cp "$ldlinux" "$t/isolinux/ldlinux.c32"
cat >"$t/isolinux/isolinux.cfg" <<'EOF'
# D-I config version 2.0
# search path for the c32 support libraries (libcom32, libutil etc.)
path
include menu.cfg
default vesamenu.c32
prompt 0
timeout 0
EOF
cat >"$t/isolinux/menu.cfg" <<'EOF'
menu hshift 4
menu width 70
menu title Debian GNU/Linux installer menu (BIOS mode)
include stdmenu.cfg
include gtk.cfg
include txt.cfg
include spkgtk.cfg
EOF
# As on Debian 13 media: the speech-synthesis entry auto-starts after 30 s.
cat >"$t/isolinux/spkgtk.cfg" <<'EOF'
label installspk
	menu label Install with ^speech synthesis
	kernel /install.amd/vmlinuz
	append vga=788 initrd=/install.amd/gtk/initrd.gz speakup.synth=soft --- quiet
# timeout to speech-enabled install
timeout 300
ontimeout /install.amd/vmlinuz vga=788 initrd=/install.amd/gtk/initrd.gz speakup.synth=soft --- quiet
menu autoboot Press a key, otherwise speech synthesis will be started in # second{,s}...
EOF
printf 'menu background splash.png\n' >"$t/isolinux/stdmenu.cfg"
cat >"$t/isolinux/gtk.cfg" <<'EOF'
default installgui
label installgui
	menu label ^Graphical install
	menu default
	kernel /install.amd/vmlinuz
	append vga=788 initrd=/install.amd/gtk/initrd.gz --- quiet
EOF
cat >"$t/isolinux/txt.cfg" <<'EOF'
label install
	menu label ^Install
	kernel /install.amd/vmlinuz
	append vga=788 initrd=/install.amd/initrd.gz --- quiet
EOF
cat >"$t/boot/grub/grub.cfg" <<'EOF'
if [ x$feature_default_font_path = xy ] ; then
   font=unicode
else
   font=$prefix/font.pf2
fi
insmod gfxterm
menuentry --hotkey=g 'Graphical install' {
    set background_color=black
    linux    /install.amd/vmlinuz vga=788 --- quiet
    initrd   /install.amd/gtk/initrd.gz
}
menuentry --hotkey=i 'Install' {
    set background_color=black
    linux    /install.amd/vmlinuz vga=788 --- quiet
    initrd   /install.amd/initrd.gz
}
EOF
printf 'dummy efi loader\n' >"$t/EFI/boot/bootx64.efi"
# A small FAT EFI system image like Debian's boot/grub/efi.img.
truncate -s 2M "$t/boot/grub/efi.img"
mkfs.vfat -n EFI "$t/boot/grub/efi.img" >/dev/null
mmd -i "$t/boot/grub/efi.img" ::/EFI ::/EFI/boot
mcopy -i "$t/boot/grub/efi.img" "$t/EFI/boot/bootx64.efi" ::/EFI/boot/bootx64.efi
(cd "$t" && find . -type f ! -name md5sum.txt ! -path './isolinux/*' -print0 | LC_ALL=C sort -z | xargs -0 md5sum) >"$t/md5sum.txt"
xorriso -as mkisofs -quiet -r -V 'Debian 13.2.0 amd64 n' -o "$out" -J -joliet-long \
    -isohybrid-mbr "$mbr" -b isolinux/isolinux.bin -c isolinux/boot.cat \
    -boot-load-size 4 -boot-info-table -no-emul-boot \
    -eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat \
    "$t" 2>/dev/null
echo "$out"
