# shellcheck shell=bash
#
# updates = "background": if an update is missing, start the version that ran last
# and download the update behind it. Only part of wrappers with this option.
#
# Nobody may run an old version without knowing it. So if there is no way to tell
# the user, this does nothing, and the launch waits for the update.
#
# Files in <state directory>/updates. Lines are <store path>|<version>:
#   <name>           the version that ran last, then those that were wanted earlier
#   <name>.waiting   the update, while it is missing: <store path>|<version>|<time>.
#                    The time is that of the first launch without it. The
#                    deferred-apps command reads this file, too.
#
# Configuration: _deferred_VERSION, _deferred_UPDATES_MAX_AGE (in seconds)

_deferred_UPDATE_FILE="${_deferred_STATE_DIR:+$_deferred_STATE_DIR/updates/$_deferred_PNAME}"

# Results: _deferred_RECORD (lines), _deferred_OLD_PATH, _deferred_OLD_VERSION,
# _deferred_WAITING (path and version), _deferred_WAITING_SINCE
read_update_files() {
  local line=""
  _deferred_RECORD=()
  if [ -f "$_deferred_UPDATE_FILE" ]; then
    mapfile -t _deferred_RECORD <"$_deferred_UPDATE_FILE"
  fi
  _deferred_OLD_PATH="${_deferred_RECORD[0]:-}"
  _deferred_OLD_VERSION="${_deferred_OLD_PATH#*|}"
  _deferred_OLD_PATH="${_deferred_OLD_PATH%%|*}"
  if [ -f "$_deferred_UPDATE_FILE.waiting" ]; then
    IFS= read -r line <"$_deferred_UPDATE_FILE.waiting" || true
  fi
  _deferred_WAITING="${line%|*}"
  _deferred_WAITING_SINCE="${line##*|}"
  if ! [[ $_deferred_WAITING_SINCE =~ ^[0-9]{1,12}$ ]]; then
    _deferred_WAITING="" _deferred_WAITING_SINCE=""
  fi
}

# Usage: write_lines <file> <line>...
write_lines() {
  (umask 077 && mkdir -p "${1%/*}" && printf '%s\n' "${@:2}" >"$1.$$" && mv -fT -- "$1.$$" "$1") 2>/dev/null
}

# The wanted version starts now
remember_version() {
  local line wanted="$_deferred_OUT_PATH|$_deferred_VERSION" link target
  local -a record
  [ -n "$_deferred_UPDATE_FILE" ] || return 0
  read_update_files
  if [ "${_deferred_RECORD[0]:-}" = "$wanted" ] && [ ! -e "$_deferred_UPDATE_FILE.waiting" ]; then
    return 0
  fi
  record=("$wanted")
  for line in "$_deferred_WAITING" "${_deferred_RECORD[@]}"; do
    if [ -n "$line" ] && [ "$line" != "$wanted" ]; then
      record+=("$line")
    fi
  done
  write_lines "$_deferred_UPDATE_FILE" "${record[@]:0:20}" || true

  # The root that kept the update until now. The name could also belong to another
  # app that is really called <name>-2.
  link="$_deferred_GC_ROOT_DIR/$_deferred_PNAME-2"
  if [ -L "$link" ] && { ! wants_gc_root || has_gc_root "$_deferred_OUT_PATH"; }; then
    target=$(readlink -- "$link") || target=""
    for line in "${record[@]}"; do
      [ "${line%%|*}" != "$target" ] || rm -f -- "$link" || true
    done
  fi
  rm -f -- "$_deferred_UPDATE_FILE.waiting" || true
}

# Is the version that ran last older than the wanted one? After a rollback it is
# newer, and the user wants to get away from it.
is_update() {
  local line newest
  for line in "${_deferred_RECORD[@]}"; do
    [ "${line%%|*}" != "$_deferred_OUT_PATH" ] || return 1
  done
  [ "$_deferred_OLD_VERSION" != "$_deferred_VERSION" ] || return 0
  newest=$(printf '%s\n' "$_deferred_OLD_VERSION" "$_deferred_VERSION" | sort -V | tail -n 1) || return 1
  [ "$newest" = "$_deferred_VERSION" ]
}

# Note since when the update is waiting. A newer update does not reset the time, or
# frequent updates could keep an old version in use forever.
note_waiting() {
  local wanted="$_deferred_OUT_PATH|$_deferred_VERSION"
  [ "$_deferred_WAITING" != "$wanted" ] || return 0
  if [ -n "$_deferred_WAITING" ]; then
    write_lines "$_deferred_UPDATE_FILE" "${_deferred_RECORD[0]}" "$_deferred_WAITING" \
      "${_deferred_RECORD[@]:1:18}" || return 1
  else
    printf -v _deferred_WAITING_SINCE '%(%s)T' -1
  fi
  write_lines "$_deferred_UPDATE_FILE.waiting" "$wanted|$_deferred_WAITING_SINCE"
}

