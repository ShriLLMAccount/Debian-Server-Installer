#!/usr/bin/env bats
# Unit tests for lib/validate.sh: every input that reaches a privileged
# command, a config file or the installer is validated by these functions.

load ../helpers/common
load ../helpers/lib

setup() { dsi_lib_load; }

# ok TYPE VALUE... — each value must validate; bad TYPE VALUE... — each must fail.
ok() {
    local t=$1 v
    shift
    for v in "$@"; do
        validate_type "$t" "$v" || {
            echo "expected valid $t: '$v' ($VALIDATE_ERR)" >&2
            return 1
        }
    done
}
bad() {
    local t=$1 v
    shift
    for v in "$@"; do
        if validate_type "$t" "$v"; then
            echo "expected INVALID $t: '$v'" >&2
            return 1
        fi
        [[ -n $VALIDATE_ERR ]] || {
            echo "no reason given for '$v'" >&2
            return 1
        }
    done
}

@test "hostname: RFC 1123 labels only" {
    ok hostname mbp-server a x1 "$(printf 'a%.0s' {1..63})"
    bad hostname "" -a a- A a_b a.b "a b" 'a;reboot' "$(printf 'a%.0s' {1..64})" $'a\nb'
    ok hostname_or_empty "" srv
}

@test "username: Debian-safe names, system accounts reserved" {
    ok username alice a_b-c "x$(printf '1%.0s' {1..31})"
    bad username root docker sshd Alice 1abc "a b" '-x' 'a$(id)' "x$(printf '1%.0s' {1..32})" ""
    ok username_or_empty "" bob
}

@test "disk: whole disks only, never partitions or arbitrary paths" {
    ok disk auto /dev/sda /dev/sdab /dev/vda /dev/nvme0n1 /dev/mmcblk0 \
        /dev/disk/by-id/usb-SanDisk_Cruzer_4C53-0:0 /dev/disk/by-path/pci-0000:00:1f.2-ata-1
    bad disk /dev/sda1 /dev/nvme0n1p1 /dev/mmcblk0p1 /dev/disk/by-id/ata-X-part1 /dev/../sda \
        '/dev/sda;reboot' sda /dev/loop0 /dev/dm-0 /etc/passwd "" '/dev/disk/by-id/a b'
}

@test "cidr lists: IPv4/IPv6 with bounded prefixes, or 'any'" {
    ok cidr_list any 192.168.1.0/24 "10.0.0.0/8 100.64.0.0/10" fd00::/8 "::1" 2001:db8::1/128
    bad cidr_list "" 10.0.0.0/33 300.1.1.1 fd00::/129 1::2::3 '10.0.0.0/8;' abc "10.0.0.0/8 any"
}

@test "IPv6: group count and '::' are checked; zone ids and leading-zero octets refused" {
    ok cidr_list :: ::/0 1:: 1:2:3:4:5:6:7:8 1:2:3:4:5:6:7:: ::1:2:3:4:5:6:7 fe80::/10 0.0.0.0/0
    bad cidr_list 1:2:3:4:5:6:7:8:9/64 :::/8 :1:: 1: 1:2:3:4:5:6:7 12345::1 fe80::1%eth0 \
        ::ffff:1.2.3.4 1.2.3.04/32 010.0.0.0/8 10.0.0.0/08
}

@test "ports and port lists" {
    ok port 1 22 65535
    bad port 0 65536 -1 22a ""
    ok portlist "" "22 80 1000-2000"
    bad portlist 0 65536 2000-1000 22,80 "80 x"
}

@test "integers: range-checked, leading zeros are decimal" {
    ok int:1:10 1 08 10
    bad int:1:10 0 11 -1 1e3 9999999999 " 5" ""
}

