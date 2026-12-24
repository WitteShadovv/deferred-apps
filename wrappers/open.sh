# shellcheck shell=bash
#
# openAfterDownload = "ask": after a long download, ask before the window of the app
# opens. Only part of wrappers with this option.
#
# notify-send shows the question and stays until it is answered. The launcher waits
# for lines in the pipe <session directory>/<name>.question:
#   open, default   the button, or a click on the text. The next line is the
#                   activation token of the desktop, which can be empty
#   <number>        the question is on the screen and has this ID
#   closed          the user has closed the question
#   failed          the notification server has no buttons, or something went wrong
#   opened          a newer launch starts the app

_deferred_LONG_DOWNLOAD=45 # seconds. After a shorter one, the app opens by itself
_deferred_QUESTION_TIMEOUT=1800

# notify-send reports the ID of the question before it handles SIGINT. A signal in
# between ends it, but leaves the question on the screen. So wait until it is ready.
# shellcheck disable=SC2329 # called by a trap
withdraw_question() {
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

# Runs in the background and writes to the pipe. SIGTERM withdraws the question.
# shellcheck disable=SC2329 # called by ask_to_open
show_question() {
  local title pid
  local -a options=(--urgency=normal --expire-time=0 --action=default=Open --action=open=Open)
  release_lock
  # Not transient with generic texts, unlike other notifications: GNOME would close it
  # after some seconds
  title="An application is ready"
  if [ "$_deferred_NOTIFICATION_DETAIL" != "generic" ]; then
    title="$(public_name) is ready"
    options+=(--app-name="Deferred Apps" --icon="$_deferred_ICON")
  fi
  # Nix does not collect a store path that is in the environment of a process.
  # On SIGINT, notify-send closes the notification.
  env --default-signal=INT "_deferred_IN_USE=${_deferred_OUT_PATHS[*]}" \
    notify-send "${options[@]}" --id-fd=3 --selected-action-fd=3 --activation-token-fd=3 \
    -- "$title" "Open it when it suits you." 3>&1 >/dev/null &
  pid=$!
  trap 'withdraw_question "$pid"' TERM
  if wait "$pid"; then echo closed; else echo failed; fi
}

# Returns if the app should start now. Another launch may have asked before: withdraw
# its question, because this one starts the app or asks again.
ask_to_open() {
  local pipe="$_deferred_SESSION_DIR/$_deferred_PNAME.question" fd id="" answer token="" patience=5
  if [ -p "$pipe" ]; then
    # Opened for reading, too: that does not block if nobody is there any more
    { rm -f -- "$pipe" && echo opened; } 1<>"$pipe" || true
  fi

  # A launch has the lock if the app was missing
  if [ -z "$_deferred_LOCK_FD" ] || [ "$SECONDS" -le "$_deferred_LONG_DOWNLOAD" ] ||
    { { [ -t 0 ] || [ -t 1 ] || has_terminal; } && has_visible_terminal; } ||
    ! notifications_enabled ||
    ! mkfifo -m 600 -- "$pipe.$$" 2>/dev/null; then
    return 0
  fi
  # Open it before another launch can find it, or what that one writes is lost
  exec {fd}<>"$pipe.$$"
  mv -fT -- "$pipe.$$" "$pipe" || true

  # Another reason for a new notification: GNOME does not say when a replaced one was
  # closed
  retire_notification "{app} is downloaded"
  show_question 1>&"$fd" 2>/dev/null </dev/null &
  _deferred_CHILD=$!
  while IFS= read -r -t "$patience" -u "$fd" answer || answer=timeout; do
    [[ $answer =~ ^[0-9]+$ ]] || break
    id="$answer"
    patience="$_deferred_QUESTION_TIMEOUT"
    # Not earlier: a launch that waits for the lock withdraws the question
    release_lock
  done
  case "$answer" in
    open | default) IFS= read -r -t 1 -u "$fd" token || token="" ;;
    # Only a question that is on the screen can be withdrawn. A busy desktop can take
    # some time to show it, and nobody waits for this launch any more.
    opened)
      release_lock
      [ -n "$id" ] || IFS= read -r -t 60 -u "$fd" id || true
      ;;
    timeout) if [ -n "$id" ]; then answer=unanswered; else answer=failed; fi ;;
  esac
  # The pipe with this name can be the one of the newer launch
  [ "$answer" = "opened" ] || rm -f -- "$pipe"
  exec {fd}>&-
  kill -TERM "$_deferred_CHILD" 2>/dev/null || true
  wait "$_deferred_CHILD" || true
  _deferred_CHILD=""

  case "$answer" in
    opened) exit 0 ;;
    closed | unanswered)
      if [ "$answer" = "unanswered" ]; then
        # The question disappears. Whoever comes back later should know the result.
        notify normal "Download finished: {app}" "Start it again when you need it."
      fi
      say "deferred-apps: $_deferred_PNAME is downloaded, but was not opened"
      record_result "not-opened"
      exit 1
      ;;
    failed)
      # Without buttons, the question is a plain notification
      if [ -n "$id" ]; then
        _deferred_NOTIFICATION_ID="$id"
        update_notification low "{app} is ready" "" --expire-time=2000
      fi
      ;;
  esac
  # With the token of the click, the desktop brings the window to the front
  if [ -n "$token" ]; then
    export XDG_ACTIVATION_TOKEN="$token" DESKTOP_STARTUP_ID="$token"
  fi
}
