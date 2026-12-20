#!/usr/bin/env bash
# run-tests.sh — run the automated test tiers (ADR-014).
#
#   scripts/run-tests.sh                 static + unit (fast, no root needed for most)
#   scripts/run-tests.sh --lint          static checks only
#   scripts/run-tests.sh --integration   static + unit + integration (ISO remaster,
#                                        Debian 13 container scenarios; needs
#                                        xorriso/isolinux and Docker)
#   scripts/run-tests.sh --vm            QEMU tier (see tests/virtual-machine/README.md)
#
# A tier whose tools are missing is reported as SKIPPED, never as passed.
set -Euo pipefail
cd "$(dirname "$0")/.." || exit 2
export LC_ALL=C NO_COLOR=1

MODE=fast
case ${1:-} in
    '') ;;
    --lint) MODE=lint ;;
    --integration) MODE=integration ;;
    --vm) MODE=vm ;;
    -h | --help)
        sed -n '2,12p' "$0"
        exit 0
        ;;
    *)
        echo "unknown option $1" >&2
        exit 2
        ;;
esac

declare -a RESULTS=()
FAILED=0
step() { # step NAME CMD...
    local name=$1 rc=0
    shift
    printf '\n=== %s\n' "$name"
    "$@" || rc=$?
    if ((rc == 0)); then
        RESULTS+=("PASS    $name")
    else
        RESULTS+=("FAIL    $name (exit $rc)")
        FAILED=1
    fi
}
skip() { RESULTS+=("SKIPPED $1 ($2)"); }
need() { command -v "$1" >/dev/null 2>&1; }

shell_files() {
    git ls-files -co --exclude-standard -z | while IFS= read -r -d '' f; do
        [[ -f $f && $f != third_party/* ]] || continue
        case $f in
            *.sh | *.bash) printf '%s\0' "$f" ;;
            *.bats | *.py | *.md | *.conf | *.service | *.timer | *.c) ;;
            *) head -n1 "$f" 2>/dev/null | grep -qE '^#!.*\b(ba)?sh\b' && printf '%s\0' "$f" ;;
        esac
    done
}

lint_bash_syntax() {
    local f rc=0
    while IFS= read -r -d '' f; do
        if head -n1 "$f" | grep -q '^#!/bin/sh'; then
            sh -n "$f" || rc=1
        else
            bash -n "$f" || rc=1
        fi
    done < <(shell_files)
    return "$rc"
}
lint_shellcheck() { shell_files | xargs -0 shellcheck -x; }
# Bats files, errors only: e.g. a negated command that bats never checks
# (SC2314). ShellCheck's other advice fits test files poorly.
lint_shellcheck_bats() { git ls-files -co --exclude-standard -z -- '*.bats' | xargs -0 shellcheck -x -S error; }
lint_bats_syntax() {
    local f rc=0
    for f in tests/unit/*.bats tests/integration/*.bats; do
        bats --count "$f" >/dev/null || {
            echo "bats cannot parse $f" >&2
            rc=1
        }
    done
    return "$rc"
}
py_targets() { printf '%s\n' python tests/python tests/fixtures scripts/dev bin/dsi-sysmon bin/dsi-rapl-logger bin/dsi-power-summary bin/dsi-thermal-test; }
lint_ruff() { py_targets | xargs ruff check; }
lint_black() { py_targets | xargs black --check -q; }
lint_python_compile() { python3 -m compileall -q python tests/python scripts/dev >/dev/null; }

# ------------------------------------------------------------------ static
run_static() {
    step "bash/sh syntax" lint_bash_syntax
    if need shellcheck; then
        step "shellcheck" lint_shellcheck
        step "shellcheck (bats, errors)" lint_shellcheck_bats
    else
        skip shellcheck "not installed"
    fi
    if need ruff; then step "ruff" lint_ruff; else skip ruff "not installed"; fi
    if need black; then step "black --check" lint_black; else skip black "not installed"; fi
    step "python compile" lint_python_compile
    step "python stdlib-only imports" python3 -I scripts/dev/check-python-deps.py
    step "config keys vs schema" scripts/dev/check-config-keys.sh
    step "example config matches schema" python3 -I scripts/dev/gen-config-example.py --check
    step "secret scan" scripts/dev/scan-secrets.sh
    step "third-party provenance" scripts/dev/check-third-party.sh
    if need bats; then step "bats files parse" lint_bats_syntax; fi
}

# -------------------------------------------------------------------- unit
run_unit() {
    if need bats; then step "bats unit (tests/unit)" bats tests/unit; else skip "bats unit" "bats not installed"; fi
    if python3 -c 'import pytest' 2>/dev/null; then
        step "pytest (tests/python)" python3 -m pytest -q tests/python
    else
        skip pytest "pytest not installed"
    fi
}

# ------------------------------------------------------------- integration
run_integration() {
    if need bats && need xorriso && need cpio && [[ -f /usr/lib/ISOLINUX/isolinux.bin || -f /usr/lib/syslinux/isolinux.bin ]]; then
        step "ISO remaster integration" bats tests/integration/iso_remaster.bats
    else
        skip "ISO remaster integration" "needs bats, xorriso, cpio, isolinux"
    fi
    if need bats && need docker && docker info >/dev/null 2>&1; then
        step "Debian 13 container scenarios" bats tests/integration/container.bats
    else
        skip "Debian 13 container scenarios" "needs bats and a reachable Docker daemon"
    fi
}

case $MODE in
    lint) run_static ;;
    fast)
        run_static
        run_unit
        ;;
    integration)
        run_static
        run_unit
        run_integration
        ;;
    vm) step "QEMU VM tier" tests/virtual-machine/run-vm-tests.sh ;;
esac

printf '\n=== Summary (%s)\n' "$MODE"
printf '  %s\n' "${RESULTS[@]}"
if ((FAILED)); then
    echo "RESULT: FAILED"
    exit 1
fi
echo "RESULT: passed (see SKIPPED lines for tiers that did not run)"
