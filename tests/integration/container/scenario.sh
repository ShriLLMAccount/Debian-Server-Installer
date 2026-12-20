#!/bin/bash
# scenario.sh NAME — container-tier integration scenarios (ADR-014).
#
# Runs INSIDE a disposable Debian 13 container (see tests/integration/
# container.bats), as root, against the container's own filesystem in live
# mode (no --root). Real: bash, coreutils, dpkg-query, useradd, Python 3.13,
# every file DSI writes. Stubbed: apt-get/apt-cache (no network), systemctl
# (no running systemd). Hardware: simulated sysfs from tests/fixtures.
# /etc/hosts and /etc/hostname are Docker bind mounts, so host name
# management is tested in the alt-root scenario instead.
set -Euo pipefail
export LC_ALL=C NO_COLOR=1
SRC=/src
FAILS=0

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    FAILS=$((FAILS + 1))
}
check() { # check DESCRIPTION CMD...
    local d=$1
    shift
    if "$@"; then printf 'ok: %s\n' "$d"; else fail "$d"; fi
}
has() { grep -q -- "$1" "$2" 2>/dev/null; }
hasnt() { ! grep -q -- "$1" "$2" 2>/dev/null; }
contains() { [[ $1 == *"$2"* ]]; }

setup() { # setup MACHINE PROFILE
    local machine=$1 profile=$2
    mkdir -p /usr/local/stub-bin
    cp "$SRC"/tests/integration/container/stubs/* /usr/local/stub-bin/
    export PATH=/usr/local/stub-bin:$PATH
    : >/var/log/stub-calls.log
    # Unit files that the systemd package would provide on a real system.
    local u
    mkdir -p /usr/lib/systemd/system
    for u in sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target; do
        printf '[Unit]\nDescription=%s\n' "$u" >"/usr/lib/systemd/system/$u"
    done
    printf '[Unit]\nDescription=timesyncd\n[Service]\nExecStart=/bin/true\n[Install]\nWantedBy=sysinit.target\n' \
        >/usr/lib/systemd/system/systemd-timesyncd.service
    # The python3 package provides /usr/bin/python3 on Debian; this image keeps
    # its interpreter in /usr/local/bin.
    [[ -e /usr/bin/python3 ]] || ln -s /usr/local/bin/python3 /usr/bin/python3
    "$SRC/bootstrap.sh" >/tmp/bootstrap.log 2>&1 || {
        cat /tmp/bootstrap.log >&2
        fail "bootstrap.sh"
        exit 1
    }
    python3 -I "$SRC/tests/fixtures/sysfs_fixtures.py" "$machine" /hw >/dev/null
    export DSI_SYSFS_ROOT=/hw
    install -d -m 0750 /etc/dsi
    install -m 0644 /keys/admin.pub /etc/dsi/admin_authorized_keys
    cat >/etc/dsi/dsi.conf <<EOF
DSI_PROFILE=$profile
BASE_HOSTNAME=srv
BASE_MANAGE_HOSTNAME=false
BASE_ADMIN_USER=alice
BASE_ADMIN_SSH_AUTHORIZED_KEYS_FILE=/etc/dsi/admin_authorized_keys
INSTALL_USER_FULLNAME="Alice Admin"
EOF
    chmod 0600 /etc/dsi/dsi.conf
}

# Checksums, modes, owners and link targets of every file under /etc,
# except the account databases (DSI creates the admin user and keeps it).
etc_snapshot() {
    find /etc -xdev \( -path /etc/passwd -o -path /etc/passwd- -o -path /etc/shadow -o -path /etc/shadow- \
        -o -path /etc/group -o -path /etc/group- -o -path /etc/gshadow -o -path /etc/gshadow- \
        -o -path /etc/subuid -o -path /etc/subgid -o -path /etc/subuid- -o -path /etc/subgid- \
        -o -path /etc/hosts -o -path /etc/hostname -o -path /etc/resolv.conf \) -prune -o -print0 |
        sort -z | while IFS= read -r -d '' f; do
        if [[ -L $f ]]; then
            printf '%s L %s\n' "$f" "$(readlink "$f")"
        elif [[ -f $f ]]; then
            printf '%s F %s %s\n' "$f" "$(stat -c '%a %u:%g' "$f")" "$(sha256sum <"$f" | cut -c1-16)"
        else
            printf '%s D %s\n' "$f" "$(stat -c '%a %u:%g' "$f")"
        fi
    done
}

no_temp_leftovers() { [[ -z $(find / -xdev -name '.dsi-new.*' 2>/dev/null) && -z $(find /tmp -maxdepth 1 -name 'dsi.*') ]]; }

forbidden_never_called() {
    local log=/var/log/stub-calls.log
    # Package installation is fine; executing these tools is not.
    hasnt '^EXEC tailscale up' "$log" && hasnt '^EXEC stress-ng' "$log" && hasnt '^EXEC efibootmgr' "$log" &&
        ! grep -Eq '^apt-get .*( |^)(upgrade|dist-upgrade|full-upgrade)( |$)' "$log"
}
not_contains() { [[ $1 != *"$2"* ]]; }
nonzero() { [[ $1 != 0 ]]; }
newest_run() { find /var/lib/dsi/runs -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tail -n1; }
oldest_run() { find /var/lib/dsi/runs -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | head -n1; }
no_unit_state_left() { [[ -z $(find /var/lib/stub-systemd -name 'dsi-*' -o -name '*.target.masked' -o -name 'tlp*' -o -name 'mbpfan*') ]]; }

dsi() { /usr/local/sbin/dsi "$@"; }
ALL_MODULES="base networking ssh firewall updates tailscale headless power cooling battery gpu monitoring diagnostics containers"

# ---------------------------------------------------------------- scenarios

scenario_fresh() {
    setup macbookpro11-5 macbookpro11-5
    local out rc=0
    out=$(dsi apply 2>&1) || rc=$?
    printf '%s\n' "$out" | sed -n '/^Summary:/,$p'
    check "apply succeeds" test "$rc" = 0
    for m in base ssh firewall updates headless power cooling monitoring diagnostics; do
        check "$m ok (changed)" contains "$out" "$(printf '  %-12s ok (changed)' "$m")"
    done
    check "battery skipped (SMC opt-in)" contains "$out" "battery      skipped"
    check "tailscale disabled by default" contains "$out" "tailscale    disabled"
    check "containers disabled by default" contains "$out" "containers   disabled"
    check "admin user created" getent passwd alice
    check "admin keys in managed block" has "BEGIN DSI admin-keys" /home/alice/.ssh/authorized_keys
    check "authorized_keys owned by alice, 0600" test "$(stat -c '%U %a' /home/alice/.ssh/authorized_keys)" = "alice 600"
    check "sshd: password auth off (key present)" has '^PasswordAuthentication no' /etc/ssh/sshd_config.d/20-dsi.conf
    check "sshd: root login off" has '^PermitRootLogin no' /etc/ssh/sshd_config.d/20-dsi.conf
    check "firewall table written" has 'table inet dsi_filter' /etc/dsi/firewall.nft
    check "firewall allows SSH" has 'tcp dport 22' /etc/dsi/firewall.nft
    check "lid switch ignored" has '^HandleLidSwitch=ignore' /etc/systemd/logind.conf.d/50-dsi-headless.conf
    check "turbo off via TLP" has '^CPU_BOOST_ON_AC=0' /etc/tlp.d/50-dsi-power.conf
    check "mbpfan reference values" has 'min_fan1_speed = 3000' /etc/mbpfan.conf
    check "mbpfan max fan2" has 'max_fan2_speed = 5700' /etc/mbpfan.conf
    check "mbpfan temps 50/65/80" bash -c "grep -q 'low_temp = 50' /etc/mbpfan.conf && grep -q 'high_temp = 65' /etc/mbpfan.conf && grep -q 'max_temp = 80' /etc/mbpfan.conf"
    check "sysmon timer enabled" test -e /var/lib/stub-systemd/dsi-sysmon.timer.enabled
    check "RAPL logger enabled (Intel RAPL present)" test -e /var/lib/stub-systemd/dsi-rapl-logger.service.enabled
    check "sleep targets masked" test -e /var/lib/stub-systemd/suspend.target.masked
    check "python tools runnable" /usr/local/sbin/dsi-sysmon show
    check "packages installed without recommends" has 'install -y --no-install-recommends' /var/log/stub-calls.log
    check "no forbidden commands" forbidden_never_called
    check "no temporary leftovers" no_temp_leftovers
    check "config file still 0600" test "$(stat -c %a /etc/dsi/dsi.conf)" = 600
    check "no world-writable files created" test -z "$(find /etc /usr/local /var/lib/dsi -xdev -perm -0002 ! -type l 2>/dev/null)"
    # power/diagnostics verification reads live runtime state (no_turbo set by
    # a running TLP) and real binaries: only meaningful on a real system (VM tier).
    check "verify passes (file-based modules)" dsi verify base ssh firewall updates headless cooling gpu monitoring
}

scenario_idempotent() {
    setup macbookpro11-5 macbookpro11-5
    dsi apply >/dev/null 2>&1 || fail "first apply"
    local out rc=0 run
    out=$(dsi apply 2>&1) || rc=$?
    check "second apply succeeds" test "$rc" = 0
    check "second apply changes nothing" not_contains "$out" "(changed)"
    run=$(newest_run)
    check "second run journals no writes" bash -c "! grep -qP '\t(write|remove|symlink|unit_enable|unit_disable|unit_mask)\t' /var/lib/dsi/runs/$run/journal.tsv"
}

scenario_remove() {
    setup macbookpro11-5 macbookpro11-5
    etc_snapshot >/tmp/before
    dsi apply >/dev/null 2>&1 || fail "apply"
    # shellcheck disable=SC2086
    dsi --yes remove $ALL_MODULES >/tmp/remove.log 2>&1 || {
        cat /tmp/remove.log >&2
        fail "remove"
    }
    etc_snapshot >/tmp/after
    check "/etc identical to the pre-DSI state after remove" diff -u /tmp/before /tmp/after
    check "units no longer enabled or masked" no_unit_state_left
    check "packages kept and reported" has 'were kept' /tmp/remove.log
}

scenario_rollback() {
    setup macbookpro11-5 macbookpro11-5
    dsi apply >/dev/null 2>&1 || fail "apply 1"
    etc_snapshot >/tmp/after1
    printf 'SSH_PORT=2222\nCOOLING_MBPFAN_LOW_TEMP=55\nHEADLESS_LID_SWITCH=lock\n' >>/etc/dsi/dsi.conf
    etc_snapshot >/tmp/after1b # includes the edited dsi.conf
    dsi apply >/dev/null 2>&1 || fail "apply 2"
    check "change applied" has 'Port 2222' /etc/ssh/sshd_config.d/20-dsi.conf
    dsi --yes rollback --last >/tmp/rb.log 2>&1 || {
        cat /tmp/rb.log >&2
        fail "rollback"
    }
    etc_snapshot >/tmp/after-rb
    check "rollback restores the state after the first apply" diff -u /tmp/after1b /tmp/after-rb
    check "rolled-back run marked" bash -c 'grep -l rolled-back /var/lib/dsi/runs/*/status | grep -q .'
}

