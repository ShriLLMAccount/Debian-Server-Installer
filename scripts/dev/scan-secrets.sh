#!/usr/bin/env bash
# scan-secrets.sh — fail if tracked or new files look like they contain
# secrets: private keys, cloud/API tokens, Tailscale auth keys, Wi-Fi PSKs or
# plain-text passwords. Static tier; no network. Lines may opt out with the
# marker "dsi-secret-scan: allow" (used for test fixtures and detectors).
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
patterns=(
    '-----BEGIN ([A-Z0-9]+ )?PRIVATE KEY-----'
    'tskey-(auth|client|api)-[A-Za-z0-9]{6,}'
    'AKIA[0-9A-Z]{16}'
    'gh[pousr]_[A-Za-z0-9]{30,}'
    'github_pat_[A-Za-z0-9_]{30,}'
    'xox[abpr]-[A-Za-z0-9-]{10,}'
    'sk-[A-Za-z0-9]{32,}'
    '(^|[^a-z_])psk=[^$"[:space:]][^[:space:]]{7,}' # dsi-secret-scan: allow
    '(password|passwd|secret|token)[[:space:]]*[:=][[:space:]]*["'"'"'][^"'"'"'$]{6,}["'"'"']'
)
mapfile -d '' files < <(git ls-files -co --exclude-standard -z | grep -zv -e '^third_party/' -e '\.pyc$')
found=0
for p in "${patterns[@]}"; do
    while IFS= read -r hit; do
        [[ $hit == *"dsi-secret-scan: allow"* ]] && continue
        printf 'possible secret: %s\n' "$hit"
        found=1
    done < <(grep -nIE -- "$p" "${files[@]}" 2>/dev/null || true)
done
# Real SSH private key files (any name).
for f in "${files[@]}"; do
    [[ -f $f ]] || continue
    if head -c 40 "$f" 2>/dev/null | grep -q 'PRIVATE KEY'; then
        printf 'private key file: %s\n' "$f"
        found=1
    fi
done
if ((found)); then
    echo "scan-secrets: FAILED" >&2
    exit 1
fi
echo "scan-secrets: no secrets found in ${#files[@]} files"
