# Shared helpers for the bats suites. Load with: load ../helpers/common
# shellcheck shell=bash disable=SC2154  # $output is set by bats `run`
#
# A bats test fails on the first failing command, but bash's errexit ignores
# negated commands: a line such as `! grep -q x file` can never fail a test.
# Negative assertions therefore go through these helpers.

# refute_grep [GREP-OPTIONS] PATTERN FILE — fail if FILE has a matching line.
# A missing FILE is an error, not a pass.
refute_grep() {
    local file=${!#}
    [[ -e $file ]] || {
        echo "refute_grep: $file does not exist" >&2
        return 1
    }
    if grep -q "$@"; then
        echo "refute_grep: unexpected match:" >&2
        grep -n "$@" >&2 || true
        return 1
    fi
}

# refute_directive PATTERN FILE — like refute_grep, ignoring comment lines.
refute_directive() {
    [[ -e $2 ]] || {
        echo "refute_directive: $2 does not exist" >&2
        return 1
    }
    if grep -v '^[[:space:]]*#' "$2" | grep -q -- "$1"; then
        echo "refute_directive: '$1' found in $2" >&2
        return 1
    fi
}

# refute_output_contains TEXT — fail if $output (from `run`) contains TEXT.
refute_output_contains() {
    if [[ $output == *"$1"* ]]; then
        echo "unexpected '$1' in output:" >&2
        printf '%s\n' "$output" >&2
        return 1
    fi
}
