#!/usr/bin/env bash
# check-config-keys.sh — every configuration key read by code (cfg KEY,
# cfg_true KEY, ${DSI_CFG[KEY]}, MODULE_ENABLE_KEY=KEY) must exist in
# configuration/schema.conf, and every schema key should be read somewhere.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
schema=$(grep -oE '^[A-Z][A-Z0-9_]*' configuration/schema.conf | sort -u)
K='[A-Z][A-Z0-9]*_[A-Z0-9_]*[A-Z0-9]'
used=$(grep -rhoE "(cfg_true|cfg|conf_get) $K|DSI_CFG\\[$K\\]|MODULE_ENABLE_KEY=$K" bin lib modules installer |
    sed -E 's/^(cfg_true|cfg|conf_get) //; s/^DSI_CFG\[//; s/\]$//; s/^MODULE_ENABLE_KEY=//' | sort -u)
missing=$(comm -13 <(printf '%s\n' "$schema") <(printf '%s\n' "$used"))
unused=$(comm -23 <(printf '%s\n' "$schema") <(printf '%s\n' "$used"))
rc=0
if [[ -n $missing ]]; then
    printf 'used in code but missing from schema.conf:\n%s\n' "$missing" >&2
    rc=1
fi
if [[ -n $unused ]]; then
    # Keys read dynamically (e.g. per-fan loops) or only by the installer
    # renderers are listed for review; not an error.
    printf 'note: schema keys not referenced literally (review):\n%s\n' "$(printf '%s' "$unused" | tr '\n' ' ')"
fi
((rc == 0)) && echo "check-config-keys: all $(wc -l <<<"$used") referenced keys are in the schema"
exit "$rc"
