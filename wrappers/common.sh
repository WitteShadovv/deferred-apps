# shellcheck shell=bash
#
# Functions shared by both modes.
#
# Keep stdout clean, it belongs to the app. Messages go to stderr.
#
# In messages and notifications, {app} stands for the name of the app.

[ "${DEFERRED_APPS_OFFLINE:-}" != "1" ] || OFFLINE=1

# Directory of this session. It is private to the user and gone after logout.
SESSION_DIR="${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/deferred-apps}"
# Empty if there is no home directory, for example in some services
DATA_DIR="${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}"
DATA_DIR="${DATA_DIR:+$DATA_DIR/deferred-apps}"
STATE_DIR="${XDG_STATE_HOME:-${HOME:+$HOME/.local/state}}"
STATE_DIR="${STATE_DIR:+$STATE_DIR/deferred-apps}"
GC_ROOT_DIR="${DATA_DIR:+$DATA_DIR/gcroots}"

CHILD=""            # process to stop together with the wrapper
LOCK_FD=""          # open while this launch holds the lock of the app
LOG_FILE=""         # set when messages are also written to a log
BAR_SHOWN=""        # the terminal shows a progress line without a newline
STORE_UNREACHABLE="" # the Nix store could not be asked
TEMP_ROOTS=""       # directory with GC roots that only live during a download

# ----------------------------------------------------------------------------
# Messages
# ----------------------------------------------------------------------------

has_terminal() {
  [ -t 2 ]
}

# Launches without a terminal keep the messages of the last download in a file
open_log() {
  if has_terminal || [ -n "$LOG_FILE" ] || [ -z "$STATE_DIR" ]; then
    return 0
  fi
  local file="$STATE_DIR/log/$PNAME.log"
  if (umask 077 && mkdir -p "$STATE_DIR/log" && date >"$file") 2>/dev/null; then
    LOG_FILE="$file"
  fi
}

say() {
  if [ -n "$BAR_SHOWN" ]; then
    printf '\r\033[K' >&2
    BAR_SHOWN=""
  fi
  printf '%s\n' "$1" >&2 || true
  if [ -n "$LOG_FILE" ]; then
    printf '%s\n' "$1" >>"$LOG_FILE" || true
  fi
}

# Name of the app for notifications and dialogs
public_name() {
  if [ "$NOTIFICATION_DETAIL" = "generic" ]; then
    echo "an application"
  else
    echo "$PNAME"
  fi
}

NOTIFICATION_ID="" # the notification to replace, empty before the first one
CAN_REPLACE=1      # old versions of notify-send cannot replace notifications

notifications_enabled() {
  [ "$SHOW_NOTIFICATION" = "1" ] && command -v notify-send >/dev/null 2>&1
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
  body="${3//\{app\}/"$name"}"
  local -a options=(--urgency="$1" "${@:4}")
  if [ "$NOTIFICATION_DETAIL" = "generic" ]; then
    options+=(--hint=boolean:transient:true)
  else
    options+=(--app-name="Deferred Apps" --icon="$ICON")
  fi

  if [ -n "$CAN_REPLACE" ]; then
    NOTIFICATION_ID=$(timeout 3 notify-send "${options[@]}" --print-id \
      ${NOTIFICATION_ID:+--replace-id="$NOTIFICATION_ID"} \
      -- "$title" "$body" 2>/dev/null </dev/null) || status=$?
    if [ "$status" = 0 ]; then
      return 0
    fi
    NOTIFICATION_ID=""
    CAN_REPLACE=""
  fi
  if [ "$status" = 124 ] ||
    ! timeout 3 notify-send "${options[@]}" -- "$title" "$body" >/dev/null 2>&1 </dev/null; then
    # Nobody listens, so do not lose time on the next one
    SHOW_NOTIFICATION=0
  fi
}

# Only replaces a notification, never adds one
update_notification() {
  if [ -n "$NOTIFICATION_ID" ]; then
    notify "$@"
  fi
}

# Report a failed launch and exit. Desktop launches have no visible stderr, so
# this also sends a notification.
#
# Usage: die <message> [<details for stderr and the log> [<exit status>]]
die() {
  local message="$1" details="${2:-}"
  open_log
  say "deferred-apps: ${message//\{app\}/"$PNAME"}"
  if [ -n "$details" ]; then
    say ""
    say "$details"
  fi

  # The path of the log contains the name of the app
  if [ -n "$LOG_FILE" ] && [ "$NOTIFICATION_DETAIL" != "generic" ]; then
    message+=$'\n'"Details: $LOG_FILE"
  fi
  notify normal "Failed to start {app}" "$message"
  exit "${3:-1}"
}

