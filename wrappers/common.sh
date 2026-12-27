# shellcheck shell=bash
#
# Functions shared by both modes.
#
# Keep stdout clean, it belongs to the app. Messages go to stderr.
#
# In messages and notifications, {app} stands for the name of the app: on the desktop
# the one in the menu, in the terminal and the log the one in the configuration.
#
# Variables: a name that the user has exported stays exported when it is assigned
# here, and the app would get the wrong value. So every global variable starts with
# _deferred_, and so does every local variable of a function that is still running
# when the app starts.

_deferred_OFFLINE="${DEFERRED_APPS_OFFLINE:-}" # 1 forbids downloads

# The first notification of a download
_deferred_NOTIFICATION_TITLE="Starting {app}..."
_deferred_NOTIFICATION_BODY="Downloading application (first run only)..."

_deferred_CHILD=""            # process to stop together with the wrapper
_deferred_LOCK_FD=""          # open while this launch holds the lock of the app
_deferred_LOCK_FILE=""        # with updates = "background", it names what is being downloaded.
                              # running.sh describes the files next to it
_deferred_LOG_FILE=""         # set when messages are also written to a log
_deferred_RESULT_FILE=""      # the log of an earlier launch, if this one changes its result
_deferred_CODE=""             # one word for the reason of a failure, for record_result
_deferred_BAR_SHOWN=""        # the terminal shows a progress line without a newline
_deferred_STORE_UNREACHABLE="" # the Nix store could not be asked
_deferred_TEMP_ROOTS=""       # directory with GC roots that only live during a download
_deferred_ROOT_ADDED=""       # the download has created the final GC root
_deferred_ROOT_UNKNOWN=""     # a link may be a leftover that Nix does not know
_deferred_ROOT_NAME="$_deferred_PNAME" # name of the final GC root
_deferred_STILL_USED=""       # set while an update is downloaded behind the app, see update.sh
_deferred_OLD_STARTS=""       # the old version starts instead of an update, see update.sh
_deferred_TOO_OLD=""          # why the version that is there does not start, see update.sh
_deferred_UNPACKING=""        # the app comes from this computer, see archive.sh
_deferred_NIX_OPTIONS=()      # settings for that

# ----------------------------------------------------------------------------
# Messages
# ----------------------------------------------------------------------------

has_terminal() {
  [ -t 2 ]
}

# Does somebody look at that terminal? A desktop that was started from a text console
# can pass the console on to its apps, but it covers it. Such an app has no controlling
# terminal, or a console (/dev/tty1 to 63) although there is a desktop.
has_visible_terminal() {
  local line device
  { read -r line <"/proc/$$/stat"; } 2>/dev/null || return 1
  read -r _ _ _ _ device _ <<<"${line##*) }"
  [ "$device" != 0 ] || return 1
  [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] || [ "$device" -le 1024 ] || [ "$device" -ge 1088 ]
}

# Does somebody see what this launch writes?
shows_messages() {
  has_terminal && has_visible_terminal
}

# Launches without a terminal keep the messages of the last download in a file
open_log() {
  if shows_messages || [ -n "$_deferred_LOG_FILE" ] || [ -z "$_deferred_STATE_DIR" ]; then
    return 0
  fi
  local file="$_deferred_STATE_DIR/log/$_deferred_PNAME.log"
  # Only use a log that can be written: the disk may be full
  if (umask 077 && mkdir -p "$_deferred_STATE_DIR/log" &&
    { printf 'Result: %-40s\n' "unfinished" && date; } >"$file") 2>/dev/null; then
    _deferred_LOG_FILE="$file"
  fi
}

# The first line of the log says in fixed words how the launch ended, for the command
# `deferred-apps doctor`. It always has the same length, so it can be replaced. The
# command knows the words, see START_FAILURES there.
#
# Usage: record_result <word> [<reason>]
record_result() {
  local file="${_deferred_LOG_FILE:-$_deferred_RESULT_FILE}"
  [ -n "$file" ] || return 0
  { printf 'Result: %-40s\n' "$*" 1<>"$file"; } 2>/dev/null || true
}

# The app starts now, so a failure in the log is over. If the old version starts
# instead of an update, what the log says about the download of the update stays. A log
# is empty if the disk was full.
record_start() {
  local line="" file="$_deferred_STATE_DIR/log/$_deferred_PNAME.log"
  [ -f "$file" ] || return 0
  { IFS= read -r line <"$file"; } 2>/dev/null || true
  case "${_deferred_OLD_STARTS:+old }$line" in
    "Result: started "* | "old Result: update-"* | "old Result: unfinished "*) ;;
    "" | "Result: "* | "old Result: "*)
      _deferred_RESULT_FILE="$file"
      record_result "started"
      ;;
  esac
}

# Remove the progress line, so that other output starts on an empty line
clear_progress() {
  [ -n "$_deferred_BAR_SHOWN" ] || return 0
  printf '\r\033[K' >&2 || true
  _deferred_BAR_SHOWN=""
}

say() {
  clear_progress
  printf '%s\n' "$1" >&2 || true
  if [ -n "$_deferred_LOG_FILE" ]; then
    printf '%s\n' "$1" >>"$_deferred_LOG_FILE" || true
  fi
}

# Name of the app for the title of notifications
public_name() {
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    echo "an application"
  else
    printf '%s\n' "$_deferred_DISPLAY_NAME"
  fi
}

