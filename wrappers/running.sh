# shellcheck shell=bash
#
# What others can know about a running download: a second click on the same app, and
# `deferred-apps stop`.
#
# Files next to the lock of the app, <name>.lock:
#   <name>.download   exists while a launch downloads the app and has the lock:
#                       <PID> <start time of that process> <kind>
#                       <store path>
#                     After that, a line for each change. The last one counts:
#                       prepare | question | download | <percent> | opens
#                     "opens" is written right before the app starts.
#                     or, any number of times:
#                       opener <PID> <start time> <kind>
#                     The kind says what happens at the end: "open", "ask" (see
#                     open.sh), "update" if this process opens nothing (update.sh), or
#                     "other" if it runs the app, but maybe without a window, as with
#                     --version. An opener is a launch that waits for one of the last
#                     two to open the app.
#   <name>.stopped    <PID> <start time> of the last download that the user stopped
#   <name>.notice     PID of the process that shows the newest answer to a click
#   <name>.shown      <PID> <start time> <ID of the notification> of the running download
#
# Whoever sends the signal has <name>.download locked meanwhile, and the launcher
# needs the same lock to remove the file. So the signal cannot hit the app, which
# keeps the PID and the start time of its launcher.

_deferred_DOWNLOAD_ID=""  # PID and start time, while this process is in the file
_deferred_ENDING=""       # end_download is running
_deferred_STOPPED_BEFORE="" # what <name>.stopped said when this launch began

# Result: _deferred_PROCESS_START, in clock ticks since the computer was started
process_start() {
  local line=""
  local -a fields
  { IFS= read -r line <"/proc/$1/stat"; } 2>/dev/null || return 1
  # The name of the program can contain anything
  read -r -a fields <<<"${line##*) }"
  _deferred_PROCESS_START="${fields[19]:-}"
  [ -n "$_deferred_PROCESS_START" ]
}

# Tell others what this process does. Needs the lock of the app.
#
# Usage: note_download <kind>
note_download() {
  local file="${_deferred_LOCK_FILE%.lock}.download" id
  [ -n "$_deferred_LOCK_FD" ] && process_start "$BASHPID" || return 0
  id="$BASHPID $_deferred_PROCESS_START"
  if (umask 077 && printf '%s\n' "$id $1" "${_deferred_OUT_PATHS[0]}" prepare >"$file.new" &&
    mv -fT -- "$file.new" "$file") 2>/dev/null; then
    _deferred_DOWNLOAD_ID="$id"
  fi
}

# The same for a launch that runs the app itself
#
# Usage: note_launch <arguments of the app>...
note_launch() {
  local kind=other
  ! opens_window "$@" || kind="${_deferred_OPEN_AFTER_DOWNLOAD/always/open}"
  note_download "$kind"
}

# Usage: note_progress <a line for the file>
note_progress() {
  if [ -n "$_deferred_DOWNLOAD_ID" ]; then
    { printf '%s\n' "$1" >>"${_deferred_LOCK_FILE%.lock}.download"; } 2>/dev/null || true
  fi
}

# Tell others which notification shows the progress. Not in a child process.
note_notification() {
  if [ -n "$_deferred_DOWNLOAD_ID" ] && [ "${_deferred_DOWNLOAD_ID%% *}" = "$BASHPID" ]; then
    (umask 077 && echo "$_deferred_DOWNLOAD_ID $1" >"${_deferred_LOCK_FILE%.lock}.shown") 2>/dev/null || true
  fi
}

# Has a second click closed that notification? See close_progress.
was_withdrawn() {
  [ -n "$_deferred_DOWNLOAD_ID" ] && [ ! -e "${_deferred_LOCK_FILE%.lock}.shown" ]
}

# Was there an answer to a click in the last seconds? GNOME shows one popup at a time.
# As long as the progress renews its own, the answer with the Stop button is not seen.
is_answering() {
  local notice="${_deferred_LOCK_FILE%.lock}.notice" now changed age
  [ -n "$_deferred_LOCK_FILE" ] && [ -e "$notice" ] || return 1
  printf -v now '%(%s)T' -1
  changed=$(stat -c %Y -- "$notice" 2>/dev/null) || return 1
  age=$((now - changed))
  # Less than 0 if the clock was set back
  [ "$age" -ge 0 ] && [ "$age" -lt "$_deferred_ANSWER_TIME" ]
}
_deferred_ANSWER_TIME=10 # seconds