# ----------------------------------------------------------------------------
# Child processes and signals
# ----------------------------------------------------------------------------

remove_temp_roots() {
  if [ -n "$TEMP_ROOTS" ]; then
    rm -rf -- "$TEMP_ROOTS"
    TEMP_ROOTS=""
  fi
}

# Whoever stops the launcher also stops the download
# shellcheck disable=SC2329 # called by the traps at the end of this file
stop_launch() {
  trap '' HUP INT TERM
  if [ -n "$CHILD" ]; then
    kill -TERM "$CHILD" 2>/dev/null || true
  fi
  remove_temp_roots
  say "deferred-apps: Stopped before $PNAME was started"
  update_notification low "Stopped" "{app} was not started." --expire-time=2000
  # End the way the signal would have ended us
  trap - "$1"
  kill -s "$1" "$$"
}

# Bash only handles a signal once a foreground command has ended. So everything
# that can take long runs in the background while the wrapper waits for it.
run_child() {
  local status=0
  "$@" <&0 &
  CHILD=$!
  wait "$CHILD" || status=$?
  CHILD=""
  return "$status"
}

# Turn the JSON log of Nix into lines that are easy to read for bash. They start
# with \001 and a letter:
#   S<download>|<unpacked>  size of what is missing, in the words of Nix
#   P<percent>              share of the unpacked bytes that is in the store
#   B<text>                 a build starts
# All other lines are warnings, errors, or the output of the command.
#
# Numbers in the JSON: activity 100 copies a store path and 105 builds one.
# Result 105 is the progress of an activity, result 106 the expected total.
# shellcheck disable=SC2016
NIX_LOG_FILTER='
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
      if (char == "u") {
        # Only control characters are escaped like this, mostly colors
        rest = substr(rest, RSTART + 6)
        sub(/^\[[0-9;]*m/, "", rest)
        continue
      }
      result = result (char == "n" ? "\n" : char == "t" ? "\t" : char)
      rest = substr(rest, RSTART + 2)
    }
    return result
  }
  function emit(line) { print line; fflush() }

  !/^@nix / { emit($0); next }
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
    if (percent > last) { last = percent; emit("\001P" percent) }
    next
  }
  /"action":"start"/ {
    type = number("type")
    if (type == 100) copied[number("id")] = 0
    if (type == 105) emit("\001B" text("text"))
    next
  }
  /"action":"msg"/ {
    message = text("msg")
    if (message ~ /fetched \(.* download, .* unpacked\)/) {
      sub(/^.*fetched \(/, "", message)
      sub(/ unpacked\).*$/, "", message)
      sub(/ download, /, "|", message)
      emit("\001S" message)
    } else if (number("level") <= 1) emit(message)
  }
'