# For the text of notifications and dialogs. There, the desktop understands markup, and
# before that the programs replace backslash sequences.
escape_text() {
  local text=${1//\\/"\\\\"}
  text=${text//&/"&amp;"}
  text=${text//</"&lt;"}
  printf '%s\n' "${text//>/"&gt;"}"
}

public_name_in_text() {
  escape_text "$(public_name)"
}

_deferred_NOTIFICATION_ID="" # the notification to replace, empty before the first one
_deferred_CAN_REPLACE=1      # old versions of notify-send cannot replace notifications

notifications_enabled() {
  [ "$_deferred_SHOW_NOTIFICATION" = "1" ] && command -v notify-send >/dev/null 2>&1
}

# Show a notification, or replace the one this launch already shows.
#
# notify-send runs in the foreground, so that the app never inherits it as a
# child, but only for a moment: some desktops do not answer. Its errors are
# hidden. Without a desktop session (SSH, a console) it only prints errors, which
# would bury the ones that matter.
#
# Usage: notify <urgency> <title> <body> [<option of notify-send>...]
notify() {
  notifications_enabled || return 0

  local name title body status=0
  name=$(public_name)
  title="${2//\{app\}/"$name"}"
  name=$(public_name_in_text)
  body="${3//\{app\}/"$name"}"
  local -a options=(--urgency="$1" "${@:4}")
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    options+=(--hint=boolean:transient:true)
  else
    options+=(--app-name="Deferred Apps" --icon="$_deferred_ICON")
  fi

  if [ -n "$_deferred_CAN_REPLACE" ]; then
    local -a replacing=(--print-id ${_deferred_NOTIFICATION_ID:+--replace-id="$_deferred_NOTIFICATION_ID"})
    if [[ " ${*:4} " == *" --expire-time=0 "* ]] && [ -z "$_deferred_WATCH_FD" ]; then
      watch_notification "${replacing[@]}" "${options[@]}" -- "$title" "$body" || status=$?
      [ "$status" != 0 ] || return 0
    fi
    if [ "$status" != 124 ]; then
      status=0
      _deferred_NOTIFICATION_ID=$(unlocked timeout 3 notify-send "${options[@]}" "${replacing[@]}" \
        -- "$title" "$body" 2>/dev/null </dev/null) || status=$?
      if [ "$status" = 0 ]; then
        note_notification "$_deferred_NOTIFICATION_ID"
        return 0
      fi
    fi
    _deferred_NOTIFICATION_ID=""
    _deferred_CAN_REPLACE=""
  fi
  if [ "$status" = 124 ] ||
    ! (unlocked timeout 3 notify-send "${options[@]}" -- "$title" "$body") >/dev/null 2>&1 </dev/null; then
    # Nobody listens, so do not lose time on the next one
    _deferred_SHOW_NOTIFICATION=0
  fi
}

# On Plasma, the notification with the progress has no time limit. An update must not bring
# it back if the user has closed it. So its notify-send runs until it is closed. If the
# launcher is killed, that process closes it.
_deferred_WATCH_FD="" # at its end once that notify-send has ended
_deferred_WATCHER=""  # its PID

# Returns 124 if nobody answers, and 1 if this is not possible, for example with an old
# notify-send.
#
# Usage: watch_notification <argument of notify-send>...
watch_notification() {
  local id status=0
  exec {_deferred_WATCH_FD}< <(unlocked env --default-signal=INT setpriv --pdeathsig INT \
    notify-send --wait "$@" 2>/dev/null </dev/null)
  _deferred_WATCHER=$!
  # Not with `read`: a signal would interrupt it, and nobody would know the ID
  id=$(timeout 3 head -n 1 <&"$_deferred_WATCH_FD") || status=$?
  if [[ $id =~ ^[1-9][0-9]*$ ]]; then
    _deferred_NOTIFICATION_ID="$id"
    note_notification "$id"
    return 0
  fi
  end_watch || true
  [ "$status" = 124 ] || status=1
  return "$status"
}

# Before the launcher ends or turns into the app. The notification stays. Returns the
# exit status of notify-send.
end_watch() {
  local status=0
  [ -n "$_deferred_WATCH_FD" ] || return 0
  : "${_deferred_WATCHER:=$!}"
  # If it has ended, another process can have the PID
  if ! read -r -t 0 -u "$_deferred_WATCH_FD"; then
    kill -TERM "$_deferred_WATCHER" 2>/dev/null || true
    # As in stop_child
    kill -CONT "$_deferred_WATCHER" 2>/dev/null || true
  fi
  wait "$_deferred_WATCHER" 2>/dev/null || status=$?
  exec {_deferred_WATCH_FD}<&-
  _deferred_WATCH_FD="" _deferred_WATCHER=""
  return "$status"
}

# Has the user closed the progress? Then it stays closed. After a second click, which
# closes it, too, it comes back.
check_watch() {
  [ -n "$_deferred_WATCH_FD" ] && read -r -t 0 -u "$_deferred_WATCH_FD" || return 0
  if end_watch && ! was_withdrawn; then
    _deferred_NOTIFICATION_ID=""
    [ -z "$_deferred_LOCK_FILE" ] || rm -f -- "${_deferred_LOCK_FILE%.lock}.shown" || true
  fi
}

# Only replaces a notification, never adds one
update_notification() {
  check_watch
  if [ -n "$_deferred_NOTIFICATION_ID" ]; then
    notify "$@"
  fi
}

# Make the next notification a new one, instead of replacing the one on the screen.
# Some desktops show no popup for one that is replaced (Plasma).
#
# Usage: retire_notification <title for the old one, until it disappears>
retire_notification() {
  update_notification low "$1" "" --expire-time=1
  _deferred_NOTIFICATION_ID=""
}

# Plasma closes a popup after 5 seconds. An update of the notification does not bring it
# back.
is_plasma() {
  case ":${XDG_CURRENT_DESKTOP:-}:" in *:KDE:*) ;; *) return 1 ;; esac
}

# Report a failed launch and exit. Desktop launches have no visible stderr, so
# this also sends a notification.
#
# Usage: die <message> [<details for stderr and the log> [<exit status>]]
die() {
  local message="$1" details="${2:-}"
  open_log
  say "deferred-apps: ${message//\{app\}/"$_deferred_PNAME"}"
  if [ -n "$details" ]; then
    say ""
    say "$details"
  fi
  record_result "${_deferred_STILL_USED:+update-}failed" "${_deferred_CODE:-other}"

  [ -z "$_deferred_STILL_USED" ] || note_failed_update "$1"
  # Before the notification, which can take seconds: a click must not hear that the app
  # is still being downloaded
  end_download
  message+="${_deferred_TOO_OLD:+ $_deferred_TOO_OLD}"
  # The path of the log contains the name of the app
  if [ -n "$_deferred_LOG_FILE" ] && [ "$_deferred_NOTIFICATION_DETAIL" != "generic" ]; then
    message+=$'\n'"Details: $(escape_text "$_deferred_LOG_FILE")"
  fi
  if [ -n "$_deferred_STILL_USED" ]; then
    retire_notification "The update of {app} was not downloaded"
    notify normal "The update of {app} could not be downloaded" \
      "You are still using $_deferred_STILL_USED. $message"
  else
    ! is_plasma || retire_notification "Failed to start {app}"
    notify normal "Failed to start {app}" "$message"
  fi
  exit "${3:-1}"
}

# ----------------------------------------------------------------------------
# Child processes and signals
# ----------------------------------------------------------------------------

remove_temp_roots() {
  if [ -n "$_deferred_TEMP_ROOTS" ]; then
    rm -rf -- "$_deferred_TEMP_ROOTS"
    _deferred_TEMP_ROOTS=""
  fi
}

# Remove the temporary roots, also those of a launch that was killed. They would
# protect the package forever.
clean_temp_roots() {
  local dir
  remove_temp_roots
  [ -n "$_deferred_GC_ROOT_DIR" ] || return 0
  for dir in "$_deferred_GC_ROOT_DIR/.download-$_deferred_PNAME-"??????; do
    [ -d "$dir" ] || continue
    # With the lock, no other launch of this app is using them
    [ -n "$_deferred_LOCK_FD" ] || take_lock
    [ -n "$_deferred_LOCK_FD" ] || return 0
    rm -rf -- "$dir"
  done
}

# A signal can come after a child has started, but before its process ID is in
# _deferred_CHILD. So call this first: stop_child then sees if there is a new child.
expect_child() {
  _deferred_CHILD="after ${!:-}"
}

# shellcheck disable=SC2329 # called by traps
stop_child() {
  case "$_deferred_CHILD" in
    "" | "after ${!:-}") return 0 ;;
    after*) _deferred_CHILD=$! ;;
  esac
  kill -TERM "$_deferred_CHILD" 2>/dev/null || true
  # Ctrl+Z suspends it, too, and then it only ends once it goes on
  kill -CONT "$_deferred_CHILD" 2>/dev/null || true
}

