#!/usr/bin/env bats
# Unit tests (unit-mocked tier) for scripts/dsi-apple-smc-charge-limit.
# The SMC helper, systemctl and modprobe are replaced by stubs that record
# calls; no real SMC access happens.

load ../helpers/common

setup() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    W=$REPO/scripts/dsi-apple-smc-charge-limit
    T=$BATS_TEST_TMPDIR
    export DSI_SYSFS_ROOT=$T/root
    mkdir -p "$DSI_SYSFS_ROOT/sys/class/dmi/id" "$DSI_SYSFS_ROOT/sys/module/applesmc" \
        "$DSI_SYSFS_ROOT/sys/devices/platform/applesmc.768" "$T/bin" "$T/state" "$T/run"
    echo "Apple Inc." >"$DSI_SYSFS_ROOT/sys/class/dmi/id/sys_vendor"
    echo "MacBookPro11,5" >"$DSI_SYSFS_ROOT/sys/class/dmi/id/product_name"
    echo 0 >"$DSI_SYSFS_ROOT/sys/devices/platform/applesmc.768/fan1_manual"
    echo "100 100" >"$T/smc"           # simulated BCLM BFCL
    echo active >"$T/mbpfan"            # simulated mbpfan state
    : >"$T/calls"

    # Fake SMC helper: refuses to run while applesmc is "loaded".
    cat >"$T/tool" <<EOF
#!/bin/bash
echo "tool \$*" >>"$T/calls"
[[ -d "$DSI_SYSFS_ROOT/sys/module/applesmc" ]] && { echo "applesmc loaded" >&2; exit 1; }
[[ -e "$T/tool-fail" && \$1 != read ]] && exit 1
read -r b f <"$T/smc"
case \$1 in
  read) echo "BCLM=\$b BFCL=\$f" ;;
  set) echo "\$2 \$2" >"$T/smc"; echo "BCLM=\$2 BFCL=\$2" ;;
  reset) echo "100 100" >"$T/smc"; echo "BCLM=100 BFCL=100" ;;
esac
EOF
    chmod +x "$T/tool"
    sha256sum "$T/tool" >"$T/state/macbook-charge-limit.sha256"

    cat >"$T/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >>"$T/calls"
case \$1 in
  is-active) [[ \$(cat "$T/mbpfan") == active ]] ;;
  stop) echo inactive >"$T/mbpfan" ;;
  start) echo active >"$T/mbpfan" ;;
esac
EOF
    cat >"$T/bin/modprobe" <<EOF
#!/bin/bash
echo "modprobe \$*" >>"$T/calls"
if [[ \$1 == -r ]]; then
  [[ -e "$T/modprobe-busy" ]] && exit 1
  rmdir "$DSI_SYSFS_ROOT/sys/module/applesmc"
else
  mkdir -p "$DSI_SYSFS_ROOT/sys/module/applesmc"
fi
EOF
    chmod +x "$T/bin/systemctl" "$T/bin/modprobe"
    export PATH="$T/bin:$PATH"
    export DSI_SMC_TOOL=$T/tool DSI_SMC_STATE_DIR=$T/state DSI_SMC_LOCK_DIR=$T/run
    export DSI_SMC_TOOL_SUM=$T/state/macbook-charge-limit.sha256
    export DSI_SMC_CONF=$T/smc.conf
    printf 'ENABLE=true\nLIMIT=60\nALLOW_UNVALIDATED=false\n' >"$DSI_SMC_CONF"
}

assert_restored() {
    [ -d "$DSI_SYSFS_ROOT/sys/module/applesmc" ]
    [ "$(cat "$T/mbpfan")" = active ]
}

@test "apply writes 60, verifies, saves originals and restores applesmc + mbpfan" {
    run "$W" apply
    [ "$status" -eq 0 ]
    [ "$(cat "$T/smc")" = "60 60" ]
    grep -q '^BCLM=100$' "$T/state/apple-smc-original.env"
    grep -q '^BFCL=100$' "$T/state/apple-smc-original.env"
    grep -q 'modprobe -r applesmc' "$T/calls"
    refute_grep 'modprobe -f\|modprobe -rf\|--force' "$T/calls"
    assert_restored
}

@test "second apply does not write to the SMC" {
    "$W" apply
    : >"$T/calls"
    run "$W" apply
    [ "$status" -eq 0 ]
    [[ $output == *"already set"* ]]
    refute_grep 'tool set' "$T/calls"
    assert_restored
}

