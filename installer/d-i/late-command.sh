#!/bin/sh
# late-command.sh — runs INSIDE the Debian installer (busybox sh) after the
# base system is installed to /target. Copies DSI and its configuration into
# the new system and enables first-boot provisioning.
#
# Media layout (created by installer/build-iso.sh):
#   /cdrom/dsi/repo/              DSI repository snapshot
#   /cdrom/dsi/dsi.conf           configuration for /etc/dsi/dsi.conf
#   /cdrom/dsi/authorized_keys    validated admin SSH public keys (optional)
#   /cdrom/dsi/BUILD-INFO         build metadata
set -e

SRC=/cdrom/dsi
T=/target
DEST=/opt/debian-server-installer
BEGIN="# BEGIN DSI admin-keys (managed by debian-server-installer; do not edit inside)"
END="# END DSI admin-keys"

log() {
	echo "dsi-late: $*" >&2
	logger -t dsi-late "$*" 2>/dev/null || true
}

[ -d "$SRC/repo" ] || {
	log "missing $SRC/repo on the installation medium"
	exit 1
}

conf_get() {
	sed -n "s/^$1=[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\}\$/\1/p" "$SRC/dsi.conf" | tail -n1
}

log "copying DSI to $DEST"
rm -rf "$T$DEST"
mkdir -p "$T$DEST"
cp -a "$SRC/repo/." "$T$DEST/"
chown -R 0:0 "$T$DEST"
chmod -R go-w "$T$DEST"
mkdir -p "$T/usr/local/sbin"
ln -sf "$DEST/bin/dsi" "$T/usr/local/sbin/dsi"

mkdir -p "$T/etc/dsi"
chmod 0750 "$T/etc/dsi"
cp "$SRC/dsi.conf" "$T/etc/dsi/dsi.conf"
chmod 0600 "$T/etc/dsi/dsi.conf"

user=$(conf_get BASE_ADMIN_USER)
if [ -s "$SRC/authorized_keys" ]; then
	cp "$SRC/authorized_keys" "$T/etc/dsi/admin_authorized_keys"
	chmod 0644 "$T/etc/dsi/admin_authorized_keys"
	# Install the keys for the admin user now, in the base module's managed
	# block format, so SSH works even if first-boot provisioning fails.
	entry=$(awk -F: -v u="$user" '$1 == u { print $3 ":" $4 ":" $6 }' "$T/etc/passwd")
	if [ -n "$entry" ]; then
		uid=${entry%%:*}
		rest=${entry#*:}
		gid=${rest%%:*}
		home=${rest#*:}
		mkdir -p "$T$home/.ssh"
		{
			echo "$BEGIN"
			cat "$SRC/authorized_keys"
			echo "$END"
		} >"$T$home/.ssh/authorized_keys"
		chmod 0700 "$T$home/.ssh"
		chmod 0600 "$T$home/.ssh/authorized_keys"
		chown -R "$uid:$gid" "$T$home/.ssh"
		log "installed SSH keys for $user"
	else
		log "admin user '$user' not found in /target/etc/passwd; keys not installed"
	fi
fi

mkdir -p "$T/var/lib/dsi"
chmod 0750 "$T/var/lib/dsi"
cp "$SRC/BUILD-INFO" "$T/var/lib/dsi/installed-from.txt" 2>/dev/null || true

if [ "$(conf_get INSTALL_FIRSTBOOT_PROVISION)" != false ]; then
	cp "$T$DEST/services/dsi-firstboot.service" "$T/etc/systemd/system/dsi-firstboot.service"
	chmod 0644 "$T/etc/systemd/system/dsi-firstboot.service"
	in-target systemctl enable dsi-firstboot.service
	log "first-boot provisioning enabled"
else
	log "first-boot provisioning disabled (INSTALL_FIRSTBOOT_PROVISION=false); run 'sudo dsi apply' later"
fi
log "done"