# Whoever stops the launcher also stops the download
# shellcheck disable=SC2329 # called by the traps at the end of this file
stop_launch() {
  trap '' HUP INT TERM
  stop_child
  clean_up
  say "deferred-apps: Stopped before $_deferred_PNAME was started"
  record_result "stopped"
  update_notification low "Stopped" "{app} was not started." --expire-time=2000
  # End the way the signal would have ended us
  trap - "$1"
  kill -s "$1" "$$"
}

# shellcheck disable=SC2329 # called by the traps at the end of this file
clean_up() {
  end_watch || true
  remove_temp_roots
  end_download
}

# Bash only handles a signal once a foreground command has ended. So everything
# that can take long runs in the background while the wrapper waits for it.
run_child() {
  local _deferred_status=0
  expect_child
  "$@" <&0 &
  _deferred_CHILD=$!
  wait "$_deferred_CHILD" || _deferred_status=$?
  _deferred_CHILD=""
  return "$_deferred_status"
}

# Run a command that does not get the lock, for programs that are not part of the
# download: whatever they leave running would keep the app locked. Replaces the
# shell, so only for subshells and run_child.
unlocked() {
  [ -z "$_deferred_LOCK_FD" ] || exec {_deferred_LOCK_FD}>&-
  exec "$@"
}

# Close the files that a process in the background got from the launcher, so that
# nobody who reads from the app waits for it. Bash reads this script from 255.
#
# Usage: close_files <file descriptor to keep, or empty>
close_files() {
  local fd
  for fd in /proc/self/fd/*; do
    fd="${fd##*/}"
    case "$fd" in
      0 | 1 | 2 | 255 | "$1" | *[!0-9]*) ;;
      *) exec {fd}>&- ;;
    esac
  done
}

# Turn the JSON log of Nix into lines that are easy to read for bash. They start
# with \001 and a letter:
#   S<download>|<unpacked>  size of what is missing, in the words of Nix
#   P<percent>              share of the unpacked bytes that is in the store. Comes
#                           again after some more bytes if the number is the same
#   B<text>                 a build starts
#   E                       no build is running any more
#   W                       something has to be built
# All other lines are warnings, errors, or the output of the command.
#
# Numbers in the JSON: activity 100 copies a store path and 105 builds one.
# Result 105 is the progress of an activity, result 106 the expected total.
#
# Text from a server must not control the terminal, so `clean` removes control characters,
# also U+0080 to U+009F in UTF-8.
# shellcheck disable=SC2016
_deferred_NIX_LOG_FILTER='
  function number(key,    rest) {
    if (!match($0, "\"" key "\":[0-9]+")) return -1
    rest = substr($0, RSTART, RLENGTH)
    sub(/^.*:/, "", rest)
    return rest
  }
  function text(key,    rest, result, char) {
    if (!match($0, "\"" key "\":\"")) return ""
    rest = substr($0, RSTART + RLENGTH)
    result = ""
    while (match(rest, /["\\]/)) {
      result = result substr(rest, 1, RSTART - 1)
      if (substr(rest, RSTART, 1) == "\"") break
      char = substr(rest, RSTART + 1, 1)
      if (char == "u") { # only control characters, mostly colors
        rest = substr(rest, RSTART + 6)
        sub(/^\[[0-9;]*m/, "", rest)
        continue
      }
      result = result (char == "n" ? "\n" : char == "t" ? "\t" : char)
      rest = substr(rest, RSTART + 2)
    }
    return result
  }
  function clean(line) {
    gsub(/[\001-\010\013-\037\177]/, "", line)
    gsub(/\302[\200-\237]/, "", line)
    return line
  }
  function emit(line) { print line; fflush() }

  !/^@nix / { emit(clean($0)); next }
  /"action":"result"/ {
    type = number("type")
    if (type != 105 && type != 106) next
    fields = $0
    sub(/^.*"fields":\[/, "", fields)
    split(fields, field, /[],]/)
    if (type == 106) {
      if (field[1] == 100 && field[2] + 0 > expected) expected = field[2] + 0
      next
    }
    id = number("id")
    if (!(id in copied)) next
    done += field[1] - copied[id]
    copied[id] = field[1]
    percent = expected > 0 ? int(100 * done / expected) : 0
    if (percent > 99) percent = 99
    if (percent > last) last = percent
    else if (done - told < 16384) next
    told = done
    emit("\001P" (last + 0))
    next
  }
  /"action":"start"/ {
    type = number("type")
    if (type == 100) copied[number("id")] = 0
    if (type == 105) {
      builds[number("id")]
      running++
      emit("\001B" clean(text("text")))
    }
    next
  }
  /"action":"stop"/ {
    id = number("id")
    if (!(id in builds)) next
    delete builds[id]
    if (--running == 0) emit("\001E")
    next
  }
  /"action":"msg"/ {
    message = text("msg")
    if (message ~ /fetched \(.* download, .* unpacked\)/) {
      sub(/^.*fetched \(/, "", message)
      sub(/ unpacked\).*$/, "", message)
      sub(/ download, /, "|", message)
      emit("\001S" message)
    } else if (message ~ /derivations? will be built/) {
      emit("\001W")
    } else if (number("level") <= 1) emit(clean(message))
  }
'

# Run a Nix command and follow what it reports.
#
# Results:
#   _deferred_NIX_ERRORS      warnings and errors
#   _deferred_NIX_OUTPUT      what the command printed to stdout, one element per line
#   _deferred_DOWNLOAD_SIZE, _deferred_UNPACKED_SIZE   as printed by Nix, empty if unknown
#   _deferred_WILL_BUILD      1 if something has to be built
#
# Usage: run_nix <show progress: 1 or empty> <command>...
run_nix() {
  local show="$1" log_fd event_fd out_fd line part partial="" patience="" status=0
  shift
  _deferred_NIX_ERRORS=""
  _deferred_NIX_OUTPUT=()
  _deferred_PERCENT=0 _deferred_BUILDING="" _deferred_STALLED=""

  # Results never share a pipe with messages: an error page of a cache is part of a
  # message and could look like a result. They are short, so they fit into the pipe.
  exec {out_fd}<> <(:)
  expect_child
  # LC_ALL=C: explain_failure looks for English messages
  if command -v awk >/dev/null 2>&1; then
    exec {log_fd}< <(LC_ALL=C exec "$@" --log-format internal-json 2>&1 >&"$out_fd" </dev/null)
    _deferred_CHILD=$!
    exec {event_fd}< <(LC_ALL=C exec awk "$_deferred_NIX_LOG_FILTER" <&"$log_fd")
    exec {log_fd}<&-
    # Without awk, there is no progress that could stop
    [ -z "$show" ] || patience="$_deferred_STALL_AFTER"
  else
    exec {event_fd}< <(LC_ALL=C exec "$@" 2>&1 >&"$out_fd" </dev/null)
    _deferred_CHILD=$!
  fi

  [ -z "$_deferred_ON_SLOW" ] || patience=3
  while [ "$status" = 0 ]; do
    IFS= read -r ${patience:+-t "$patience"} -u "$event_fd" part || status=$?
    line="$partial$part"
    if [ "$status" -gt 128 ]; then
      # Nothing happened for a while
      status=0
      partial="$line"
      if [ -n "$_deferred_ON_SLOW" ]; then
        "$_deferred_ON_SLOW"
        _deferred_ON_SLOW="" patience=""
      else
        show_stall
      fi
      continue
    fi
    partial=""
    case "$line" in
      "") ;;
      $'\001S'*)
        line="${line#??}"
        # Errors from a cache can contain any text, and Bash runs commands in what it
        # calculates with
        [[ $line =~ ^[0-9]+(\.[0-9]+)?\ [KMGT]iB\|[0-9]+(\.[0-9]+)?\ [KMGT]iB$ ]] || continue
        _deferred_DOWNLOAD_SIZE="${line%%|*}"
        _deferred_UNPACKED_SIZE="${line#*|}"
        [ -z "$show" ] || show_size
        ;;
      $'\001W') _deferred_WILL_BUILD=1 ;;
      $'\001P'*) [ -z "$show" ] || show_progress "${line#??}" ;;
      $'\001B'*)
        _deferred_BUILDING=1
        [ -z "$show" ] || say "${line#??}"
        ;;
      $'\001E') _deferred_BUILDING="" ;;
      # Not a problem: with gcRoot = false, nobody expects the app to stay
      *"you did not specify '--add-root'"*) ;;
      *)
        _deferred_NIX_ERRORS+="$line"$'\n'
        [ -z "$show" ] || say "$line"
        ;;
    esac
  done
  exec {event_fd}<&-

  status=0
  wait "$_deferred_CHILD" || status=$?
  _deferred_CHILD=""
  # This shell also holds the other end, so there is no end of file
  while read -r -t 0 -u "$out_fd" && IFS= read -r -t 1 -u "$out_fd" line; do
    _deferred_NIX_OUTPUT+=("$line")
  done
  exec {out_fd}>&-
  return "$status"
}
_deferred_ON_SLOW="" # function that run_nix calls once if Nix is silent for 3 seconds

