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
#                    The time is that of the first launch without it. If the last
#                    download failed, the second line says why.
# While a download runs, the lock file of the app contains the store path. The
# deferred-apps command reads all of these files, too.
#
# Configuration: _deferred_VERSION, _deferred_UPDATES_MAX_AGE (in seconds)

_deferred_UPDATE_FILE="${_deferred_STATE_DIR:+$_deferred_STATE_DIR/updates/$_deferred_PNAME}"

# Results: _deferred_RECORD (lines), _deferred_OLD_PATH, _deferred_OLD_VERSION,
# _deferred_WAITING (path and version), _deferred_WAITING_SINCE, _deferred_LAST_FAILURE
read_update_files() {
  local line=""
  _deferred_RECORD=() _deferred_LAST_FAILURE=""
  if [ -f "$_deferred_UPDATE_FILE" ]; then
    { mapfile -t _deferred_RECORD <"$_deferred_UPDATE_FILE"; } 2>/dev/null || true
  fi
  _deferred_OLD_PATH="${_deferred_RECORD[0]:-}"
  _deferred_OLD_VERSION="${_deferred_OLD_PATH#*|}"
  _deferred_OLD_PATH="${_deferred_OLD_PATH%%|*}"
  if [ -f "$_deferred_UPDATE_FILE.waiting" ]; then
    { { IFS= read -r line && IFS= read -r _deferred_LAST_FAILURE; } <"$_deferred_UPDATE_FILE.waiting"; } 2>/dev/null || true
  fi
  _deferred_WAITING="${line%|*}"
  _deferred_WAITING_SINCE="${line##*|}"
  if ! [[ $_deferred_WAITING_SINCE =~ ^[1-9][0-9]{0,11}$ ]]; then
    _deferred_WAITING="" _deferred_WAITING_SINCE="" _deferred_LAST_FAILURE=""
  fi
}

# Usage: write_lines <file> <line>...
write_lines() {
  (umask 077 && mkdir -p "${1%/*}" && printf '%s\n' "${@:2}" >"$1.$$" && mv -fT -- "$1.$$" "$1") 2>/dev/null && return 0
  # On a full disk, every launch would leave an empty file behind
  rm -f -- "$1.$$" 2>/dev/null || true
  return 1
}

# The wanted version starts now
remember_version() {
  local line wanted="$_deferred_OUT_PATH|$_deferred_VERSION"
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

  # The root that kept the update until now
  if [ -n "$_deferred_GC_ROOT_DIR" ] && { ! wants_gc_root || has_gc_root "$_deferred_OUT_PATH"; }; then
    rm -f -- "$_deferred_GC_ROOT_DIR/.update-$_deferred_PNAME" || true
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
  _deferred_LAST_FAILURE=""
  write_lines "$_deferred_UPDATE_FILE.waiting" "$wanted|$_deferred_WAITING_SINCE"
}

# Usage: note_failed_update <why, or empty after a success>
# shellcheck disable=SC2329 # called by die
note_failed_update() {
  local wanted="$_deferred_OUT_PATH|$_deferred_VERSION"
  read_update_files
  # Not if another version is wanted by now
  [ "$_deferred_WAITING" = "$wanted" ] || return 0
  write_lines "$_deferred_UPDATE_FILE.waiting" "$wanted|$_deferred_WAITING_SINCE" "${1%%$'\n'*}" || true
}

# Say in the lock file what this launch downloads
name_download() {
  [ -z "$_deferred_LOCK_FILE" ] || echo "$_deferred_OUT_PATH" >"$_deferred_LOCK_FILE" || true
}

# Does the launch that holds the lock download the same version?
is_same_download() {
  local path=""
  { IFS= read -r path <"$_deferred_LOCK_FILE"; } 2>/dev/null || true
  [ "$path" = "$_deferred_OUT_PATH" ]
}

may_start_old_version() {
  local now reason=""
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
  if [ "$_deferred_WAITING_SINCE" -gt "$now" ]; then
    reason="the clock was changed, so nobody knows how long its update has been missing."
  elif [ $((now - _deferred_WAITING_SINCE)) -gt "$_deferred_UPDATES_MAX_AGE" ]; then
    printf -v reason 'its update has been missing since %(%Y-%m-%d)T, which is too long.' "$_deferred_WAITING_SINCE"
  fi
  [ -n "$reason" ] || return 0

  _deferred_TOO_OLD="The old version is still there, but does not start: $reason"
  say "deferred-apps: The update of $_deferred_PNAME is downloaded first. $_deferred_TOO_OLD"
  _deferred_NOTIFICATION_TITLE="Updating {app} before it opens"
  _deferred_NOTIFICATION_BODY="$_deferred_TOO_OLD"
  # The user expects the app at once, as yesterday
  _deferred_SIZE_URGENCY=normal
  return 1
}

# The words for the two versions
#
# Results: _deferred_OPENED, _deferred_UPDATE, _deferred_UPDATE_READY, _deferred_OLD
name_versions() {
  # True for as long as the notification stays, also when the app is closed again
  _deferred_OPENED="Old version opened: {app}${_deferred_OLD_VERSION:+ $_deferred_OLD_VERSION}"
  _deferred_UPDATE="The update to $_deferred_VERSION"
  _deferred_UPDATE_READY="{app} $_deferred_VERSION is ready"
  _deferred_OLD="${_deferred_OLD_VERSION:-the old version}"
  if [ "$_deferred_OLD_VERSION" = "$_deferred_VERSION" ] || [ -z "$_deferred_VERSION" ]; then
    _deferred_UPDATE="An update${_deferred_VERSION:+ with the same version number}"
    _deferred_UPDATE_READY="The update of {app} is ready"
    _deferred_OLD="the old version"
  fi
}