scenario_interrupted() {
    setup macbookpro11-5 macbookpro11-5
    STUB_APT_SLEEP=60 setsid /usr/local/sbin/dsi apply >/tmp/int.log 2>&1 &
    local pid=$! i
    for ((i = 0; i < 100; i++)); do
        grep -q 'apt-get install' /var/log/stub-calls.log && break
        sleep 0.2
    done
    sleep 0.5
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid"
    wait "$pid" 2>/dev/null
    local first
    first=$(oldest_run)
    check "killed run left as running" test "$(cat "/var/lib/dsi/runs/$first/status")" = running
    check "no half-written files after SIGKILL" no_temp_leftovers_but_tmp
    local out rc=0
    out=$(dsi apply 2>&1) || rc=$?
    check "next apply detects the interrupted run" contains "$out" "incomplete earlier run(s): $first"
    check "next apply converges" test "$rc" = 0
    check "interrupted run marked" test "$(cat "/var/lib/dsi/runs/$first/status")" = interrupted
}
no_temp_leftovers_but_tmp() { [[ -z $(find / -xdev -name '.dsi-new.*' 2>/dev/null) ]]; }

scenario_generic() {
    setup qemu-vm generic-x86_64
    local out rc=0
    out=$(dsi apply 2>&1) || rc=$?
    printf '%s\n' "$out" | sed -n '/^Summary:/,$p'
    check "apply succeeds on a VM" test "$rc" = 0
    check "cooling disabled on generic" contains "$out" "cooling      disabled"
    check "battery skipped without battery" contains "$out" "battery      skipped"
    check "no mbpfan installed" hasnt 'mbpfan' /var/log/stub-calls.log
    check "no RAPL logger without RAPL" test ! -e /etc/systemd/system/dsi-rapl-logger.service
    check "verify passes (file-based modules)" dsi verify base ssh firewall updates headless gpu monitoring
}