show_size() {
  if [ -n "$_deferred_UNPACKING" ]; then
    say "Unpacking $_deferred_PNAME: $_deferred_UNPACKED_SIZE"
    # Nothing is downloaded, so later messages must not mention a download
    _deferred_DOWNLOAD_SIZE=""
    return 0
  fi
  say "Downloading $_deferred_PNAME: $_deferred_DOWNLOAD_SIZE ($_deferred_UNPACKED_SIZE unpacked)"
  update_notification "$_deferred_SIZE_URGENCY" "$_deferred_NOTIFICATION_TITLE" \
    "$_deferred_NOTIFICATION_BODY"$'\n'"Download size: $_deferred_DOWNLOAD_SIZE" "${_deferred_PROGRESS_OPTIONS[@]}"
  _deferred_LAST_UPDATE=$SECONDS
}
_deferred_LAST_UPDATE=0
_deferred_PROGRESS_OPTIONS=() # for notify-send
_deferred_SIZE_URGENCY=low
_deferred_PROGRESS_PAUSE=2 # seconds between two updates of the notification

# Usage: update_status <text>
update_status() {
  local -a bar=(--hint=int:value:"$_deferred_PERCENT")
  _deferred_LAST_UPDATE=$SECONDS
  ! is_answering || return 0
  # Xfce shows a bar instead of the text, as for the volume
  case "${XDG_CURRENT_DESKTOP:-}" in *[Xx][Ff][Cc][Ee]*) bar=() ;; esac
  update_notification low "$_deferred_NOTIFICATION_TITLE" "$_deferred_NOTIFICATION_BODY"$'\n'"$1" "${bar[@]}" \
    "${_deferred_PROGRESS_OPTIONS[@]}"
}

show_progress() {
  local pause=$((SECONDS - _deferred_LAST_UPDATE))
  if [ "$1" = "$_deferred_PERCENT" ] && [ -z "$_deferred_STALLED" ]; then
    return 0
  fi
  _deferred_PERCENT="$1"
  note_progress "$1"
  if has_terminal && [ "${TERM:-dumb}" != "dumb" ]; then
    printf '\r\033[K%s: %s%%' "$_deferred_PNAME" "$1" >&2
    _deferred_BAR_SHOWN=1
  fi
  # Less than 0 if the clock was set back
  if [ -n "$_deferred_STALLED" ] || [ "$pause" -ge "$_deferred_PROGRESS_PAUSE" ] || [ "$pause" -lt 0 ]; then
    _deferred_STALLED=""
    update_status "$1% done${_deferred_DOWNLOAD_SIZE:+, download size: $_deferred_DOWNLOAD_SIZE}"
  fi
}

# Nix itself only gives up after 5 minutes without data. Says it once, until there is
# progress again.
show_stall() {
  local text="No progress for $_deferred_STALL_AFTER seconds, still trying. If this goes on, check your network."
  # A build can also be the download of a file from the maker of the app
  if [ -n "$_deferred_UNPACKING" ]; then
    text="No progress for $_deferred_STALL_AFTER seconds, still unpacking. The disk may be busy."
  elif [ -n "$_deferred_BUILDING" ]; then
    text="Nix is building it on this computer or gets files for that. This can take long."
  elif [ "$_deferred_PERCENT" -gt 0 ]; then
    text="$_deferred_PERCENT% done. $text"
  fi
  [ "$text" != "$_deferred_STALLED" ] || return 0
  # Says it later, or nobody would see it
  ! is_answering || return 0
  _deferred_STALLED="$text"
  say "$text"
  update_status "$text"
}
_deferred_STALL_AFTER=30 # seconds

# ----------------------------------------------------------------------------
# Presence
# ----------------------------------------------------------------------------

