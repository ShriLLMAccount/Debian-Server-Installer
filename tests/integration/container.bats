#!/usr/bin/env bats
# Container tier (ADR-014): each scenario runs in a fresh, disposable Debian 13
# container (python:3.13-slim-trixie, Debian 13 userland) against the
# container's own filesystem. apt-get/apt-cache/systemctl are stubbed (no
# network, no running systemd); hardware is simulated. See
# tests/integration/container/scenario.sh for what each scenario checks.
#
# Needs Docker. Set DSI_TEST_IMAGE to use another Debian 13 image.

setup_file() {
    command -v docker >/dev/null || skip "docker not installed"
    docker info >/dev/null 2>&1 || skip "docker daemon not reachable"
    export IMAGE=${DSI_TEST_IMAGE:-python:3.13-slim-trixie}
    docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull -q "$IMAGE" >/dev/null ||
        skip "cannot pull $IMAGE"
    export KEYS=$BATS_FILE_TMPDIR/keys
    mkdir -p "$KEYS"
    ssh-keygen -q -t ed25519 -N '' -C container-test -f "$KEYS/admin"
    mv "$KEYS/admin.pub" "$KEYS/admin.pub.tmp" && rm -f "$KEYS/admin" && mv "$KEYS/admin.pub.tmp" "$KEYS/admin.pub"
}

scenario() {
    local repo
    repo=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    run timeout 600 docker run --rm --network none -v "$repo:/src:ro" -v "$KEYS:/keys:ro" "$IMAGE" \
        bash /src/tests/integration/container/scenario.sh "$1"
    if [[ $status != 0 ]]; then
        printf '%s\n' "$output" | grep -E '^(FAIL|ERROR|---|\+\+\+|[-+]/)' >&2 || printf '%s\n' "$output" | tail -40 >&2
    fi
    [[ $status == 0 ]]
}

@test "fresh provisioning of a MacBookPro11,5 profile" { scenario fresh; }
@test "a second apply is a no-op" { scenario idempotent; }
@test "remove of all modules restores /etc exactly" { scenario remove; }
@test "rollback --last restores the previous state" { scenario rollback; }
@test "an interrupted run is detected and the next run converges" { scenario interrupted; }
@test "generic profile on a VM without battery, fans or RAPL" { scenario generic; }
@test "kernel battery thresholds are applied and restored" { scenario thinkpad_battery; }
@test "first-boot provisioning records completion" { scenario firstboot; }
@test "apply refuses a non-Debian-13 system" { scenario unsupported_os; }
@test "host name and accounts under an alternate root" { scenario altroot; }
@test "remote sessions: confirmation, automatic revert and dsi confirm" { scenario remote; }