@test "canonical form: numbers in plain decimal, other types unchanged" {
    [[ $(validate_canonical port 022) == 22 ]]
    [[ $(validate_canonical port 0080) == 80 ]]
    [[ $(validate_canonical int:-1:60 -01) == -1 ]]
    [[ $(validate_canonical int:0:99 000) == 0 ]]
    [[ $(validate_canonical portlist "08080 0443 01000-02000") == "8080 443 1000-2000" ]]
    [[ $(validate_canonical portlist "") == "" ]]
    [[ $(validate_canonical proxy_url http://proxy:08080/) == http://proxy:8080/ ]]
    [[ $(validate_canonical proxy_url "http://[fd00::1]:03128") == "http://[fd00::1]:3128" ]]
    [[ $(validate_canonical proxy_url http://proxy.lan/) == http://proxy.lan/ ]]
    [[ $(validate_canonical hostname srv01) == srv01 ]]
}

@test "booleans: exactly true or false" {
    ok bool true false
    bad bool yes no True 1 0 ""
}

@test "absolute paths: no traversal, spaces or shell metacharacters" {
    ok abspath /etc/dsi/keys /usr/local/lib/dsi /a/b-c_d.e+f@g:h
    bad abspath relative ./x /etc/../shadow /a/./b "/a b" '/a;b' '/a$(id)' '/a`id`' ""
    ok abspath_or_empty "" /x
}

@test "proxy URL: plain http host[:port], no credentials or path" {
    ok proxy_url "" http://10.0.2.2:3128 http://proxy.lan/ "http://[fd00::1]:8080" http://proxy:08080
    bad proxy_url https://proxy:3128 http://user:pw@proxy:3128 http://proxy:0 http://proxy:99999 \
        http://proxy/path 'http://proxy;id' proxy:3128
}

@test "mirror host and host lists" {
    ok mirror_host deb.debian.org ftp.de.debian.org
    bad mirror_host "" 'deb.debian.org;reboot' http://deb.debian.org deb..org
    ok hostlist "" "0.debian.pool.ntp.org time.example"
    bad hostlist "a b_c" "ntp;x"
}

@test "password hash: SHA-512 or yescrypt only, never plain text" {
    ok password_hash "" \
        '$6$saltsalt$JcVDtuB6d1BHhCd5RPBh8g8xX/1CbY8EU2PN0MTaj2/Mypw4P./C6dN4j0HALhzBDTocyW1Jm.gYaTPjFGCV40'
    bad password_hash password '$1$abc$def' '$6$salt$short' "hunter2 "
}

@test "free text rejects quotes, backslashes, backticks, dollars and control characters" {
    ok text "Server Administrator" "Alice O-Neil, Ops"
    bad text 'a"b' "a'b" 'a\b' 'a`id`' 'a$HOME' $'a\nb' $'a\tb' "$(printf 'x%.0s' {1..201})"
}

@test "time zone, locale and keymap" {
    ok timezone Etc/UTC Europe/Berlin America/Argentina/Buenos_Aires
    bad timezone "" ../etc/passwd "Europe/Berlin;x" /etc/localtime
    ok locale en_US.UTF-8 C.UTF-8 de_DE.UTF-8
    bad locale en_US de_DE.ISO-8859-1 'en_US.UTF-8;x'
    ok keymap us gb de
    bad keymap "" US "us;x"
}

@test "interface names, fingerprints, sensors, package and module lists" {
    ok ifname auto eth0 enp0s25 wlp3s0
    bad ifname "" . .. "eth 0" 'eth0;x' abcdefghijklmnop
    ok fingerprint 2596A99EAAB33821893C0A79458CA832957F5868
    bad fingerprint 2596a99eaab33821893c0a79458ca832957f5868 2596A99E ""
    ok sensor auto none "label:TB0T" "chip:applesmc"
    bad sensor "" "label:" "label:a;b" "file:/etc/shadow"
    ok pkglist "" "htop smartmontools"
    bad pkglist "a" "Foo" "pkg;rm"
    ok module_list "" "base ssh"
    bad module_list "Base" "a;b"
}

@test "unknown schema types are rejected, not accepted" {
    bad no-such-type anything
}