# Are all these store paths valid? An existing directory is not enough: failed
# builds and interrupted downloads leave incomplete ones behind.
#
# Asking Nix costs some 50 ms, so the answer is remembered until logout, together
# with the inode and the time of the directory. Both change if it is replaced.
is_present() {
  local path identity="" known="" stamp="$_deferred_SESSION_DIR/$_deferred_PNAME.valid" answer
  for path; do
    [ -e "$path" ] || return 1
  done

  if [ -n "$_deferred_SESSION_DIR" ]; then
    identity=$(stat -c '%n %i %Y' -- "$@" 2>/dev/null) || identity=""
    if [ -n "$identity" ] && [ -r "$stamp" ]; then
      # Every launch comes through here, and $(<file) would start a process
      IFS= read -r -d '' known <"$stamp" || true
      if [ "$known" = "$identity"$'\n' ]; then
        return 0
      fi
    fi
  fi

  if answer=$(LC_ALL=C nix-store --check-validity "$@" 2>&1 </dev/null); then
    _deferred_ROOT_UNKNOWN=1
    if [ -n "$identity" ]; then
      (umask 077 && mkdir -p "$_deferred_SESSION_DIR" && echo "$identity" >"$stamp") 2>/dev/null || true
    fi
    return 0
  fi
  case "$answer" in
    *"is not valid"*) return 1 ;;
  esac
  # Nix cannot be asked, for example because this user may not. A package that
  # somebody else installed still works, so try it.
  _deferred_STORE_UNREACHABLE=1
}

# Result: _deferred_LOCK_FILE, which may not exist yet. Fails if there can be no lock.
find_lock_file() {
  local dir="${_deferred_SESSION_DIR:-${_deferred_DATA_DIR:+$_deferred_DATA_DIR/locks}}"
  [ -n "$dir" ] && command -v flock >/dev/null 2>&1 || return 1
  _deferred_LOCK_FILE="$dir/$_deferred_PNAME.lock"
}

# Only one launch of an app downloads at a time, the others wait for it. Without
# flock they all ask Nix, which is correct but shows every message twice.
#
# Returns 1 if another launch holds the lock.
try_lock() {
  find_lock_file || return 0
  if ! (umask 077 && mkdir -p "${_deferred_LOCK_FILE%/*}" && : >>"$_deferred_LOCK_FILE") 2>/dev/null; then
    _deferred_LOCK_FILE=""
    return 0
  fi
  exec {_deferred_LOCK_FD}>>"$_deferred_LOCK_FILE"
  flock --nonblock "$_deferred_LOCK_FD"
}

take_lock() {
  if ! try_lock; then
    say "deferred-apps: Waiting for another launch of $_deferred_PNAME that is downloading it"
    run_child flock "$_deferred_LOCK_FD" || true
  fi
}

release_lock() {
  if [ -n "$_deferred_LOCK_FD" ]; then
    end_download
    exec {_deferred_LOCK_FD}>&-
    _deferred_LOCK_FD=""
  fi
}

# ----------------------------------------------------------------------------
# GC roots
# ----------------------------------------------------------------------------

wants_gc_root() {
  [ "$_deferred_GC_ROOT" = "1" ] && [ -n "$_deferred_GC_ROOT_DIR" ] && [ -z "$_deferred_STORE_UNREACHABLE" ]
}

# The roots must point to this version of the package, not to an older one.
#
# This only looks at the links. Nix may not know them, for example if the home
# directory is older than the Nix store. See _deferred_ROOT_UNKNOWN.
has_gc_root() {
  local path number=1 link
  for path; do
    link="$_deferred_GC_ROOT_DIR/$_deferred_ROOT_NAME"
    [ "$number" = 1 ] || link+="-$number"
    { [ -L "$link" ] && [ "$link" -ef "$path" ]; } || return 1
    number=$((number + 1))
  done
}

# Protect store paths from garbage collection. Failing to do so is not fatal.
# For several paths, Nix names the roots <name>, <name>-2, ...
ensure_gc_root() {
  if [ "$_deferred_GC_ROOT" = "1" ] && [ -z "$_deferred_GC_ROOT_DIR" ]; then
    say "deferred-apps: No GC root for $_deferred_PNAME: neither HOME nor XDG_DATA_HOME is set"
  fi
  wants_gc_root || return 0
  local number link="$_deferred_GC_ROOT_DIR/$_deferred_ROOT_NAME"
  local -a links=("$link")
  # Adding a root again is harmless, but takes time. So trust the links, except
  # after a download and on the first launch of a session.
  if [ -z "$_deferred_ROOT_ADDED" ] && { [ -n "$_deferred_ROOT_UNKNOWN" ] || ! has_gc_root "$@"; }; then
    if ! mkdir -p "$_deferred_GC_ROOT_DIR" ||
      ! nix-store --add-root "$link" --indirect -r "$@" >/dev/null </dev/null; then
      say "deferred-apps: Could not create a GC root for $_deferred_PNAME"
    fi
  fi
  # With keepFor, a timer removes roots by the date of the link, see
  # lib/keep-for.nix. So every launch renews that date.
  if [ "$_deferred_KEEP_FOR" = "1" ]; then
    for ((number = 2; number <= $#; number++)); do
      links+=("$link-$number")
    done
    touch --no-dereference --no-create -- "${links[@]}" 2>/dev/null || true
  fi
}

# Create a directory for roots that protect a download until ensure_gc_root adds
# the final ones. Nix names the roots of a derivation after its outputs, so they
# cannot be the final ones.
#
# Result: _deferred_TEMP_ROOTS, empty if there is no need for roots or no way to have them
make_temp_roots() {
  _deferred_TEMP_ROOTS=""
  if wants_gc_root && mkdir -p "$_deferred_GC_ROOT_DIR"; then
    _deferred_TEMP_ROOTS=$(mktemp -d "$_deferred_GC_ROOT_DIR/.download-$_deferred_PNAME-XXXXXX") || _deferred_TEMP_ROOTS=""
  fi
}

# ----------------------------------------------------------------------------
# Before a download
# ----------------------------------------------------------------------------

# "1.5 GiB" -> 1639, rounded up
to_mib() {
  local whole="${1%%[. ]*}" tenth=0
  [[ $1 =~ ^[0-9]+(\.[0-9]+)?\ [KMGT]iB$ ]] || { echo 1 && return; }
  case "$1" in *.*) tenth="${1#*.}" && tenth="${tenth:0:1}" ;; esac
  case "$1" in
    *TiB) echo $((whole * 1048576 + (tenth + 1) * 104858)) ;;
    *GiB) echo $((whole * 1024 + (tenth + 1) * 103)) ;;
    *MiB) echo $((whole + 1)) ;;
    *) echo 1 ;;
  esac
}

check_free_space() {
  local free verb=downloaded
  [ -z "$_deferred_UNPACKING" ] || verb=unpacked
  [ "$_deferred_MIN_FREE_SPACE_MB" -gt 0 ] || return 0
  free=$(df -Pk "${_deferred_OUT_PATHS[0]%/*}" 2>/dev/null | {
    read -r _
    # The name in the first column can contain spaces
    IFS= read -r free && [[ $free =~ [[:space:]]([0-9]+)[[:space:]]+[0-9]+%[[:space:]] ]] &&
      echo $((BASH_REMATCH[1] / 1024))
  }) || return 0
  if [ $((free - $(to_mib "${_deferred_UNPACKED_SIZE:-0}"))) -lt "$_deferred_MIN_FREE_SPACE_MB" ]; then
    _deferred_CODE="low-space"
    die "{app} was not $verb: not enough free disk space." \
      "It needs ${_deferred_UNPACKED_SIZE:-an unknown amount}, and $free MiB are free.
The option minFreeSpaceMb keeps $_deferred_MIN_FREE_SPACE_MB MiB free."
  fi
}