# From here on, nobody stops this process any more. If somebody has just done it,
# the trap runs before this function returns.
end_download() {
  local file="${_deferred_LOCK_FILE%.lock}.download" fd
  # Not in a child process
  [ "${_deferred_DOWNLOAD_ID%% *}" = "$BASHPID" ] || return 0
  # A trap can come back here while the lines below wait for the lock. It then only
  # has to do the rest. Until the end, stopped_by_user needs the ID.
  if [ -z "$_deferred_ENDING" ]; then
    _deferred_ENDING=1
    if { exec {fd}<"$file"; } 2>/dev/null; then
      flock --wait 5 "$fd" || true
    fi
  fi
  rm -f -- "$file" "${file%.download}.shown" || true
  _deferred_DOWNLOAD_ID=""
  _deferred_ENDING=""
  [ -z "${fd:-}" ] || exec {fd}<&-
}

# Read what the launch with the lock does. Fails if there is no such process.
#
# Results: _deferred_RUNNING_ID, _deferred_RUNNING_KIND, _deferred_RUNNING_PATH,
# _deferred_RUNNING_PHASE
read_download() {
  local file="${_deferred_LOCK_FILE%.lock}.download" line pid start kind
  local -a lines=()
  [ -f "$file" ] && [ ! -L "$file" ] && [ -O "$file" ] || return 1
  { mapfile -t -n 1000 lines <"$file"; } 2>/dev/null || return 1
  [[ ${lines[0]:-} =~ ^([1-9][0-9]*)\ ([0-9]+)\ (open|ask|update|other)$ ]] || return 1
  pid="${BASH_REMATCH[1]}" start="${BASH_REMATCH[2]}" _deferred_RUNNING_KIND="${BASH_REMATCH[3]}"
  # Another process can have the PID by now
  [ -O "/proc/$pid" ] && process_start "$pid" && [ "$_deferred_PROCESS_START" = "$start" ] || return 1
  _deferred_RUNNING_ID="$pid $start"
  _deferred_RUNNING_PATH="${lines[1]:-}"
  _deferred_RUNNING_PHASE=""
  for line in "${lines[@]:2}"; do
    case "$line" in
      "opener "*)
        read -r _ pid start kind <<<"$line"
        if [[ $_deferred_RUNNING_KIND == @(update|other) ]] && process_start "$pid" &&
          [ "$_deferred_PROCESS_START" = "$start" ]; then
          _deferred_RUNNING_KIND="$kind"
        fi
        ;;
      *) _deferred_RUNNING_PHASE="$line" ;;
    esac
  done
}

# Result: _deferred_STOPPED_ID, empty if the user has stopped nothing yet
read_stopped() {
  _deferred_STOPPED_ID=""
  [ -n "$_deferred_LOCK_FILE" ] || return 0
  { IFS= read -r _deferred_STOPPED_ID <"${_deferred_LOCK_FILE%.lock}.stopped"; } 2>/dev/null || true
}

# Only a stop after this point is meant for this launch, too
remember_stopped() {
  find_lock_file || return 0
  read_stopped
  _deferred_STOPPED_BEFORE="$_deferred_STOPPED_ID"
}

# Has the user stopped the download that read_download has found? Its launcher can take
# a few seconds to end.
is_stopping() {
  read_stopped
  [ "$_deferred_STOPPED_ID" = "$_deferred_RUNNING_ID" ]
}

# Did the user stop this process, and not the end of the session or a signal from
# somewhere else?
# shellcheck disable=SC2329 # only used by update.sh
stopped_by_user() {
  read_stopped
  [ -n "$_deferred_DOWNLOAD_ID" ] && [ "$_deferred_STOPPED_ID" = "$_deferred_DOWNLOAD_ID" ]
}

# Stop a download, unless it has ended already. `deferred-apps stop` does the same.
#
# Usage: stop_download <the _deferred_RUNNING_ID of that download>
stop_download() {
  local base="${_deferred_LOCK_FILE%.lock}" fd status=1
  { exec {fd}<"$base.download"; } 2>/dev/null || return 1
  # The launcher may have removed the file before this process got the lock
  if flock --wait 5 "$fd" && [ "$base.download" -ef "/proc/self/fd/$fd" ] &&
    read_download && [ "$_deferred_RUNNING_ID" = "$1" ]; then
    # Launches that wait for this download must not start it again
    (umask 077 && echo "$1" >"$base.stopped.new" && mv -fT -- "$base.stopped.new" "$base.stopped") 2>/dev/null || true
    kill -TERM "${1%% *}" 2>/dev/null && status=0
    # A suspended process only ends once it goes on
    kill -CONT "${1%% *}" 2>/dev/null || true
  fi
  exec {fd}<&-
  return "$status"
}