scenario_thinkpad_battery() {
    setup thinkpad-amd generic-x86_64
    printf 'BATTERY_CHARGE_STOP=80\nBATTERY_CHARGE_START=70\n' >>/etc/dsi/dsi.conf
    dsi apply battery >/tmp/b.log 2>&1 || {
        cat /tmp/b.log >&2
        fail "battery apply"
    }
    check "threshold written (simulated sysfs)" test "$(cat /hw/sys/class/power_supply/BAT0/charge_control_end_threshold)" = 80
    check "start threshold written" test "$(cat /hw/sys/class/power_supply/BAT0/charge_control_start_threshold)" = 70
    check "threshold service enabled" test -e /var/lib/stub-systemd/dsi-battery-threshold.service.enabled
    dsi --yes remove battery >/tmp/br.log 2>&1 || fail "battery remove"
    check "original threshold restored" test "$(cat /hw/sys/class/power_supply/BAT0/charge_control_end_threshold)" = 100
}

scenario_firstboot() {
    setup macbookpro11-5 macbookpro11-5
    local rc=0
    dsi apply --unattended --yes --firstboot --config /etc/dsi/dsi.conf >/tmp/fb.log 2>&1 || rc=$?
    check "first-boot provisioning succeeds" test "$rc" = 0
    check "firstboot.done written" has '^success' /var/lib/dsi/firstboot.done
}