# zenity ends with the status that variables such as ZENITY_CANCEL and DIALOG_ESC hold.
# With a 0 in one of them, Cancel would be a yes. Only for run_child: it replaces the
# shell, so the app still gets the variables.
# shellcheck disable=SC2329 # called by run_child
ask_zenity() {
  unset -v "${!ZENITY_@}" "${!DIALOG_@}"
  unlocked zenity --question "$@"
}

ask_user() {
  local answer details="size unknown" question
  if [ -n "$_deferred_WILL_BUILD" ]; then
    details="${_deferred_DOWNLOAD_SIZE:+$_deferred_DOWNLOAD_SIZE, }parts of it will be built on this computer"
  elif [ -n "$_deferred_DOWNLOAD_SIZE" ]; then
    details="$_deferred_DOWNLOAD_SIZE"
  fi
  question="Download $(public_name_in_text) ($details)$_deferred_OVER_METERED?"
  # A dialog needs a desktop
  if [ -t 0 ] && has_terminal && { has_visible_terminal || [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; }; then
    printf 'Download %s (%s)%s? [y/N] ' "$_deferred_PNAME" "$details" "$_deferred_OVER_METERED" >&2
    read -r answer || answer=""
    case "$answer" in
      [yY] | [yY][eE][sS]) return 0 ;;
    esac
  elif command -v zenity >/dev/null 2>&1; then
    run_child ask_zenity --title="Download" --text="$question" >/dev/null 2>&1 && return 0
  elif command -v kdialog >/dev/null 2>&1; then
    run_child unlocked kdialog --title "Download" --yesno "<qt>$question</qt>" >/dev/null 2>&1 && return 0
  else
    _deferred_CODE="cannot-ask"
    die "{app} was not downloaded: ${_deferred_OVER_METERED:+this connection is metered, and }there is no way to ask for confirmation." \
      "Start it from a terminal, or install zenity or kdialog."
  fi
  say "deferred-apps: $_deferred_PNAME was not downloaded, as you asked"
  record_result "declined"
  exit 1
}

# With confirmDownload = "metered": does NetworkManager say (1) or guess (3) that the
# connection is metered? Without an answer, it is not. busctl is part of systemd. It
# does not start NetworkManager if that is off.
is_metered() {
  local answer
  if [ "$_deferred_CONFIRM_DOWNLOAD" != "metered" ] || ! command -v busctl >/dev/null 2>&1; then
    return 1
  fi
  answer=$(unlocked timeout 3 busctl --system --auto-start=no --timeout=2 get-property \
    org.freedesktop.NetworkManager /org/freedesktop/NetworkManager \
    org.freedesktop.NetworkManager Metered 2>/dev/null </dev/null) || return 1
  [ "$answer" = "u 1" ] || [ "$answer" = "u 3" ]
}

# Everything that has to happen before Nix may download something
#
# The mode defines look_up_size. It sets _deferred_DOWNLOAD_SIZE,
# _deferred_UNPACKED_SIZE and _deferred_WILL_BUILD.
prepare_download() {
  local _deferred_ask=""
  if [ "$_deferred_OFFLINE" = "1" ]; then
    _deferred_CODE="offline"
    die "{app} is not downloaded yet, and offline mode is on."
  fi

  if [ "$_deferred_CONFIRM_DOWNLOAD" = "ask" ]; then
    _deferred_ask=1
  elif is_metered; then
    _deferred_ask=1
    _deferred_OVER_METERED=" over this metered connection"
  fi
  if [ -n "$_deferred_ask" ] || [ "$_deferred_MIN_FREE_SPACE_MB" -gt 0 ]; then
    look_up_size
    check_free_space
  fi
  if [ -n "$_deferred_ask" ]; then
    note_progress question
    record_result "asking"
    ask_user
    record_result "unfinished"
    SECONDS=0 # for ask_to_open: the time since the user did something
  fi
  announce_download
}

announce_download() {
  # GNOME shows no popup for low urgency, and then a click seems to do nothing. A
  # terminal shows the download itself.
  local urgency=normal
  ! shows_messages || urgency="$_deferred_SIZE_URGENCY"
  if is_plasma; then
    # The popup stays until the download ends. An earlier one may be closed already.
    retire_notification "$_deferred_NOTIFICATION_TITLE"
    _deferred_PROGRESS_OPTIONS=(--expire-time=0)
  fi
  notify "$urgency" "$_deferred_NOTIFICATION_TITLE" "$_deferred_NOTIFICATION_BODY" "${_deferred_PROGRESS_OPTIONS[@]}"
  note_progress download
}
_deferred_OVER_METERED="" # words for the question
_deferred_DOWNLOAD_SIZE=""
_deferred_UNPACKED_SIZE=""
_deferred_WILL_BUILD=""

# ----------------------------------------------------------------------------
# Failures
# ----------------------------------------------------------------------------

in_sandbox() {
  [ -e /.flatpak-info ] || [ -n "${FLATPAK_ID:-}" ]
}

# Prints a second line of advice on systems that enforce SELinux
selinux_hint() {
  if [ -r /sys/fs/selinux/enforce ]; then
    echo "SELinux may be the reason: see the audit log, or run \`sudo selinux-why\` if you use nixos-selinux."
  fi
}

_deferred_NETWORK_ERROR="Could( not|n't) (resolve|connect)|Failed to connect|Network is unreachable|"
_deferred_NETWORK_ERROR+="Temporary failure in name resolution|Timeout was reached|Connection timed out"
# The address of a cache in a message about its metadata. Some versions of Nix print it
# with the password, which must not get into a notification. Nor may markup, which an
# error page can contain.
_deferred_CACHE_URL="'([a-z0-9+]+://)([^/']*@)?([^'[:space:]<>&\\]*)/([a-z0-9]+\\.narinfo|nix-cache-info)"
# Nix does not even try to use the network
_deferred_NO_NETWORK="have Internet access"

# A server answered, but did not deliver
_deferred_INTERRUPTED="unable to download '|\(curl error: |Connection reset by peer"
_deferred_DAMAGED="(hash|size) mismatch importing|failed to read compressed data|bad archive:"
# Nix asked a binary cache for one of its own files
_deferred_CACHE_FILE="(\.narinfo|\.nar(\.[a-z0-9]+)?|/nix-cache-info)(\?[^']*)?'"
# How Nix ends if no cache has a package, but also after every failed download. The last
# one is all that Lix says.
_deferred_CACHE_MISS="no substituter that can build it|build these paths|is not valid|build of '[^']*' failed"
_deferred_BUILD_FAILED="Build failed|Cannot build|builder for .* failed"
# Warnings that are about something else
_deferred_HARMLESS="unknown (setting|experimental feature)|ignoring the client-specified setting|"
_deferred_HARMLESS+="is a restricted setting|is dirty"

