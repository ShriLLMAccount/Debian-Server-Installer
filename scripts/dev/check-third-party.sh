#!/usr/bin/env bash
# check-third-party.sh — license and provenance review for vendored code.
# Every directory under third_party/ must carry the upstream LICENSE, an
# UPSTREAM file naming the repository, pinned commit and license, and a
# SHA256SUMS that still matches the vendored files (no silent edits).
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
rc=0
allowed_licenses='MIT|BSD-2-Clause|BSD-3-Clause|ISC|Apache-2.0|GPL-2.0-or-later|GPL-2.0-only'
for d in third_party/*/; do
    d=${d%/}
    for f in LICENSE UPSTREAM SHA256SUMS; do
        [[ -f $d/$f ]] || {
            echo "$d: missing $f" >&2
            rc=1
        }
    done
    [[ -f $d/UPSTREAM ]] || continue
    grep -Eq '^COMMIT=[0-9a-f]{40}$' "$d/UPSTREAM" || {
        echo "$d/UPSTREAM: no pinned 40-hex commit" >&2
        rc=1
    }
    lic=$(sed -nE 's/^LICENSE=//p' "$d/UPSTREAM")
    [[ $lic =~ ^($allowed_licenses)$ ]] || {
        echo "$d/UPSTREAM: license '$lic' not in the reviewed list ($allowed_licenses)" >&2
        rc=1
    }
    if ! (cd "$d" && sha256sum --quiet -c SHA256SUMS); then
        echo "$d: SHA256SUMS mismatch (vendored files changed)" >&2
        rc=1
    fi
done
[[ -f LICENSE ]] || {
    echo "repository LICENSE missing" >&2
    rc=1
}
((rc == 0)) && echo "check-third-party: $(find third_party -mindepth 1 -maxdepth 1 -type d | wc -l) vendored component(s) verified"
exit "$rc"