@test "originals are recorded once and not overwritten by later runs" {
    echo "80 80" >"$T/smc"
    "$W" apply
    printf 'ENABLE=true\nLIMIT=70\n' >"$DSI_SMC_CONF"
    "$W" apply
    grep -q '^BCLM=80$' "$T/state/apple-smc-original.env"
}

@test "restore writes the recorded original values" {
    echo "80 80" >"$T/smc"
    "$W" apply
    [ "$(cat "$T/smc")" = "60 60" ]
    run "$W" restore
    [ "$status" -eq 0 ]
    [ "$(cat "$T/smc")" = "80 80" ]
    assert_restored
}

@test "restore without originals resets to 100" {
    echo "60 60" >"$T/smc"
    run "$W" restore
    [ "$status" -eq 0 ]
    [ "$(cat "$T/smc")" = "100 100" ]
}

@test "helper failure still reloads applesmc and restarts mbpfan" {
    touch "$T/tool-fail"
    run "$W" apply
    [ "$status" -ne 0 ]
    [ "$(cat "$T/smc")" = "100 100" ]
    assert_restored
}

@test "applesmc in use: no forced unload, no write, mbpfan restarted" {
    touch "$T/modprobe-busy"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"cannot be unloaded safely"* ]]
    refute_grep 'tool set' "$T/calls"
    [ "$(cat "$T/mbpfan")" = active ]
}

@test "manual fan mode is forced back to automatic before the SMC is touched" {
    echo 1 >"$DSI_SYSFS_ROOT/sys/devices/platform/applesmc.768/fan1_manual"
    run "$W" apply
    [ "$status" -eq 0 ]
    [ "$(cat "$DSI_SYSFS_ROOT/sys/devices/platform/applesmc.768/fan1_manual")" = 0 ]
}

@test "refuses without explicit ENABLE=true" {
    printf 'ENABLE=false\nLIMIT=60\n' >"$DSI_SMC_CONF"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"opt-in"* ]]
    [ ! -s "$T/calls" ]
}

@test "refuses on a non-Apple machine" {
    echo "LENOVO" >"$DSI_SYSFS_ROOT/sys/class/dmi/id/sys_vendor"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"not an Apple MacBook"* ]]
    refute_grep 'tool\|modprobe' "$T/calls"
}

@test "refuses an unvalidated MacBook model unless allowed" {
    echo "MacBookPro12,1" >"$DSI_SYSFS_ROOT/sys/class/dmi/id/product_name"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"not a validated model"* ]]
    printf 'ENABLE=true\nLIMIT=60\nALLOW_UNVALIDATED=true\n' >"$DSI_SMC_CONF"
    run "$W" apply
    [ "$status" -eq 0 ]
}

@test "refuses under kernel lockdown" {
    mkdir -p "$DSI_SYSFS_ROOT/sys/kernel/security"
    echo "none [integrity] confidentiality" >"$DSI_SYSFS_ROOT/sys/kernel/security/lockdown"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"lockdown"* ]]
    refute_grep 'tool\|modprobe' "$T/calls"
}

@test "refuses when the helper checksum does not match" {
    echo "# tampered" >>"$T/tool"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"checksum mismatch"* ]]
    refute_grep 'modprobe' "$T/calls"
}

@test "rejects limits outside 20..100" {
    printf 'ENABLE=true\nLIMIT=10\n' >"$DSI_SMC_CONF"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"20..100"* ]]
}

@test "verification failure is reported and applesmc is restored" {
    # Helper claims success but the value does not change.
    sed -i 's/^  set) .*/  set) echo "BCLM=$b BFCL=$f" ;;/' "$T/tool"
    sha256sum "$T/tool" >"$T/state/macbook-charge-limit.sha256"
    run "$W" apply
    [ "$status" -ne 0 ]
    [[ $output == *"verification failed"* ]]
    assert_restored
}

@test "a held lock prevents concurrent SMC access" {
    exec 8>"$T/run/apple-smc.lock"
    flock 8
    # Shorten the wait by running with a timeout wrapper.
    run timeout 5 bash -c "sed 's/flock -w 60/flock -w 1/' '$W' > '$T/w' && bash '$T/w' apply"
    exec 8>&-
    [ "$status" -ne 0 ]
    [[ $output == *"holds"* ]]
}