# Tell the user which version starts and what happens to the update. Fails if that
# is not possible.
#
# Usage: announce_old_version <what happens to the update>
# Result: _deferred_ANNOUNCED
announce_old_version() {
  local told="" text
  name_versions
  if has_terminal; then
    text="$_deferred_OPENED. $_deferred_UPDATE $1"
    say "deferred-apps: ${text//\{app\}/"$_deferred_PNAME"}"
    ! has_visible_terminal || told=1
  fi
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    _deferred_OPENED="Old version opened: {app}"
    _deferred_UPDATE="An update"
    _deferred_UPDATE_READY="The update of {app} is ready"
    _deferred_OLD="the old version"
  fi
  _deferred_ANNOUNCED="$(escape_text "$_deferred_UPDATE") $1"
  # Normal urgency: GNOME shows no popup for low
  notify normal "$_deferred_OPENED" "$_deferred_ANNOUNCED"
  # Sending it turns notifications off if nobody listens
  notifications_enabled || [ -n "$told" ]
}

# Start the old version if an update is missing. Returns if the launch has to wait
# for the update.
start_old_version() {
  local _deferred_status="is downloading. It opens next time." _deferred_download=1 _deferred_metered=""
  may_start_old_version || return 0
  # Can take seconds, so without the lock: another click would not know what goes on
  ! is_metered || _deferred_metered=1
  if [ -n "$_deferred_LAST_FAILURE" ]; then
    _deferred_status="is downloading again. The last attempt failed: $_deferred_LAST_FAILURE"
  fi
  # The deferred-apps command can have the lock for a moment
  if ! try_lock && ! flock --wait 0.3 "$_deferred_LOCK_FD"; then
    release_lock
    _deferred_download=""
    is_same_download ||
      _deferred_status="follows at a later start, because another version is still downloading."
  elif is_present "$_deferred_OUT_PATH"; then
    # Another launch has just finished it
    release_lock
    return 0
  elif [ "$_deferred_OFFLINE" = "1" ]; then
    _deferred_download=""
    _deferred_status="is not downloaded: offline mode is on."
  elif [ -n "$_deferred_metered" ]; then
    # Asking would hold up the start, and nobody may pay for this without knowing
    _deferred_download=""
    _deferred_status="is not downloaded: this connection is metered."
  else
    name_download
  fi

  [ -n "$_deferred_download" ] || release_lock
  if ! announce_old_version "$_deferred_status"; then
    release_lock
    return 0
  fi
  if [ -n "$_deferred_download" ]; then
    # The outer shell ends at once, so the app does not inherit a child that it
    # would have to wait for. Job control puts the download into a process group of
    # its own: Ctrl+C and closing the terminal do not reach it.
    (
      set -m
      download_update </dev/null >/dev/null 2>&1 &
    )
  fi
  release_lock
  ensure_gc_root "$_deferred_OLD_PATH"
  _deferred_OLD_STARTS=1
  run_app "$_deferred_OLD_PATH/bin/$_deferred_EXE" "$@"
}

# shellcheck disable=SC2329 # called by a trap
stop_update() {
  trap '' HUP INT TERM
  stop_child
  # Too late: the update is there, and there is nothing to report
  if is_present "$_deferred_OUT_PATH" && [ -z "$_deferred_STORE_UNREACHABLE" ]; then
    note_failed_update ""
    record_result "update-downloaded"
    clean_up
    exit 0
  fi
  if stopped_by_user; then
    say "deferred-apps: The download of the update of $_deferred_PNAME was stopped"
    note_failed_update ""
    record_result "update-stopped"
    # The next launch does not have to wait for the notification
    release_lock
    notify low "Stopped: the update of {app}" "It downloads the next time you open {app}." --expire-time=2000
    exit 1
  fi
  _deferred_CODE="stopped"
  die "The download was stopped."
}

# Runs behind the app. It keeps the lock until it ends.
download_update() {
  trap stop_update HUP INT TERM
  trap clean_up EXIT
  cd /
  close_files "$_deferred_LOCK_FD"
  note_download update

  # Until the end, the notification says that this is the old version
  _deferred_NOTIFICATION_TITLE="$_deferred_OPENED"
  _deferred_NOTIFICATION_BODY="$_deferred_ANNOUNCED"
  _deferred_STILL_USED=$(escape_text "$_deferred_OLD")
  # Add the size while the first notification is still on the screen. After that,
  # change it rarely and quietly.
  _deferred_SIZE_URGENCY=normal
  _deferred_PROGRESS_PAUSE=10
  # <name> protects the version that is running. No app has a name with a dot at the
  # start.
  _deferred_ROOT_NAME=".update-$_deferred_PNAME"
  _deferred_ROOT_ADDED=""

  open_log
  if [ "$_deferred_MIN_FREE_SPACE_MB" -gt 0 ]; then
    look_up_size
    check_free_space
  fi
  note_progress download
  fetch
  is_present "$_deferred_OUT_PATH" || die_download "$_deferred_NIX_ERRORS" "$_deferred_OUT_PATH"
  ensure_gc_root "$_deferred_OUT_PATH"
  clean_temp_roots
  record_result "update-downloaded"
  note_failed_update ""
  retire_notification "The update of {app} is downloaded"
  # note_failed_update has read the files again
  if [ -n "$_deferred_WAITING" ] && [ "${_deferred_WAITING%%|*}" != "$_deferred_OUT_PATH" ]; then
    # A rebuild and a launch in the meantime, so this version would not open
    notify normal "An update of {app} is downloaded, but outdated" \
      "The newer one downloads the next time you open {app}."
  else
    notify normal "$_deferred_UPDATE_READY" "Close and open it again to use it."
  fi
  exit 0
}
