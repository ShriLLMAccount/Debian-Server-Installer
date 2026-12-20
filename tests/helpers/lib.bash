# Load the DSI shell libraries into a bats test with an isolated target root.
# shellcheck shell=bash disable=SC2034  # globals are read by the sourced libraries
# Load with: load ../helpers/lib   then call dsi_lib_load in setup().
#
# DSI_ROOT points at a per-test directory, so every write the libraries make
# lands under $BATS_TEST_TMPDIR. DSI_SYSFS_ROOT points at an empty directory
# unless the test sets it first.

dsi_lib_load() {
    REPO=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
    export DSI_HOME=${DSI_HOME_OVERRIDE:-$REPO}
    export DSI_ROOT=$BATS_TEST_TMPDIR/root
    export DSI_SYSFS_ROOT=${DSI_SYSFS_ROOT:-$BATS_TEST_TMPDIR/hw}
    export TMPDIR=$BATS_TEST_TMPDIR
    export NO_COLOR=1
    unset DSI_TMP DSI_RUN_ID DSI_RUN_DIR DSI_LOG_FILE
    export DSI_REMOTE_SESSION=${DSI_REMOTE_SESSION_TEST:-no} # deterministic over SSH
    DSI_DRY_RUN=0 DSI_ASSUME_YES=0 DSI_UNATTENDED=1 DSI_VERBOSE=0 DSI_QUIET=0
    mkdir -p "$DSI_ROOT/etc" "$DSI_SYSFS_ROOT"
    local f
    for f in common validate config state system apt hardware profile module load; do
        # shellcheck source=/dev/null
        source "$REPO/lib/$f.sh"
    done
    dsi_tmp_init
    shopt -s lastpipe # as in bin/dsi and module_exec
}

# Count journal records of the current run (0 when there is no run).
journal_lines() {
    [[ -n ${DSI_RUN_DIR:-} && -f $DSI_RUN_DIR/journal.tsv ]] || {
        echo 0
        return
    }
    wc -l <"$DSI_RUN_DIR/journal.tsv" | tr -d ' '
}
