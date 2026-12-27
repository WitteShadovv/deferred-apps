# shellcheck shell=bash
# shellcheck disable=SC2154 # configuration, see lib/flatnix-recipe.nix
#
# flatnix.ask: ask once whether the app should run in the sandbox. Only part of
# launchers with this option. It comes after flatnix.sh, whose functions it uses.
# `main` follows it and starts the app in the sandbox.
#
# Rules for this file:
#   - The sandbox is the default. Only the answer "off" leads out of it: from the
#     button, from the terminal or from the file with the stored answer.
#   - An error, a timeout or odd content of that file never counts as "off". It
#     leads into the sandbox, or nothing starts.
#   - What starts without a sandbox is _deferred_PROGRAM from the configuration.
#     Nothing in the home directory is read to find it.
#   - What flatnix.sh says about Nix commands, PATH and variables holds here, too.
#
# More configuration: PROGRAM, and EXEC_WORDS, the arguments in the desktop entry of
# the app as words for expand_command.

_deferred_QUESTION_TIMEOUT=120 # seconds

_deferred_ANSWER=""  # on, off, "closed" by the user, or empty without an answer
_deferred_LOCK_FD="" # open while this launch asks
# One file for each app. `deferred-apps sandbox` changes it. Empty if there is no home
# directory, for example in some services.
_deferred_ANSWER_DIR="${XDG_STATE_HOME:-${HOME:+$HOME/.local/state}}"
_deferred_ANSWER_DIR="${_deferred_ANSWER_DIR:+$_deferred_ANSWER_DIR/deferred-apps/sandbox}"

