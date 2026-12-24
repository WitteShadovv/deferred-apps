# shellcheck shell=bash
# shellcheck disable=SC2154 # configuration, see lib/flatnix-recipe.nix
#
# flatnix recipe mode: download the app, let Nix build and check its sandbox
# wrapper, start the app through that wrapper. See docs/flatnix.md.
#
# Rules for this file:
#   - Never start the app any other way. Every failure ends in `die`.
#   - The path to start is what Nix prints for the recipe, asked again at every
#     start. Nothing in the home directory is read to find it: the GC root is
#     only written.
#   - No program is looked up in the user's PATH, which can contain directories
#     that an app may write to.
#   - Every Nix command goes through `clean_nix`. The user's nix.conf is in the
#     home directory, and Nix loads any library that it names (plugin-files).
#
# Configuration: PNAME, DISPLAY_NAME, RECIPE, APP_PATH (the output with the program), APP_PATHS
# (every output that is needed), DRV_PATH, STORE_DIR, GC_ROOT, KEEP_FOR, OFFLINE, PRE_DOWNLOAD_CHECK, SHOW_NOTIFICATION, NOTIFICATION_DETAIL, NOTIFICATION_TITLE,
# NOTIFICATION_BODY, NIX_BIN, TOOLS_PATH, ICON, and LAUNCH: "terminal" or
# "desktop".

set -euo pipefail

USER_PATH="${PATH-}"
PATH="$TOOLS_PATH"

# {app} in title and body stands for the name of the app in the menu. In the body, the
# desktop understands markup, and notify-send replaces backslash sequences.
#
# Usage: notify <urgency> <title> <body>
notify() {
  local name="$DISPLAY_NAME" name_in_text
  local -a options=(--app-name="Deferred Apps" --urgency="$1" --icon="$ICON")
  [ "$SHOW_NOTIFICATION" = "1" ] || return 0
  if [ "$NOTIFICATION_DETAIL" = "generic" ]; then
    name="an application"
    options=(--app-name="Deferred Apps" --urgency="$1" --hint=boolean:transient:true)
  fi
  name_in_text=${name//\\/"\\\\"}
  name_in_text=${name_in_text//&/"&amp;"}
  name_in_text=${name_in_text//</"&lt;"}
  name_in_text=${name_in_text//>/"&gt;"}
  # A notification must not hold up the launch
  timeout 5 notify-send "${options[@]}" -- "${2//\{app\}/"$name"}" \
    "${3//\{app\}/"$name_in_text"}" >/dev/null 2>&1 </dev/null || true
}

# Usage: die <message>
die() {
  echo "deferred-apps: ${1//\{app\}/"$PNAME"}" >&2
  notify normal "Failed to start {app}" "$1 Start it from a terminal to see the error."
  exit 1
}

# Run a Nix command with the system's settings only. The user's settings can
# name another store, or a library that runs outside the sandbox.
clean_nix() {
  env -u NIX_CONFIG -u NIX_PATH NIX_USER_CONF_FILES=/dev/null "$NIX_BIN/$1" "${@:2}"
}

is_available() {
  clean_nix nix-store --check-validity "${APP_PATHS[@]}" 2>/dev/null
}

# Settings that can forbid a download
may_download() {
  if [ "$OFFLINE" = "1" ] || [ "${DEFERRED_APPS_OFFLINE-}" = "1" ]; then
    die "{app} is not on this machine, and downloads are turned off."
  fi
  # A command of the configuration, so it gets the PATH of the user
  if [ -n "$PRE_DOWNLOAD_CHECK" ]; then
    PATH="$USER_PATH" DEFERRED_APP_NAME="$PNAME" DEFERRED_APP_PATH="$APP_PATH" \
      /bin/sh -c "$PRE_DOWNLOAD_CHECK" >&2 </dev/null ||
      die "{app} was not downloaded: the check before downloads failed."
  fi
}

# Download every output that the wrapper is built from
fetch() {
  clean_nix nix-store -r "${APP_PATHS[@]}" >/dev/null </dev/null && return 0
  # Not in a binary cache: build it, if the derivation is here
  [ -f "$DRV_PATH" ] && clean_nix nix-store -r "$DRV_PATH" >/dev/null </dev/null &&
    is_available
}

# Print the store path with the checked commands, see lib/flatnix-launch.nix.
# Builds the wrapper if needed, but downloads nothing. The result depends on the
# recipe only.
prepare() {
  clean_nix nix-build --no-out-link \
    --option substitute false --option pure-eval false --option restrict-eval false \
    "$RECIPE/launch.nix" </dev/null
}

# Protect app and wrapper from garbage collection. The link is for Nix, this
# script never follows it.
add_gc_root() {
  local dir="${XDG_DATA_HOME:-${HOME:-}/.local/share}/deferred-apps/gcroots"
  [ "$(readlink "$dir/$PNAME" 2>/dev/null)" != "$1" ] || return 0
  # Nix does not replace a link that leads out of the store
  [ ! -L "$dir/$PNAME" ] || rm -f "$dir/$PNAME" || true
  if ! mkdir -p "$dir" ||
    ! clean_nix nix-store --add-root "$dir/$PNAME" -r "$1" >/dev/null </dev/null; then
    echo "deferred-apps: Could not create a GC root for $PNAME" >&2
  fi
}

# file:///a%20b -> /a b. Anything else stays as it is.
uri_to_path() {
  local uri="$1"
  case "$uri" in
    file:///*) uri="${uri#file://}" ;;
    file://localhost/*) uri="${uri#file://localhost}" ;;
    *)
      printf '%s' "$uri"
      return
      ;;
  esac
  uri="${uri//\\/\\\\}"
  printf '%b' "${uri//%/\\x}"
}

# Put the arguments into flatnix's desktop command. Sets COMMAND.
#
# Usage: expand_command <tagged words>... -- <arguments>...
# The words are explained in lib/flatnix-check.py.
expand_command() {
  local word path
  local -a words=() paths=()
  while [ "$1" != "--" ]; do
    words+=("$1")
    shift
  done
  shift
  for path in "$@"; do
    # The dot keeps newlines at the end of a file name
    path=$(uri_to_path "$path" && printf .)
    paths+=("${path%.}")
  done
  COMMAND=()
  for word in "${words[@]}"; do
    case "$word" in
      =*) COMMAND+=("${word#=}") ;;
      U) COMMAND+=("$@") ;;
      F) COMMAND+=("${paths[@]}") ;;
      u) COMMAND+=("${@:1:1}") ;;
      f) COMMAND+=("${paths[@]:0:1}") ;;
      "~u"*) COMMAND+=("${word:2}") && COMMAND[-1]="${COMMAND[-1]//$'\x01'/"${1-}"}" ;;
      "~f"*) COMMAND+=("${word:2}") && COMMAND[-1]="${COMMAND[-1]//$'\x01'/"${paths[0]-}"}" ;;
      *) die "Unexpected desktop command of {app}." ;;
    esac
  done
}

