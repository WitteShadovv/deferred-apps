# shellcheck shell=bash
#
# Where the launchers of both modes keep their files.

# Directory of this session. It is private to the user and gone after logout.
_deferred_SESSION_DIR="${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/deferred-apps}"
# Empty if there is no home directory, for example in some services
_deferred_DATA_DIR="${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}"
_deferred_DATA_DIR="${_deferred_DATA_DIR:+$_deferred_DATA_DIR/deferred-apps}"
_deferred_STATE_DIR="${XDG_STATE_HOME:-${HOME:+$HOME/.local/state}}"
_deferred_STATE_DIR="${_deferred_STATE_DIR:+$_deferred_STATE_DIR/deferred-apps}"
_deferred_GC_ROOT_DIR="${_deferred_DATA_DIR:+$_deferred_DATA_DIR/gcroots}"

_deferred_EXEC_STATUS="" # why quick.sh could not start the app
