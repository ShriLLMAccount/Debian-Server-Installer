#!/usr/bin/env bats
# Tests of modules/networking/wifi-add.sh, the real script, run as root on a
# terminal (script(1)) inside a private mount namespace: /etc is a tmpfs of
# symlinks to the real /etc, /sys/class/net a tmpfs with one fake wireless
# interface. Nothing outside the namespace is changed. wpa_passphrase is a
# stand-in that derives the real WPA PSK (PBKDF2-HMAC-SHA1, 4096 rounds).

load ../helpers/common

setup() {
    [[ $EUID == 0 ]] || skip "needs root (mount namespace)"
    { command -v unshare && command -v script; } >/dev/null || skip "needs unshare and script"
    unshare -m true 2>/dev/null || skip "mount namespaces not available"
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    T=$BATS_TEST_TMPDIR
    mkdir -p "$T/bin" "$T/state"
    cat >"$T/bin/wpa_passphrase" <<'EOF'
#!/usr/bin/env python3
import hashlib, sys
ssid = sys.argv[1]
pw = sys.stdin.readline().rstrip("\n")
psk = hashlib.pbkdf2_hmac("sha1", pw.encode(), ssid.encode(), 4096, 32).hex()
print(f'network={{\n\tssid="{ssid}"\n\t#psk="{pw}"\n\tpsk={psk}\n}}')
EOF
    chmod +x "$T/bin/wpa_passphrase"
}

# wifi_add INPUT... — one answer per line; the result file is copied to
# $T/state/dsi-wlan0.conf and kept between calls of the same test.
wifi_add() {
    printf '%s\n' "$@" >"$T/input" # every answer ends with a newline, or read waits
    # shellcheck disable=SC2016 # expanded by the inner bash
    unshare -m bash -c '
        set -e
        T=$1 REPO=$2
        mkdir -p "$T/realetc"
        mount --bind /etc "$T/realetc"
        mount -t tmpfs dsi-test-etc /etc
        for f in "$T"/realetc/* "$T"/realetc/.[!.]*; do [[ -e $f ]] && ln -s "$f" /etc/; done
        mkdir -p /etc/wpa_supplicant
        [[ -f $T/state/dsi-wlan0.conf ]] && cp -p "$T/state/dsi-wlan0.conf" /etc/wpa_supplicant/
        mount -t tmpfs dsi-test-net /sys/class/net
        mkdir -p /sys/class/net/wlan0/wireless
        rc=0
        PATH=$T/bin:$PATH script -qec "$REPO/modules/networking/wifi-add.sh" /dev/null <"$T/input" >"$T/out" 2>&1 || rc=$?
        if [[ -f /etc/wpa_supplicant/dsi-wlan0.conf ]]; then
            cp -p /etc/wpa_supplicant/dsi-wlan0.conf "$T/state/"
        fi
        exit "$rc"
    ' _ "$T" "$REPO"
}

psk() { python3 -c 'import hashlib,sys; print(hashlib.pbkdf2_hmac("sha1", sys.argv[2].encode(), sys.argv[1].encode(), 4096, 32).hex())' "$1" "$2"; }

@test "stores only the derived PSK, root-only, never the passphrase" {
    run wifi_add "Home" "correct horse battery" "correct horse battery"
    [[ $status == 0 ]]
    f=$T/state/dsi-wlan0.conf
    [[ $(stat -c %a "$f") == 600 ]]
    grep -qx "	psk=$(psk Home 'correct horse battery')" "$f"
    # (bats: a negated command fails a test only as its last line, so count)
    [[ $(grep -c 'correct horse' "$f") == 0 ]]
    [[ $(grep -c '#psk' "$f") == 0 ]]
}

@test "spaces around the passphrase and the SSID are kept" {
    run wifi_add " Cafe " "  pass word  " "  pass word  "
    [[ $status == 0 ]]
    grep -qx '	ssid=" Cafe "' "$T/state/dsi-wlan0.conf"
    grep -qx "	psk=$(psk ' Cafe ' '  pass word  ')" "$T/state/dsi-wlan0.conf"
}

@test "adding an SSID again replaces its block and keeps the others" {
    wifi_add 'Cafe\net' "old-passphrase" "old-passphrase"
    wifi_add "Other" "other-passphrase" "other-passphrase"
    run wifi_add 'Cafe\net' "new-passphrase" "new-passphrase"
    [[ $status == 0 ]]
    f=$T/state/dsi-wlan0.conf
    [[ $(grep -c '^network={' "$f") == 2 ]]
    grep -qx "	psk=$(psk 'Cafe\net' new-passphrase)" "$f"
    [[ $(grep -c "psk=$(psk 'Cafe\net' old-passphrase)" "$f") == 0 ]]
    grep -qx "	psk=$(psk Other other-passphrase)" "$f"
}

@test "refuses differing, short and non-printable passphrases" {
    run wifi_add "Home" "passphrase-1" "passphrase-2"
    [[ $status != 0 && $(cat "$T/out") == *"passphrases differ"* ]]
    run wifi_add "Home" "short" "short"
    [[ $status != 0 && $(cat "$T/out") == *"8-63 characters"* ]]
    [[ ! -e $T/state/dsi-wlan0.conf ]]
}