may_start_old_version() {
  local now
  # A question would have to be answered before anything starts, so wait right away
  [ -n "$_deferred_UPDATE_FILE" ] && [ "$_deferred_CONFIRM_DOWNLOAD" != "ask" ] || return 1
  read_update_files
  # Nothing but a store path, whatever the file says
  [ -n "$_deferred_OLD_PATH" ] && [ "${_deferred_OLD_PATH%/*}" = "${_deferred_OUT_PATH%/*}" ] || return 1
  is_update || return 1
  is_present "$_deferred_OLD_PATH" && [ -z "$_deferred_STORE_UNREACHABLE" ] || return 1
  [ -x "$_deferred_OLD_PATH/bin/$_deferred_EXE" ] || return 1
  note_waiting || return 1
  printf -v now '%(%s)T' -1
  if [ $((now - _deferred_WAITING_SINCE)) -gt "$_deferred_UPDATES_MAX_AGE" ] ||
    [ "$_deferred_WAITING_SINCE" -gt "$now" ]; then
    say "deferred-apps: The update of $_deferred_PNAME has been waiting for too long, so it is downloaded first"
    return 1
  fi
}

# Tell the user which version starts and what happens to the update. Fails if that
# is not possible.
#
# Usage: announce_old_version <why there is no download, or empty>
announce_old_version() {
  local told="" title="{app}${_deferred_OLD_VERSION:+ $_deferred_OLD_VERSION} is opening" text
  text="Version $_deferred_VERSION"
  if [ "$_deferred_OLD_VERSION" = "$_deferred_VERSION" ] || [ -z "$_deferred_VERSION" ]; then
    text="An updated build${_deferred_VERSION:+ of $_deferred_VERSION}"
  fi
  if has_terminal; then
    say "deferred-apps: ${title//\{app\}/"$_deferred_PNAME"}. $text is ${1:-downloading. It opens next time.}"
    told=1
  fi
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    title="An application is opening"
    text="A newer version"
  fi
  # Normal urgency: GNOME shows no popup for low
  notify normal "$title" "$text is ${1:-downloading. It opens next time.}"
  # Sending it turns notifications off if nobody listens
  notifications_enabled || [ -n "$told" ]
}

# Start the old version if an update is missing. Returns if the launch has to wait
# for the update.
start_old_version() {
  local _deferred_why="" _deferred_busy=""
  may_start_old_version || return 0
  if ! try_lock; then
    # Another launch is downloading it already
    release_lock
    _deferred_busy=1
  elif is_present "$_deferred_OUT_PATH"; then
    # Another launch has just finished it
    release_lock
    return 0
  elif [ "$_deferred_OFFLINE" = "1" ]; then
    _deferred_why="not downloaded: offline mode is on."
  elif ! passes_pre_download_check; then
    _deferred_why="not downloaded: the check before downloads failed."
  fi

  if ! announce_old_version "$_deferred_why"; then
    release_lock
    return 0
  fi
  if [ -z "$_deferred_why$_deferred_busy" ]; then
    # The outer shell ends at once, so the app does not inherit a child that it
    # would have to wait for. Job control puts the download into a process group of
    # its own: Ctrl+C and closing the terminal do not reach it.
    (
      set -m
      download_update </dev/null >/dev/null 2>&1 &
    )
  fi
  ensure_gc_root "$_deferred_OLD_PATH"
  renew_gc_root 1
  run_app "$_deferred_OLD_PATH/bin/$_deferred_EXE" "$@"
}

# shellcheck disable=SC2329 # called by a trap
stop_update() {
  trap '' HUP INT TERM
  [ -z "$_deferred_CHILD" ] || kill -TERM "$_deferred_CHILD" 2>/dev/null || true
  die "The download was stopped."
}

# Runs behind the app. It keeps the lock until it ends.
download_update() {
  local fd
  trap stop_update HUP INT TERM
  trap remove_temp_roots EXIT
  cd /
  # Whoever reads from the app must not wait for the download. Bash reads this
  # script from 255.
  for fd in /proc/self/fd/*; do
    fd="${fd##*/}"
    case "$fd" in
      0 | 1 | 2 | 255 | "$_deferred_LOCK_FD" | *[!0-9]*) ;;
      *) exec {fd}>&- ;;
    esac
  done

  _deferred_NOTIFICATION_TITLE="An update of {app} is downloading"
  _deferred_NOTIFICATION_BODY="Version $_deferred_VERSION opens next time."
  _deferred_STILL_USED="${_deferred_OLD_VERSION:-the old version}"
  local ready="{app} $_deferred_VERSION is ready"
  if [ "$_deferred_OLD_VERSION" = "$_deferred_VERSION" ] || [ -z "$_deferred_VERSION" ]; then
    _deferred_NOTIFICATION_BODY="The updated build${_deferred_VERSION:+ of $_deferred_VERSION} opens next time."
    _deferred_STILL_USED="the old build${_deferred_VERSION:+ of $_deferred_VERSION}"
    ready="The updated build of {app} is ready"
  fi
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    _deferred_NOTIFICATION_BODY="The newer version opens next time."
    _deferred_STILL_USED="the old version"
    ready="The update of {app} is ready"
  fi
  # Add the size while the first notification is still on the screen. After that,
  # change it rarely and quietly.
  _deferred_SIZE_URGENCY=normal
  _deferred_PROGRESS_PAUSE=10
  # <name> protects the version that is running
  _deferred_ROOT_NAME="$_deferred_PNAME-2"
  _deferred_ROOT_ADDED=""

  open_log
  if [ "$_deferred_MIN_FREE_SPACE_MB" -gt 0 ]; then
    look_up_size
    check_free_space
  fi
  fetch
  is_present "$_deferred_OUT_PATH" || die_download "$_deferred_NIX_ERRORS" "$_deferred_OUT_PATH"
  ensure_gc_root "$_deferred_OUT_PATH"
  clean_temp_roots
  notify normal "$ready" "Close and open it again to use it."
  exit 0
}