# Nix goes on after a warning, for example without a cache that does not answer.
# So the errors tell the reason, and the warnings at most a part of it.
#
# Usage: split_messages <messages of Nix>
# Results:
#   _deferred_ERRORS
#   _deferred_WARNINGS      with the lines that belong to them
#   _deferred_UNREACHABLE   binary caches that did not answer
#   _deferred_UNEXPLAINED   1 if Nix said more than that no cache has the package
#   _deferred_ANSWERS       the errors that are about a download. The log of a failed
#                           build is in the errors too, and can mention anything
#   _deferred_GONE          1 if a server does not have a file that a build needs
split_messages() {
  local line kind=error answer curl=""
  _deferred_ERRORS="" _deferred_WARNINGS="" _deferred_UNREACHABLE="" _deferred_UNEXPLAINED=""
  _deferred_ANSWERS="" _deferred_GONE=""
  while IFS= read -r line; do
    case "$line" in
      warning:*) kind=warning ;;
      error:*) kind=error ;;
    esac
    if [[ $line =~ ^(warning|error):.*[^[:space:]] &&
      ! $line =~ $_deferred_CACHE_MISS|$_deferred_HARMLESS ]]; then
      _deferred_UNEXPLAINED=1
    fi
    if [ "$kind" = error ]; then
      _deferred_ERRORS+="$line"$'\n'
      # Nix itself, or curl in the build of nixpkgs' fetchurl. That one tries several
      # servers, so the last answer counts, and only if all of them failed.
      answer=""
      case "$line" in
        *"unable to download '"* | *"NAR info file '"*) answer="$line" ;;
        *"curl: ("*) curl="$line" ;;
        *"cannot download "*" from any mirror"*) answer="$curl" curl="" ;;
      esac
      if [ -n "$answer" ]; then
        _deferred_ANSWERS+="$answer"$'\n'
        if [[ $answer =~ ("HTTP error"|"returned error:")" "(404|410) && ! $answer =~ $_deferred_CACHE_FILE ]]; then
          _deferred_GONE=1
        fi
      fi
      continue
    fi
    _deferred_WARNINGS+="$line"$'\n'
    if [[ $line =~ $_deferred_NETWORK_ERROR && $line != *"retrying in"* && $line =~ $_deferred_CACHE_URL ]] &&
      [[ " $_deferred_UNREACHABLE " != *" ${BASH_REMATCH[1]}${BASH_REMATCH[3]} "* ]]; then
      _deferred_UNREACHABLE+="${_deferred_UNREACHABLE:+ }${BASH_REMATCH[1]}${BASH_REMATCH[3]}"
    fi
  # Not <<<, which needs a file for a long text, and the disk can be full
  done < <(printf '%s\n' "$1")
}

blame_server() {
  _deferred_CODE="server-error"
  _deferred_CAUSE="the download was interrupted, or the server reported an error."
  _deferred_ADVICE="Try again, or later if the server has a problem."
}