scenario_unsupported_os() {
    setup macbookpro11-5 macbookpro11-5
    cp /etc/os-release /tmp/os-release.bak
    rm -f /etc/os-release
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >/etc/os-release
    local out rc=0
    out=$(dsi apply 2>&1) || rc=$?
    check "apply refuses a non-Debian-13 system" nonzero "$rc"
    check "refusal explains why" contains "$out" "supports Debian 13"
    check "nothing installed" hasnt 'apt-get install' /var/log/stub-calls.log
    check "plan still works" bash -c '/usr/local/sbin/dsi plan >/dev/null 2>&1'
}

scenario_altroot() {
    # Host name and account handling against an alternate root (Docker bind-
    # mounts /etc/hosts and /etc/hostname in the container itself).
    setup macbookpro11-5 macbookpro11-5
    local T=/target
    mkdir -p "$T/etc" "$T/home"
    cp /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/os-release /etc/login.defs "$T/etc/"
    printf '127.0.0.1\tlocalhost\n::1\tlocalhost ip6-localhost\n' >"$T/etc/hosts"
    printf 'oldname\n' >"$T/etc/hostname"
    mkdir -p "$T/etc/dsi"
    cp /etc/dsi/admin_authorized_keys "$T/etc/dsi/"
    local rc=0
    /usr/local/sbin/dsi --root "$T" --yes -c /etc/dsi/dsi.conf -s BASE_MANAGE_HOSTNAME=true apply base >/tmp/alt.log 2>&1 || rc=$?
    [[ $rc == 0 ]] || cat /tmp/alt.log >&2
    check "alt-root base apply succeeds" test "$rc" = 0
    check "hostname written" test "$(cat "$T/etc/hostname")" = srv
    check "hosts entry managed" has '127.0.1.1' "$T/etc/hosts"
    check "localhost kept" has '^127.0.0.1' "$T/etc/hosts"
    check "user created in target only" bash -c "grep -q '^alice:' $T/etc/passwd && ! grep -q '^alice:' /etc/passwd"
    check "host /etc/hostname untouched" hasnt '^srv$' /etc/hostname
}

wait_reverted() { # wait_reverted RUN_ID SECONDS — the automatic revert has run
    local i
    for ((i = 0; i < $2; i++)); do
        [[ -e /var/lib/dsi/runs/$1/remote-changes-reverted ]] && return 0
        sleep 1
    done
    return 1
}