# Is it a directory of this user, and no link?
owns_answer_dir() {
  [[ $_deferred_ANSWER_DIR == /* ]] && [ ! -L "$_deferred_ANSWER_DIR" ] &&
    [ -d "$_deferred_ANSWER_DIR" ] && [ -O "$_deferred_ANSWER_DIR" ]
}

# Result: _deferred_ANSWER. It is empty unless the file holds one of the two words
# and a newline, and nothing else.
read_answer() {
  local file="$_deferred_ANSWER_DIR/$_deferred_PNAME" text
  _deferred_ANSWER=""
  owns_answer_dir && [ -f "$file" ] && [ ! -L "$file" ] && [ -O "$file" ] || return 0
  # Bash leaves out NUL bytes, so make them visible. The dot keeps the newline.
  text=$(dd if="$file" iflag=nofollow,nonblock bs=16 count=1 status=none 2>/dev/null |
    tr '\0' '?' && printf .) || return 0
  case "$text" in
    $'on\n.') _deferred_ANSWER=on ;;
    $'off\n.') _deferred_ANSWER=off ;;
  esac
}

# The rename replaces a link, and never writes to where it leads
#
# Usage: store_answer <on or off>
store_answer() {
  local new
  owns_answer_dir && new=$(mktemp -- "$_deferred_ANSWER_DIR/.$_deferred_PNAME.XXXXXX") || return 1
  if ! printf '%s\n' "$1" | dd of="$new" oflag=nofollow conv=nocreat status=none ||
    ! mv -fT -- "$new" "$_deferred_ANSWER_DIR/$_deferred_PNAME"; then
    rm -f -- "$new"
    return 1
  fi
}

# Only one launch of an app asks at a time. Returns 1 if another one does, and 2 or more
# if there can be no lock.
lock_question() {
  local dir="${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/deferred-apps}" file
  # The name of an app never starts with a dot
  file="${dir:=$_deferred_ANSWER_DIR}/.$_deferred_PNAME.sandbox"
  (umask 077 && mkdir -p -- "$dir" && [ ! -L "$file" ] && : >>"$file") 2>/dev/null || return 2
  exec {_deferred_LOCK_FD}>>"$file"
  flock --nonblock "$_deferred_LOCK_FD"
}

# Does somebody look at this terminal, and may this process read from it? See
# has_visible_terminal in common.sh. The system stops a job in the background that reads.
can_ask_in_terminal() {
  local line group device foreground desktop="${WAYLAND_DISPLAY:-}${DISPLAY:-}"
  [ -t 0 ] && [ -t 2 ] && { read -r line <"/proc/$$/stat"; } 2>/dev/null || return 1
  read -r _ _ group _ device foreground _ <<<"${line##*) }"
  # Without a desktop, there is no other place for the question
  if [ "$device" = 0 ]; then
    [ -z "$desktop" ]
  else
    [ "$group" = "$foreground" ] &&
      { [ -z "$desktop" ] || [ "$device" -le 1024 ] || [ "$device" -ge 1088 ]; }
  fi
}

# Result: _deferred_ANSWER
ask_in_terminal() {
  local answer status end=$((SECONDS + _deferred_QUESTION_TIMEOUT))
  printf '%s\n' "How should $_deferred_PNAME run?" "  1) In a sandbox" "  2) Without a sandbox" >&2
  while [ "$SECONDS" -lt "$end" ]; do
    printf 'Answer 1 or 2: ' >&2
    status=0
    read -r -t $((end - SECONDS)) answer || status=$?
    if [ "$status" != 0 ]; then
      echo >&2
      # More than 128 stands for a timeout. Ctrl+D closes the question.
      [ "$status" -gt 128 ] || _deferred_ANSWER=closed
      return 0
    fi
    case "$answer" in
      1) _deferred_ANSWER=on ;;
      2) _deferred_ANSWER=off ;;
      *) continue ;;
    esac
    return 0
  done
}

# Ask with a notification. notify-send shows it and stays until it is answered. It
# writes the ID of the notification and then the name of the button to file descriptor 3.
#
# Result: _deferred_ANSWER
ask_on_desktop() {
  local name="$_deferred_DISPLAY_NAME" key fd pid id="" button="" status=0 try
  local -a options=(--app-name="Deferred Apps" --urgency=normal --expire-time=0)
  [ "$_deferred_SHOW_NOTIFICATION" = "1" ] || return 0
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
    name="an application"
  else
    options+=(--icon="$_deferred_ICON")
  fi
  # An app that may show notifications can also replace this one, if it guesses the ID.
  # A click on its text must not be an answer, so nobody can guess the names of the
  # buttons.
  key="$SRANDOM-$SRANDOM"
  options+=(--action="on-$key=In a sandbox" --action="off-$key=Without a sandbox")

  exec {fd}< <(
    # If the launcher is killed, the next one has to ask again
    exec {_deferred_LOCK_FD}>&-
    # On SIGINT, notify-send closes the notification
    exec env --default-signal=INT notify-send "${options[@]}" --id-fd=3 --selected-action-fd=3 \
      -- "How should $name run?" "The sandbox limits what it can access." \
      3>&1 >/dev/null 2>&1 </dev/null
  )
  pid=$!
  trap 'kill -INT "$pid" 2>/dev/null; exit 1' HUP INT TERM

  # An ID of 0 stands for a failure
  if IFS= read -r -t 5 -u "$fd" id && [[ $id =~ ^[1-9][0-9]*$ ]]; then
    IFS= read -r -t "$_deferred_QUESTION_TIMEOUT" -u "$fd" button || status=$?
    if [ "$status" = 0 ]; then
      case "$button" in
        "on-$key") _deferred_ANSWER=on ;;
        "off-$key") _deferred_ANSWER=off ;;
      esac
    elif [ "$status" -le 128 ]; then
      # Closed without an answer. If the desktop has no buttons, notify-send fails and
      # leaves a question behind that nobody can answer.
      if wait "$pid"; then
        _deferred_ANSWER=closed
      else
        timeout 5 notify-send --app-name="Deferred Apps" --replace-id="$id" \
          -- "Starting $name in the sandbox" "This desktop has no buttons for the question." \
          >/dev/null 2>&1 </dev/null || true
      fi
    fi
  fi
  # The app must not inherit this process. A desktop that does not answer cannot hold
  # up the launch.
  for ((try = 0; try < 20; try++)); do
    kill -INT "$pid" 2>/dev/null || break
    sleep 0.1
  done
  trap - HUP INT TERM
  exec {fd}<&-
}

# Ask and store the answer. Only returns if the app should start.
ask_user() {
  if can_ask_in_terminal; then ask_in_terminal; else ask_on_desktop; fi
  case "$_deferred_ANSWER" in
    on) store_answer on || echo "deferred-apps: Could not store the answer for $_deferred_PNAME" >&2 ;;
    off) store_answer off || die "The answer for {app} could not be stored, so it was not started." ;;
    closed)
      echo "deferred-apps: $_deferred_PNAME was not started: the question was closed" >&2
      exit 1
      ;;
  esac
}

# Result: _deferred_ANSWER. It is "off" only if the user has chosen that.
choose_sandbox() {
  local status=0
  read_answer
  [ -z "$_deferred_ANSWER" ] || return 0

  # Do not ask if the answer cannot be stored
  [ -z "$_deferred_ANSWER_DIR" ] || (umask 077 && mkdir -p -- "$_deferred_ANSWER_DIR") 2>/dev/null || true
  if owns_answer_dir; then lock_question || status=$?; else status=2; fi
  if [ "$status" = 1 ]; then
    notify normal "Waiting for your answer: {app}" "A notification or a terminal asks how it should run."
    echo "deferred-apps: $_deferred_PNAME was not started: another launch asks how it should run" >&2
    exit 1
  fi
  if [ "$status" = 0 ]; then
    # Another launch may have stored it in the meantime
    read_answer
    [ -n "$_deferred_ANSWER" ] || ask_user
  fi
  [ -z "$_deferred_LOCK_FD" ] || exec {_deferred_LOCK_FD}>&-
  [ -n "$_deferred_ANSWER" ] ||
    echo "deferred-apps: No answer, so $_deferred_PNAME starts in the sandbox" >&2
}

# The same as add_gc_root for every output. Nix names further roots <name>-2, <name>-3...
add_output_roots() {
  local dir="${XDG_DATA_HOME:-${HOME:-}/.local/share}/deferred-apps/gcroots" name="$_deferred_PNAME"
  local path number=1 _deferred_PNAME="$_deferred_PNAME"
  for path in "${_deferred_APP_PATHS[@]}"; do
    [ "$number" = 1 ] || _deferred_PNAME="$name-$number"
    add_gc_root "$path"
    [ "$_deferred_KEEP_FOR" != "1" ] || touch -h -c -- "$dir/$_deferred_PNAME" 2>/dev/null || true
    number=$((number + 1))
  done
}

# Download the app and start it without a sandbox, like `main` in flatnix.sh does with
# one. Only for the answer "off".
#
# Usage: start_without_sandbox <arguments of the launcher>...
start_without_sandbox() {
  local _deferred_arg _deferred_urgency=normal

  if ! is_available; then
    [ "${DEFERRED_APPS_OFFLINE-}" != "1" ] ||
      die "{app} is not on this machine, and downloads are turned off."
    [ ! -t 2 ] || _deferred_urgency=low
    notify "$_deferred_urgency" "Starting {app}..." "Downloading application (first run only)..." >/dev/null 2>&1 &
    fetch || die "Could not download {app}."
  fi
  [ -x "$_deferred_PROGRAM" ] || die "{app} lacks the configured program."
  [ "$_deferred_GC_ROOT" != "1" ] || add_output_roots

  _deferred_COMMAND=("$@")
  if [ "$_deferred_LAUNCH" = "desktop" ]; then
    # Apps that take one file (%u, %f) are started once for each file
    if [ $# -gt 1 ] && takes_one_argument "${_deferred_EXEC_WORDS[@]}"; then
      for _deferred_arg in "${@:2}"; do
        expand_command "${_deferred_EXEC_WORDS[@]}" -- "$_deferred_arg"
        (
          set +euo pipefail +p
          PATH="$_deferred_USER_PATH"
          exec "$_deferred_PROGRAM" "${_deferred_COMMAND[@]}"
        ) &
      done
      set -- "$1"
    fi
    expand_command "${_deferred_EXEC_WORDS[@]}" -- "$@"
  fi
  PATH="$_deferred_USER_PATH"
  set +euo pipefail +p # as in flatnix.sh
  exec "$_deferred_PROGRAM" "${_deferred_COMMAND[@]}"
}

choose_sandbox
if [ "$_deferred_ANSWER" = "off" ]; then
  start_without_sandbox "$@"
fi