# Something has answered, but it was not the file that Nix wanted. Fails if the
# messages do not say so.
#
# Usage: explain_answer <messages>
explain_answer() {
  if [[ $1 =~ "certificate has expired"|"certificate is not yet valid" ]]; then
    _deferred_CODE="certificate"
    _deferred_CAUSE="the certificate of the server is not valid today."
    printf -v _deferred_ADVICE '%s\n%s %(%Y-%m-%d %H:%M)T.' \
      "Often the clock of this computer is wrong. If it is right, try again later." "It says" -1
  elif [[ $1 =~ "SSL peer certificate"|"SSL certificate problem"|"NAR info file ".*" is corrupt: expecting" ]]; then
    _deferred_CODE="intercepted"
    _deferred_CAUSE="something else seems to answer in place of the server."
    _deferred_ADVICE="Often this is the login page of a Wi-Fi network, or the proxy of a company.
Open any web page, log in if it asks you to, and try again."
  elif [[ $1 =~ "HTTP error 407"|"response 407" ]]; then
    _deferred_CODE="proxy-login"
    _deferred_CAUSE="the proxy of this network wants a login."
  elif [[ $1 =~ "HTTP error 401" ]]; then
    _deferred_CODE="login"
    _deferred_CAUSE="the server wants a login."
    if [[ $1 =~ $_deferred_CACHE_FILE": HTTP error 401" ]]; then
      _deferred_ADVICE="This is a private binary cache. Nix takes the password from its netrc-file."
    elif [[ $1 =~ "://api.github.com/"[^\']*"': HTTP error 401" ]]; then
      _deferred_ADVICE="GitHub refused the token in the access-tokens setting of Nix. It may have expired."
    fi
  elif [[ $1 =~ "HTTP error 429" ]]; then
    _deferred_CODE="too-many-requests"
    _deferred_CAUSE="the server got too many requests from this network."
    _deferred_ADVICE="Wait some minutes and try again."
  else
    return 1
  fi
}

# Find the reason in the messages of Nix
#
# Usage: explain_failure <messages>
# Results: _deferred_CAUSE (short), _deferred_CODE (the same as one word),
# _deferred_ADVICE (for stderr and the log)
explain_failure() {
  _deferred_ADVICE=""
  split_messages "$1"
  if ! command -v nix-store >/dev/null 2>&1; then
    _deferred_CODE="no-nix"
    _deferred_CAUSE="Nix was not found in PATH."
  elif [[ $1 =~ cannot\ connect\ to\ socket|not\ allowed\ to\ connect|cannot\ open\ connection\ to\ remote ]]; then
    if in_sandbox; then
      _deferred_CODE="sandbox"
      _deferred_CAUSE="it runs inside a sandbox that cannot reach Nix."
      _deferred_ADVICE="Start it once outside the sandbox to download it."
    elif [[ $1 =~ "ermission denied"|"not allowed to connect" ]]; then
      _deferred_CODE="nix-refused"
      _deferred_CAUSE="the Nix daemon refused this user."
      _deferred_ADVICE="Ask the administrator to download it, or to allow this user to use Nix
(nix.settings.allowed-users on NixOS).
$(selinux_hint)"
    else
      _deferred_CODE="no-daemon"
      _deferred_CAUSE="the Nix daemon is not running."
    fi
  elif [[ $1 =~ "No space left on device"|"Disk quota exceeded"|"disk is full" ]]; then
    _deferred_CODE="disk-full"
    _deferred_CAUSE="the disk is full."
    _deferred_ADVICE="Free some space on the disk that Nix names above. If it is the one with
the Nix store, this helps: nix-collect-garbage"
  # Also if the source code for a build could not be downloaded
  elif [[ $_deferred_ERRORS =~ $_deferred_NETWORK_ERROR ]]; then
    _deferred_CODE="no-network"
    _deferred_CAUSE="no network connection to the server."
  elif [[ $_deferred_ERRORS == *"hash mismatch in fixed-output derivation"* ]]; then
    _deferred_CODE="file-replaced"
    _deferred_CAUSE="a file that it needs is not the expected one. Usually its maker has replaced it."
    _deferred_ADVICE="Trying again rarely helps. A newer nixpkgs usually knows the new file: update
it and rebuild. If this network has a login page, log in first and try again."
  elif [ -n "$_deferred_GONE" ] && [[ $_deferred_ERRORS =~ $_deferred_BUILD_FAILED ]]; then
    _deferred_CODE="file-gone"
    _deferred_CAUSE="a file that it needs is no longer on the server of its maker."
    _deferred_ADVICE="Trying again rarely helps. A newer nixpkgs usually has a version that can still
be downloaded: update it and rebuild."
  elif explain_answer "$_deferred_ANSWERS"; then
    :
  elif [[ $_deferred_ERRORS =~ $_deferred_INTERRUPTED ]]; then
    blame_server
  elif [[ $_deferred_ERRORS =~ $_deferred_DAMAGED ]]; then
    _deferred_CODE="damaged"
    _deferred_CAUSE="the downloaded data is damaged."
    _deferred_ADVICE="Try again. If that does not help, the copy in the binary cache is damaged."
  elif [[ $_deferred_ERRORS =~ "lacks a signature"|"lacks a valid signature"|"not signed by" ]]; then
    _deferred_CODE="signature"
    _deferred_CAUSE="its signature is not trusted."
  elif [[ $_deferred_ERRORS =~ $_deferred_BUILD_FAILED ]]; then
    if [[ $_deferred_WARNINGS == *"$_deferred_NO_NETWORK"* ]]; then
      _deferred_CODE="no-network"
      _deferred_CAUSE="no network connection, and it could not be built here."
    else
      _deferred_CODE="build-failed"
      _deferred_CAUSE="it could not be built."
    fi
    _deferred_ADVICE="${_deferred_UNREACHABLE:+These servers could not be reached, they may have it: $_deferred_UNREACHABLE}"
  elif [[ $_deferred_ERRORS =~ $_deferred_CACHE_MISS ]]; then
    if [[ $_deferred_WARNINGS =~ "lacks a valid signature"|"not signed by" ]]; then
      _deferred_CODE="signature"
      _deferred_CAUSE="its signature is not trusted."
    elif [ -n "$_deferred_UNREACHABLE" ] && [ -z "$_deferred_DOWNLOAD_SIZE" ]; then
      _deferred_CODE="caches-unreachable"
      _deferred_CAUSE="no binary cache that could be reached has it. No connection to: $_deferred_UNREACHABLE"
      _deferred_ADVICE="Try again when the connection works. If that does not help:
$(cache_advice)"
    elif [[ $_deferred_WARNINGS =~ $_deferred_NETWORK_ERROR|$_deferred_NO_NETWORK ]]; then
      _deferred_CODE="no-network"
      _deferred_CAUSE="no network connection to the server."
    elif explain_answer "$_deferred_WARNINGS"; then
      :
    elif [[ $_deferred_WARNINGS =~ $_deferred_INTERRUPTED ]]; then
      blame_server
    # If Nix knows the size, a cache has the package
    elif [ -n "$_deferred_UNEXPLAINED$_deferred_DOWNLOAD_SIZE" ]; then
      _deferred_CODE="nix-error"
      _deferred_CAUSE="Nix reported an error."
    else
      _deferred_CODE="not-in-cache"
      _deferred_CAUSE="it is not in any binary cache."
      _deferred_ADVICE=$(cache_advice)
    fi
  # Nothing else explains it
  elif [[ $_deferred_WARNINGS =~ $_deferred_NETWORK_ERROR|$_deferred_NO_NETWORK ]]; then
    _deferred_CODE="no-network"
    _deferred_CAUSE="no network connection to the server."
  else
    _deferred_CODE="nix-error"
    _deferred_CAUSE="Nix reported an error."
  fi
}

# Usage: die_download <messages of Nix> [<store path>]
die_download() {
  explain_failure "$1"
  die "Could not download {app}: $_deferred_CAUSE" "${2:+Store path: $2
}$_deferred_ADVICE"
}

# ----------------------------------------------------------------------------
# Start
# ----------------------------------------------------------------------------

# Is the program a script for an interpreter that does not exist?
lacks_interpreter() {
  local first="" interpreter
  IFS= read -r -n 256 first 2>/dev/null <"$1" || true
  [ "${first:0:2}" = "#!" ] || return 1
  read -r interpreter _ <<<"${first:2}"
  [ ! -e "$interpreter" ]
}

# Hand over to the app. Nothing of the wrapper stays behind.
#
# Usage: run_app <executable> <arguments>...
run_app() {
  local _deferred_program="$1" _deferred_status _deferred_programs
  shift

  if [ ! -e "$_deferred_program" ]; then
    _deferred_programs=$(cd "${_deferred_program%/*}" 2>/dev/null && echo *) || _deferred_programs="none"
    _deferred_CODE="no-executable"
    die "{app} lacks the configured executable. Set the 'exe' option to the right name." \
      "Missing: $_deferred_program
Available: $_deferred_programs"
  fi

  clear_progress
  [ "$_deferred_OPEN_AFTER_DOWNLOAD" != "ask" ] || ask_to_open
  end_watch || true
  note_progress opens
  release_lock
  record_start
  trap - HUP INT TERM PIPE EXIT
  # Try it even if it looks forbidden, so that the refusal is logged
  shopt -s execfail
  # The app gets all of these options if the user exports SHELLOPTS
  set +euo pipefail
  # quick.sh may have tried it already. Twice would only repeat the message of bash.
  _deferred_status="$_deferred_EXEC_STATUS"
  if [ -z "$_deferred_status" ]; then
    [ -z "$_deferred_POSIXLY_CORRECT" ] || export POSIXLY_CORRECT=y
    exec "$_deferred_program" "$@"
    _deferred_status=$?
    set +o posix
  fi
  set -euo pipefail
  # Some versions of bash return 126 for both reasons
  if [ "$_deferred_status" = 127 ] || { [ -r "$_deferred_program" ] && lacks_interpreter "$_deferred_program"; }; then
    _deferred_CODE="missing-file"
    die "{app} is downloaded, but a file that it needs to start is missing." \
      "Not started: $_deferred_program
The program named in its first line, or its dynamic loader, does not exist." "$_deferred_status"
  elif [ -x "$_deferred_program" ]; then
    _deferred_CODE="not-startable"
    die "{app} is downloaded, but this system could not start it." \
      "Not started: $_deferred_program
It may be made for another kind of processor, or a security policy refused it.
$(selinux_hint)" "$_deferred_status"
  fi
  _deferred_CODE="not-allowed"
  die "{app} is downloaded, but this session may not run it." \
    "Refused: $_deferred_program
$(selinux_hint)" "$_deferred_status"
}

trap 'stop_launch HUP' HUP
trap 'stop_launch INT' INT
trap 'stop_launch TERM' TERM
# Whoever reads the messages can end before the download does. Without a trap, that ends
# this process, too. An empty one would also hold for Nix and the app.
trap : PIPE
trap clean_up EXIT