takes_one_argument() {
  local word
  for word in "$@"; do
    case "$word" in
      u | f | "~"*) return 0 ;;
    esac
  done
  return 1
}

main() {
  local launch program arg
  local -a words

  if ! is_available; then
    may_download
    # GNOME shows no popup for low urgency
    if [ -t 2 ]; then
      notify low "$NOTIFICATION_TITLE" "$NOTIFICATION_BODY" >/dev/null 2>&1 &
    else
      notify normal "$NOTIFICATION_TITLE" "$NOTIFICATION_BODY" >/dev/null 2>&1 &
    fi
    fetch || die "Could not download {app}."
  fi

  launch=$(prepare) ||
    die "{app} has no working flatnix sandbox and was not started."
  # One path in the store, whatever happened above
  [[ "$launch" == "$STORE_DIR"/* && "$launch" != *$'\n'* && "$launch" != *..* && -f "$launch/terminal" ]] ||
    die "{app} has no working flatnix sandbox and was not started."

  if [ "$GC_ROOT" = "1" ]; then
    add_gc_root "$launch"
    # A timer removes the root by its date, see lib/keep-for.nix
    [ "$KEEP_FOR" != "1" ] ||
      touch -h -c -- "${XDG_DATA_HOME:-${HOME:-}/.local/share}/deferred-apps/gcroots/$PNAME" 2>/dev/null || true
  fi

  # flatnix's launcher can ask nix-store for the dependencies of host files, and
  # that happens outside the sandbox, too
  export NIX_USER_CONF_FILES=/dev/null

  if [ "$LAUNCH" = "desktop" ]; then
    [ -f "$launch/desktop" ] ||
      die "flatnix made no desktop entry for this program of {app}."
    mapfile -d '' -t words <"$launch/desktop"
    # Apps that take one file (%u, %f) are started once for each file
    if [ $# -gt 1 ] && takes_one_argument "${words[@]}"; then
      for arg in "${@:2}"; do
        expand_command "${words[@]}" -- "$arg"
        PATH="$USER_PATH" "${COMMAND[@]}" &
      done
      set -- "$1"
    fi
    expand_command "${words[@]}" -- "$@"
  else
    program=$(<"$launch/terminal")
    COMMAND=("$program" "$@")
  fi

  PATH="$USER_PATH"
  exec "${COMMAND[@]}"
}

main "$@"