scenario_remote() {
    # Remote-session safety net (ssh and firewall are MODULE_REMOTE_RISK).
    # The environment has no SSH_* variables, as after sudo's env_reset, so
    # detection must come from the sshd ancestor process: a copy of bash
    # named sshd-session plays the SSH daemon's session process.
    setup macbookpro11-5 macbookpro11-5
    unset SSH_CONNECTION SSH_CLIENT SSH_TTY
    cp /bin/bash /usr/local/bin/sshd-session
    printf 'FIREWALL_CONFIRM_TIMEOUT=30\n' >>/etc/dsi/dsi.conf
    # "; true" stops bash from exec'ing the last command, so sshd-session
    # stays an ancestor as the real one does.
    remote() { /usr/local/bin/sshd-session -c "$*; true" </dev/null; }
    local rc=0 run

    remote /usr/local/sbin/dsi --unattended apply >/tmp/r1.log 2>&1 || rc=$?
    check "unconfirmed remote apply exits 0" test "$rc" = 0
    check "remote session detected without SSH_* variables" has 'remote (SSH) session' /tmp/r1.log
    check "ssh skipped without confirmation" grep -Eq '^ +ssh +skipped' /tmp/r1.log
    check "firewall skipped without confirmation" grep -Eq '^ +firewall +skipped' /tmp/r1.log
    check "sshd drop-in not written" test ! -e /etc/ssh/sshd_config.d/20-dsi.conf
    check "firewall not written" test ! -e /etc/dsi/firewall.nft
    check "other modules applied" test -e /etc/mbpfan.conf
    check "no revert armed when nothing risky changed" test ! -e "/var/lib/dsi/runs/$(newest_run)/revert-scheduled"

    rc=0
    remote /usr/local/sbin/dsi --yes --unattended apply >/tmp/r2.log 2>&1 || rc=$?
    run=$(newest_run)
    check "confirmed remote apply exits 0" test "$rc" = 0
    check "ssh applied" test -e /etc/ssh/sshd_config.d/20-dsi.conf
    check "firewall applied" test -e /etc/dsi/firewall.nft
    check "automatic revert armed" test -e "/var/lib/dsi/runs/$run/revert-scheduled"
    check "operator told how to confirm" has 'dsi confirm' /tmp/r2.log
    check "unconfirmed run is reverted after the timeout" wait_reverted "$run" 90
    check "run status records the revert" grep -Eqx '(partially-)?rolled-back' "/var/lib/dsi/runs/$run/status"
    check "revert recorded per module" grep -qx ssh "/var/lib/dsi/runs/$run/rolled-back-modules"
    check "sshd drop-in reverted" test ! -e /etc/ssh/sshd_config.d/20-dsi.conf
    check "firewall reverted" test ! -e /etc/dsi/firewall.nft
    check "non-risky modules not reverted" test -e /etc/mbpfan.conf

    rc=0
    remote /usr/local/sbin/dsi --yes apply >/tmp/r3.log 2>&1 || rc=$?
    run=$(newest_run)
    check "re-apply exits 0" test "$rc" = 0
    check "revert armed again" test -e "/var/lib/dsi/runs/$run/revert-scheduled"
    remote /usr/local/sbin/dsi confirm >/tmp/r4.log 2>&1
    check "confirm acknowledged" has "confirmed run $run" /tmp/r4.log
    sleep 40
    check "confirmed run is not reverted" test ! -e "/var/lib/dsi/runs/$run/rolled-back-modules"
    check "confirmed sshd drop-in kept" test -e /etc/ssh/sshd_config.d/20-dsi.conf

    # Local session: no prompt, no revert. First boot: never a revert.
    printf 'SSH_MAX_AUTH_TRIES=3\n' >>/etc/dsi/dsi.conf
    dsi apply ssh >/tmp/r5.log 2>&1
    check "local apply arms no revert" test ! -e "/var/lib/dsi/runs/$(newest_run)/revert-scheduled"
    printf 'SSH_MAX_AUTH_TRIES=5\n' >>/etc/dsi/dsi.conf
    remote /usr/local/sbin/dsi --unattended --yes --firstboot apply ssh >/tmp/r6.log 2>&1
    check "first-boot apply arms no revert" test ! -e "/var/lib/dsi/runs/$(newest_run)/revert-scheduled"
    check "first-boot apply is not prompted" hasnt 'remote (SSH) session' /tmp/r6.log
    check "no forbidden tools executed" forbidden_never_called
}

name=${1:?usage: scenario.sh NAME}
declare -F "scenario_$name" >/dev/null || {
    echo "unknown scenario $name" >&2
    exit 2
}
"scenario_$name"
if ((FAILS > 0)); then
    printf '%d check(s) failed in scenario %s\n' "$FAILS" "$name" >&2
    exit 1
fi
printf 'scenario %s: all checks passed\n' "$name"
