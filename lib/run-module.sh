#!/usr/bin/env bash
# run-module.sh ACTION NAME STATE CHANGED_FILE — internal, started by
# module_exec (lib/module.sh); not a user command. Runs one module action in
# a fresh bash process so that errexit really applies inside the module.
#
# STATE is a `declare -p` snapshot written by _module_state_save into the
# private (0700) DSI_TMP directory of the parent dsi process.
set -Eeuo pipefail
shopt -s lastpipe # piped ensure_* calls must update DSI_CHANGED
export LC_ALL=C
umask 022
(($# == 4)) || {
    echo "usage: run-module.sh ACTION NAME STATE CHANGED_FILE (internal)" >&2
    exit 2
}
_action=$1 _name=$2 _state=$3 _changed_file=$4
[[ -f $_state && -O $_state ]] || {
    echo "run-module.sh: state file $_state missing or not owned by this user" >&2
    exit 2
}
# Scalars first: the libraries derive DSI_STATE_DIR etc. from DSI_ROOT when sourced.
# shellcheck source=/dev/null
source "$_state"
for _f in common validate config state system apt hardware profile module load; do
    # shellcheck source=/dev/null
    source "$DSI_HOME/lib/$_f.sh"
done
# Again for the arrays, which lib/config.sh resets when it is sourced.
# shellcheck source=/dev/null
source "$_state"

# shellcheck disable=SC2034  # read by the sourced libraries and the module
DSI_MODULE=$_name
DSI_CHANGED=0
MODULE_DIR="$DSI_HOME/modules/$_name"
trap 'printf "%s" "$DSI_CHANGED" >"$_changed_file"' EXIT
if [[ ! $_name =~ ^[a-z][a-z0-9-]*$ || ! -f $MODULE_DIR/module.sh ]]; then
    log_error "module '$_name' has no module.sh"
    exit 1
fi
# shellcheck source=/dev/null
source "$MODULE_DIR/module.sh"
_module_run_action "$_action"