# Is this a click on the entry in the menu, without a file or a link to open? Only
# the entry uses the path in libexec. Commands and scripts use the one in bin, and
# may need to know when the app has ended.
is_plain_click() {
  [[ $0 == */libexec/deferred-* ]] || return 1
  [ $# = 0 ] || [ "$*" = "$_deferred_MENU_ARGS" ] || return 1
  ! has_visible_terminal
}

# Is this launch sure to end with a window? The entry in the menu is there to open one,
# also with a file or a link. A command can get anything, such as --version, or a file
# that it only converts. Without the arguments of the entry, it may only print a help
# text. Over SSH, there is no display for a window.
opens_window() {
  local rest="$*"
  [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] || return 1
  [ "$rest" != "$_deferred_MENU_ARGS" ] || return 0
  [[ $0 == */libexec/deferred-* ]] || return 1
  rest="${rest#"$_deferred_MENU_ARGS"}"
  [[ " $rest" != *" -"* ]]
}

# Take the lock of the app before a download. A second click does not wait for it, if
# the launch that has the lock is going to open the app.
#
# Usage: lock_download <arguments of the app>...
lock_download() {
  try_lock || wait_for_lock "$@"
  # Without a lock, this launch has waited for nobody
  [ -n "$_deferred_LOCK_FD" ] || return 0
  read_stopped
  # Also if the app is there: it can be stopped when the download has just ended
  [ "$_deferred_STOPPED_ID" = "$_deferred_STOPPED_BEFORE" ] || exit_stopped
}

exit_stopped() {
  say "deferred-apps: $_deferred_PNAME was not started: its download was stopped"
  exit 1
}

wait_for_lock() {
  local try answered=""
  if is_plain_click "$@"; then
    for ((try = 0; try < 10; try++)); do
      if read_download; then
        # Another version, from before or after a rebuild, is not what was clicked. And
        # what was stopped does not open.
        if [ "$_deferred_RUNNING_PATH" = "${_deferred_OUT_PATHS[0]}" ] && ! is_stopping; then
          answer_click
          answered=1
        fi
        break
      fi
      # The other launch has just started, or has just ended
      ! flock --wait 0.1 "$_deferred_LOCK_FD" || return 0
    done
    # Also if the launcher was killed, but not Nix
    [ -n "$answered" ] ||
      notify normal "$_deferred_NOTIFICATION_TITLE" "Waiting for an earlier download to end..."
  fi
  say "deferred-apps: Waiting for another launch of $_deferred_PNAME that is downloading it"
  run_child flock "$_deferred_LOCK_FD" || true
}

# For a launch of an app that is there. The launch that downloaded it may be about to
# open it, and a second click should not open it twice. Exits only if that launch did
# open it, or if the user has stopped both.
#
# Usage: leave_to_first <arguments of the app>...
leave_to_first() {
  local fd line last=""
  # The file stays readable here after the other launch has removed it
  is_plain_click "$@" && find_lock_file &&
    { exec {fd}<"${_deferred_LOCK_FILE%.lock}.download"; } 2>/dev/null || return 0
  if read_download && [[ $_deferred_RUNNING_KIND == @(open|ask) ]] &&
    [ "$_deferred_RUNNING_PATH" = "${_deferred_OUT_PATHS[0]}" ] &&
    [[ $_deferred_RUNNING_PHASE == @(download|opens|[0-9]*) ]] && ! is_stopping; then
    # The download opens nothing, but another click waits for it and opens the app
    read -r _ _ line <&"$fd" || true
    [ "$_deferred_RUNNING_KIND" = "$line" ] || [ "$_deferred_RUNNING_KIND" = ask ] || exit_opened
    # It has the lock until it opens the app, asks if it should, or ends. If it asks,
    # this click is the answer.
    try_lock || until run_child flock --wait 10 "$_deferred_LOCK_FD" || ! read_download; do :; done
    release_lock
    while IFS= read -r line <&"$fd"; do last="$line"; done
    [ "$last" != opens ] || exit_opened
    ! is_stopping || exit_stopped
  fi
  exec {fd}<&-
}

exit_opened() {
  say "deferred-apps: $_deferred_PNAME was just opened by another launch"
  exit 0
}

# Tell the user that the app is on its way, and exit. Only returns if no other launch
# is going to open the app: then this one does.
answer_click() {
  local title="Still downloading: {app}" body="" end="It opens by itself when it is ready." waits=""
  if [[ $_deferred_RUNNING_KIND == @(update|other) ]]; then
    waits=1
    _deferred_RUNNING_KIND="$_deferred_OPEN_AFTER_DOWNLOAD"
    [ "$_deferred_RUNNING_KIND" = ask ] || _deferred_RUNNING_KIND=open
    if process_start "$BASHPID"; then
      { printf '%s\n' "opener $BASHPID $_deferred_PROCESS_START $_deferred_RUNNING_KIND" \
        >>"${_deferred_LOCK_FILE%.lock}.download"; } 2>/dev/null || true
    fi
  fi
  [ -z "$_deferred_UNPACKING" ] || title="Still unpacking: {app}"
  # It only asks if the download took long and the desktop has buttons
  [ "$_deferred_RUNNING_KIND" != ask ] || end="When it is ready, it opens or a notification asks you."
  case "$_deferred_RUNNING_PHASE" in
    prepare) [ -n "$_deferred_UNPACKING" ] || title="The download is starting: {app}" ;;
    question)
      title="Waiting for your answer: {app}"
      body="A dialog or a terminal asks if it may be downloaded. "
      end="${end/#It opens by itself/After that, it opens by itself}"
      ;;
    [1-9] | [1-9][0-9]) body="$_deferred_RUNNING_PHASE% done. " ;;
  esac
  if notifications_enabled; then
    # Like the download of an update: nobody has to wait for this process
    (
      set -m
      show_answer "$_deferred_RUNNING_ID" "$title" "$body$end" </dev/null >/dev/null 2>&1 &
    )
  fi
  [ -z "$waits" ] || return 0
  say "deferred-apps: $_deferred_PNAME is already being downloaded by another launch"
  exit 0
}

