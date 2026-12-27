# shellcheck shell=bash
#
# Package mode: start an app that is there right away. Bash reads a script command by
# command, so it never reads the rest, which takes most of the time of a launch.
#
# This only saves time. It is for launches where main in package.sh would do nothing but
# start the app. In every other case, and in doubt, the rest of the script decides.
# Nothing here writes a file or starts a process.

# Is the package the one that is_present has asked Nix about? The stamp has the path, the
# inode and the time. Bash cannot read a time, but it can compare two: like everything
# in the store, this launcher is from second 1. Linux before 5.14 does not tell the inode.
_deferred_is_known() {
  local stamp="$_deferred_SESSION_DIR/$_deferred_PNAME.valid" known="" info="" fd
  [ -f "$stamp" ] && [ -r "$stamp" ] || return 1
  [ ! "$0" -nt "$_deferred_OUT_PATH" ] && [ ! "$0" -ot "$_deferred_OUT_PATH" ] || return 1
  { exec {fd}<"$_deferred_OUT_PATH"; } 2>/dev/null || return 1
  { IFS= read -r -d '' info <"/proc/self/fdinfo/$fd"; } 2>/dev/null || true
  exec {fd}<&-
  [[ $info =~ (^|$'\n')ino:[[:space:]]*([0-9]+)($'\n'|$) ]] || return 1
  { IFS= read -r -d '' known <"$stamp"; } 2>/dev/null || true
  [ "$known" = "$_deferred_OUT_PATH ${BASH_REMATCH[2]} 1"$'\n' ]
}

# Is there nothing to do but to start the app?
_deferred_can_start() {
  local file link="$_deferred_GC_ROOT_DIR/$_deferred_PNAME" line=""
  [ -n "$_deferred_SESSION_DIR" ] && [ -n "$_deferred_DATA_DIR" ] && [ -n "$_deferred_STATE_DIR" ] || return 1
  # They write something at every start
  [ "$_deferred_UPDATES" = "wait" ] && [ "$_deferred_KEEP_FOR" = "0" ] || return 1
  [ -f "$_deferred_OUT_PATH/bin/$_deferred_EXE" ] && [ -x "$_deferred_OUT_PATH/bin/$_deferred_EXE" ] || return 1
  # Another launch downloads the app, or asks if it should open it
  for file in download question; do
    file="$_deferred_SESSION_DIR/$_deferred_PNAME.$file"
    [ ! -e "$file" ] && [ ! -L "$file" ] || return 1
  done
  if [ "$_deferred_GC_ROOT" != "0" ]; then
    [ -L "$link" ] && [ "$link" -ef "$_deferred_OUT_PATH" ] || return 1
  fi
  # Left behind by a launch that was killed
  for file in "$_deferred_GC_ROOT_DIR/.download-$_deferred_PNAME-"??????; do
    [ ! -e "$file" ] || return 1
  done
  # The log says that the last start failed
  file="$_deferred_STATE_DIR/log/$_deferred_PNAME.log"
  if [ -e "$file" ] || [ -L "$file" ]; then
    [ -f "$file" ] && { IFS= read -r line <"$file"; } 2>/dev/null || return 1
    [[ $line == "Result: started "* ]] || return 1
  fi
  _deferred_is_known
}

if _deferred_can_start; then
  # As in run_app, which also explains a failure
  shopt -s execfail
  set +euo pipefail
  [ -z "$_deferred_POSIXLY_CORRECT" ] || export POSIXLY_CORRECT=y
  exec "$_deferred_OUT_PATH/bin/$_deferred_EXE" "$@"
  _deferred_EXEC_STATUS=$?
  set +o posix
  set -euo pipefail
  shopt -u execfail
fi