# Run a Nix command and follow what it reports.
#
# Results: NIX_ERRORS (warnings and errors), NIX_OUTPUT (lines of the command
# that are JSON or store paths), DOWNLOAD_SIZE and UNPACKED_SIZE (as printed by
# Nix, empty if unknown).
#
# Usage: run_nix <show progress: 1 or empty> <command>...
run_nix() {
  local show="$1" log_fd event_fd line part partial="" status=0
  shift
  NIX_ERRORS=""
  NIX_OUTPUT=()

  # LC_ALL=C: explain_failure looks for English messages
  if command -v awk >/dev/null 2>&1; then
    exec {log_fd}< <(LC_ALL=C exec "$@" --log-format internal-json 2>&1 </dev/null)
    CHILD=$!
    exec {event_fd}< <(LC_ALL=C exec awk "$NIX_LOG_FILTER" <&"$log_fd")
    exec {log_fd}<&-
  else
    exec {event_fd}< <(LC_ALL=C exec "$@" 2>&1 </dev/null)
    CHILD=$!
  fi

  while [ "$status" = 0 ]; do
    IFS= read -r ${ON_SLOW:+-t 3} -u "$event_fd" part || status=$?
    line="$partial$part"
    if [ "$status" -gt 128 ]; then
      # Nothing happened for a while
      status=0
      partial="$line"
      "$ON_SLOW"
      ON_SLOW=""
      continue
    fi
    partial=""
    case "$line" in
      "") ;;
      $'\001S'*)
        line="${line#??}"
        DOWNLOAD_SIZE="${line%%|*}"
        UNPACKED_SIZE="${line#*|}"
        [ -z "$show" ] || show_size
        ;;
      $'\001P'*) [ -z "$show" ] || show_progress "${line#??}" ;;
      $'\001B'*) [ -z "$show" ] || say "${line#??}" ;;
      # Not a problem: with gcRoot = false, nobody expects the app to stay
      *"you did not specify '--add-root'"*) ;;
      "[{"* | /*) NIX_OUTPUT+=("$line") ;;
      *)
        NIX_ERRORS+="$line"$'\n'
        [ -z "$show" ] || say "$line"
        ;;
    esac
  done
  exec {event_fd}<&-

  status=0
  wait "$CHILD" || status=$?
  CHILD=""
  return "$status"
}
ON_SLOW="" # function that run_nix calls once if Nix is silent for 3 seconds

show_size() {
  say "Downloading $PNAME: $DOWNLOAD_SIZE ($UNPACKED_SIZE unpacked)"
  update_notification low "$NOTIFICATION_TITLE" \
    "$NOTIFICATION_BODY"$'\n'"Download size: $DOWNLOAD_SIZE"
  LAST_UPDATE=$SECONDS
}
LAST_UPDATE=0

show_progress() {
  if has_terminal && [ "${TERM:-dumb}" != "dumb" ]; then
    printf '\r\033[K%s: %s%%' "$PNAME" "$1" >&2
    BAR_SHOWN=1
  fi
  if [ $((SECONDS - LAST_UPDATE)) -ge 2 ]; then
    LAST_UPDATE=$SECONDS
    update_notification low "$NOTIFICATION_TITLE" \
      "$NOTIFICATION_BODY"$'\n'"$1% done${DOWNLOAD_SIZE:+, download size: $DOWNLOAD_SIZE}" --hint=int:value:"$1"
  fi
}

# ----------------------------------------------------------------------------
# Presence
# ----------------------------------------------------------------------------

# Are all these store paths valid? An existing directory is not enough: failed
# builds and interrupted downloads leave incomplete ones behind.
#
# Asking Nix costs some 50 ms, so the answer is remembered until logout, together
# with the inode and the time of the directory. Both change if it is replaced.
is_present() {
  local path identity="" known="" stamp="$SESSION_DIR/$PNAME.valid" answer
  for path; do
    [ -e "$path" ] || return 1
  done

  if [ -n "$SESSION_DIR" ]; then
    identity=$(stat -c '%n %i %Y' -- "$@" 2>/dev/null) || identity=""
    if [ -n "$identity" ] && [ -r "$stamp" ]; then
      # Every launch comes through here, and $(<file) would start a process
      IFS= read -r -d '' known <"$stamp" || true
      if [ "$known" = "$identity"$'\n' ]; then
        return 0
      fi
    fi
  fi

  if answer=$(LC_ALL=C nix-store --check-validity "$@" 2>&1); then
    if [ -n "$identity" ]; then
      (umask 077 && mkdir -p "$SESSION_DIR" && echo "$identity" >"$stamp") 2>/dev/null || true
    fi
    return 0
  fi
  case "$answer" in
    *"is not valid"*) return 1 ;;
  esac
  # Nix cannot be asked, for example because this user may not. A package that
  # somebody else installed still works, so try it.
  STORE_UNREACHABLE=1
}

# Only one launch of an app downloads at a time, the others wait for it. Without
# flock they all ask Nix, which is correct but shows every message twice.
take_lock() {
  local dir="${SESSION_DIR:-${DATA_DIR:+$DATA_DIR/locks}}" file
  if [ -z "$dir" ] || ! command -v flock >/dev/null 2>&1; then
    return 0
  fi
  file="$dir/$PNAME.lock"
  if ! (umask 077 && mkdir -p "$dir" && : >>"$file") 2>/dev/null; then
    return 0
  fi
  exec {LOCK_FD}>>"$file"
  if ! flock --nonblock "$LOCK_FD"; then
    say "deferred-apps: Waiting for another launch of $PNAME that is downloading it"
    run_child flock "$LOCK_FD" || true
  fi
}

release_lock() {
  if [ -n "$LOCK_FD" ]; then
    exec {LOCK_FD}>&-
    LOCK_FD=""
  fi
}

# ----------------------------------------------------------------------------
# GC roots
# ----------------------------------------------------------------------------

wants_gc_root() {
  [ "$GC_ROOT" = "1" ] && [ -n "$GC_ROOT_DIR" ] && [ -z "$STORE_UNREACHABLE" ]
}

warn_no_gc_root() {
  say "deferred-apps: Could not create a GC root for $PNAME"
}

# The roots must point to this version of the package, not to an older one
has_gc_root() {
  local path number=1 link
  for path; do
    link="$GC_ROOT_DIR/$PNAME"
    [ "$number" = 1 ] || link+="-$number"
    { [ -L "$link" ] && [ "$link" -ef "$path" ]; } || return 1
    number=$((number + 1))
  done
}

# Protect store paths from garbage collection. Failing to do so is not fatal.
# For several paths, Nix names the roots <name>, <name>-2, ...
ensure_gc_root() {
  if [ "$GC_ROOT" = "1" ] && [ -z "$GC_ROOT_DIR" ]; then
    say "deferred-apps: No GC root for $PNAME: neither HOME nor XDG_DATA_HOME is set"
  fi
  if ! wants_gc_root || has_gc_root "$@"; then
    return 0
  fi
  if ! mkdir -p "$GC_ROOT_DIR" ||
    ! nix-store --add-root "$GC_ROOT_DIR/$PNAME" --indirect -r "$@" >/dev/null; then
    warn_no_gc_root
  fi
}

# Download or build with a GC root from the start, so that no garbage collection
# can come in between.
#
# Nix names the roots of a derivation after its outputs. So for a derivation, the
# download is protected by temporary roots, until ensure_gc_root adds the final
# ones.
#
# Usage: realise <store path or derivation>
realise() {
  local -a root=()
  if wants_gc_root && mkdir -p "$GC_ROOT_DIR"; then
    case "$1" in
      *.drv | *.drv!*)
        if TEMP_ROOTS=$(mktemp -d "$GC_ROOT_DIR/.download-XXXXXX"); then
          root=(--add-root "$TEMP_ROOTS/root" --indirect)
        fi
        ;;
      *) root=(--add-root "$GC_ROOT_DIR/$PNAME" --indirect) ;;
    esac
  fi
  run_nix 1 nix-store --realise "$1" "${root[@]}"
}

# ----------------------------------------------------------------------------
# Before a download
# ----------------------------------------------------------------------------

CHECK_PASSED=""

# The command of the user decides if a download may start now
run_pre_download_check() {
  if [ -z "$PRE_DOWNLOAD_CHECK" ] || [ -n "$CHECK_PASSED" ]; then
    return 0
  fi
  DEFERRED_APP_NAME="$PNAME" DEFERRED_APP_PATH="${OUT_PATHS[0]:-}" \
    run_child /bin/sh -c "$PRE_DOWNLOAD_CHECK" >&2 ||
    die "{app} was not downloaded: the check before downloads failed."
  CHECK_PASSED=1
}

# "1.5 GiB" -> 1639, rounded up
to_mib() {
  local whole="${1%%[. ]*}" tenth=0
  case "$1" in *.*) tenth="${1#*.}" && tenth="${tenth:0:1}" ;; esac
  case "$1" in
    *TiB) echo $((whole * 1048576 + (tenth + 1) * 104858)) ;;
    *GiB) echo $((whole * 1024 + (tenth + 1) * 103)) ;;
    *MiB) echo $((whole + 1)) ;;
    *) echo 1 ;;
  esac
}

check_free_space() {
  local free
  [ "$MIN_FREE_SPACE_MB" -gt 0 ] || return 0
  free=$(df -Pk "${OUT_PATHS[0]%/*}" 2>/dev/null | {
    read -r _
    read -r _ _ _ free _ && echo $((free / 1024))
  }) || return 0
  if [ $((free - $(to_mib "${UNPACKED_SIZE:-0}"))) -lt "$MIN_FREE_SPACE_MB" ]; then
    die "{app} was not downloaded: not enough free disk space." \
      "It needs ${UNPACKED_SIZE:-an unknown amount}, and $free MiB are free.
The option minFreeSpaceMb keeps $MIN_FREE_SPACE_MB MiB free."
  fi
}

ask_user() {
  local answer name question
  name=$(public_name)
  question="Download $name (${DOWNLOAD_SIZE:-size unknown})?"
  if [ -t 0 ] && has_terminal; then
    printf 'Download %s (%s)? [y/N] ' "$PNAME" "${DOWNLOAD_SIZE:-size unknown}" >&2
    read -r answer || answer=""
    case "$answer" in
      [yY] | [yY][eE][sS]) return 0 ;;
    esac
  elif command -v zenity >/dev/null 2>&1; then
    run_child zenity --question --no-markup --title="Download" --text="$question" \
      >/dev/null 2>&1 && return 0
  elif command -v kdialog >/dev/null 2>&1; then
    run_child kdialog --title "Download" --yesno "$question" >/dev/null 2>&1 && return 0
  else
    die "{app} was not downloaded: there is no way to ask for confirmation." \
      "Start it from a terminal, or install zenity or kdialog."
  fi
  say "deferred-apps: $PNAME was not downloaded, as you asked"
  exit 1
}

# Everything that has to happen before Nix may download something
#
# Usage: prepare_download <store path or derivation to look up the size of>...
prepare_download() {
  local target
  [ "$OFFLINE" != "1" ] ||
    die "{app} is not downloaded yet, and offline mode is on."
  run_pre_download_check

  if [ "$CONFIRM_DOWNLOAD" = "ask" ] || [ "$MIN_FREE_SPACE_MB" -gt 0 ]; then
    DOWNLOAD_SIZE="" UNPACKED_SIZE=""
    for target; do
      run_nix "" nix-store --realise "$target" --dry-run || true
      [ -z "$DOWNLOAD_SIZE" ] || break
    done
    check_free_space
  fi
  [ "$CONFIRM_DOWNLOAD" != "ask" ] || ask_user
  notify low "$NOTIFICATION_TITLE" "$NOTIFICATION_BODY"
}
DOWNLOAD_SIZE=""
UNPACKED_SIZE=""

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

# Find the reason in the messages of Nix
#
# Usage: explain_failure <messages>
# Results: CAUSE (short), ADVICE (for stderr and the log)
explain_failure() {
  ADVICE=""
  if ! command -v nix-store >/dev/null 2>&1; then
    CAUSE="Nix was not found in PATH."
  elif [[ $1 =~ cannot\ connect\ to\ socket|not\ allowed\ to\ connect|cannot\ open\ connection\ to\ remote ]]; then
    if in_sandbox; then
      CAUSE="it runs inside a sandbox that cannot reach Nix."
      ADVICE="Start it once outside the sandbox to download it."
    elif [[ $1 =~ "ermission denied"|"not allowed to connect" ]]; then
      CAUSE="the Nix daemon refused this user."
      ADVICE="Ask the administrator to download it, or to allow this user to use Nix
(nix.settings.allowed-users on NixOS).
$(selinux_hint)"
    else
      CAUSE="the Nix daemon is not running."
    fi
  elif [[ $1 =~ "No space left on device"|"Disk quota exceeded"|"disk is full" ]]; then
    CAUSE="the disk is full."
    ADVICE="Free some space, for example with: nix-collect-garbage"
  elif [[ $1 =~ Could(\ not|n\'t)\ (resolve|connect)|"Failed to connect"|"Network is unreachable"|"Temporary failure in name resolution"|"Timeout was reached"|"Connection timed out"|"have Internet access" ]]; then
    CAUSE="no network connection to the server."
  elif [[ $1 =~ "lacks a signature"|"lacks a valid signature"|"not signed by" ]]; then
    CAUSE="its signature is not trusted."
  elif [[ $1 =~ "Build failed"|"Cannot build"|builder\ for\ .*\ failed ]]; then
    CAUSE="it could not be built."
  elif [[ $1 =~ "no substituter that can build it"|"build these paths"|"is not valid" ]]; then
    CAUSE="it is not in any binary cache."
    ADVICE="This happens with packages from overlays, modified, unfree and private packages.
Solutions:
  1. Set 'keepDrv = true' for this app, so that it can be built when needed
  2. Use the 'apps' option instead of 'packages' for this package
  3. Set up your own binary cache"
  else
    CAUSE="Nix reported an error."
  fi
}

# Usage: die_download <messages of Nix> [<store path>]
die_download() {
  explain_failure "$1"
  die "Could not download {app}: $CAUSE" "${2:+Store path: $2
}$ADVICE"
}

# ----------------------------------------------------------------------------
# Start
# ----------------------------------------------------------------------------

# Hand over to the app. Nothing of the wrapper stays behind.
#
# Usage: run_app <executable> <arguments>...
run_app() {
  local program="$1" status programs
  shift

  if [ ! -e "$program" ]; then
    programs=$(cd "${program%/*}" 2>/dev/null && echo *) || programs="none"
    die "{app} lacks the configured executable. Set the 'exe' option to the right name." \
      "Missing: $program
Available: $programs"
  fi

  release_lock
  trap - HUP INT TERM EXIT
  # Try it even if it looks forbidden, so that the refusal is logged
  shopt -s execfail
  set +e
  exec "$program" "$@"
  status=$?
  set -e
  die "{app} is downloaded, but this session may not run it." \
    "Refused: $program
$(selinux_hint)" "$status"
}

trap 'stop_launch HUP' HUP
trap 'stop_launch INT' INT
trap 'stop_launch TERM' TERM
trap remove_temp_roots EXIT