# notify-send reports the ID of a notification before it handles SIGINT. A signal in
# between ends it, but leaves the notification on the screen. So wait until it is ready.
#
# Usage: withdraw_notification <process ID of a notify-send that waits>
withdraw_notification() {
  local try key caught
  for ((try = 0; try < 30; try++)); do
    caught=""
    while read -r key caught; do
      [ "$key" != "SigCgt:" ] || break
    done 2>/dev/null <"/proc/$1/status" || break
    # A mask of signals in hexadecimal, SIGINT is the second bit
    case "$caught" in "" | *[2367abef]) break ;; esac
    sleep 0.1
  done
  kill -INT "$1"
}

# Close the popup with the progress, to make room for the answer. notify-send can only
# close what it shows, so it takes the place of that notification first.
#
# Usage: close_progress <the _deferred_RUNNING_ID of the download> <title>
close_progress() {
  local pid start id line fd
  { read -r pid start id <"${_deferred_LOCK_FILE%.lock}.shown"; } 2>/dev/null || return 0
  [ "$pid $start" = "$1" ] && [[ $id =~ ^[1-9][0-9]{0,9}$ ]] || return 0
  exec {fd}< <(exec env --default-signal=INT notify-send --urgency=low --print-id --wait \
    --hint=boolean:transient:true --replace-id="$id" -- "$2" 2>/dev/null)
  pid=$!
  if IFS= read -r -t 3 -u "$fd" line; then
    # For was_withdrawn, in the other launcher
    ! is_plasma || rm -f -- "${_deferred_LOCK_FILE%.lock}.shown" || true
    withdraw_notification "$pid" 2>/dev/null || true
  else
    kill "$pid" 2>/dev/null || true
  fi
  exec {fd}<&-
}

# Show the notification with the Stop button, until the download ends or the next
# click shows a newer one. Runs in the background.
#
# Usage: show_answer <the _deferred_RUNNING_ID of the download> <title> <body>
show_answer() {
  local notice="${_deferred_LOCK_FILE%.lock}.notice" self="$BASHPID" fd pid name title body
  local line shown="" newest status
  local -a options=(--urgency=normal --print-id --action=stop=Stop)
  close_files ""
  _deferred_LOCK_FD=""
  cd /
  (umask 077 && echo "$self" >"$notice") 2>/dev/null || true

  name=$(public_name)
  title="${2//\{app\}/"$name"}"
  body="$3"
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    options+=(--hint=boolean:transient:true)
  else
    options+=(--app-name="Deferred Apps" --icon="$_deferred_ICON")
  fi
  close_progress "$1" "${_deferred_NOTIFICATION_TITLE//\{app\}/"$name"}"
  # On SIGINT, notify-send closes the notification
  exec {fd}< <(exec env --default-signal=INT notify-send "${options[@]}" \
    ${_deferred_NOTIFICATION_ID:+--replace-id="$_deferred_NOTIFICATION_ID"} -- "$title" "$body" 2>/dev/null)
  pid=$!
  while :; do
    status=0
    IFS= read -r -t 1 -u "$fd" line || status=$?
    if [ "$status" = 0 ]; then
      if [ "$line" = stop ]; then
        stop_download "$1" || true
        return 0
      fi
      shown=1 # its ID
    elif [ "$status" -le 128 ]; then
      # Closed. Or it cannot have a button: then notify-send shows it without one, or,
      # if it is old, nothing at all.
      [ -n "$shown" ] || notify normal "$2" "$body"
      return 0
    else
      newest=""
      { IFS= read -r newest <"$notice"; } 2>/dev/null || true
      if [ "$newest" != "$self" ] || ! read_download || [ "$_deferred_RUNNING_ID" != "$1" ]; then
        withdraw_notification "$pid" 2>/dev/null || true
        return 0
      fi
    fi
  done
}
