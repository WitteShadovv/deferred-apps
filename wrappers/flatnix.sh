# shellcheck shell=bash
# shellcheck disable=SC2154 # configuration, see lib/flatnix-recipe.nix
#
# flatnix recipe mode: download the app, let Nix build and check its sandbox
# wrapper, start the app through that wrapper. See docs/flatnix.md.
#
# lib/flatnix-recipe.nix assembles a launcher from:
#
#   #!<bash> -p
#   _deferred_NAME='value'   the configuration of the app
#   flatnix.sh               this file
#   ask-sandbox.sh           only with flatnix.ask
#   main "$@"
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
# Configuration, with the prefix _deferred_: PNAME, DISPLAY_NAME, RECIPE, APP_PATHS
# (every output that is needed), DRV_PATH, STORE_DIR, GC_ROOT, KEEP_FOR,
# SHOW_NOTIFICATION, NOTIFICATION_DETAIL, NIX_BIN, TOOLS_PATH, ICON, and LAUNCH:
# "terminal" or "desktop".
#
# A variable that the user has exported stays exported when it gets another value. So
# everything that exists when the app starts has the prefix, also in `main`.

set -euo pipefail

_deferred_USER_PATH="${PATH-}"
PATH="$_deferred_TOOLS_PATH"
_deferred_FETCHED="" # set when this launch had to download the app
# Empty if there is no home directory, for example in some services
_deferred_GC_ROOT_DIR="${XDG_DATA_HOME:-${HOME:+$HOME/.local/share}}"
_deferred_GC_ROOT_DIR="${_deferred_GC_ROOT_DIR:+$_deferred_GC_ROOT_DIR/deferred-apps/gcroots}"

# {app} in title and body stands for the name of the app in the menu. In the body, the
# desktop understands markup, and notify-send replaces backslash sequences.
#
# Usage: notify <urgency> <title> <body>
notify() {
  local name="$_deferred_DISPLAY_NAME" name_in_text
  local -a options=(--app-name="Deferred Apps" --urgency="$1" --icon="$_deferred_ICON")
  [ "$_deferred_SHOW_NOTIFICATION" = "1" ] || return 0
  if [ "$_deferred_NOTIFICATION_DETAIL" = "generic" ]; then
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
  echo "deferred-apps: ${1//\{app\}/"$_deferred_PNAME"}" >&2
  notify normal "Failed to start {app}" "$1 Start it from a terminal to see the error."
  exit 1
}

# Run a Nix command with the system's settings only. The user's settings can
# name another store, or a library that runs outside the sandbox.
clean_nix() {
  env -u NIX_CONFIG -u NIX_PATH NIX_USER_CONF_FILES=/dev/null "$_deferred_NIX_BIN/$1" "${@:2}"
}

is_available() {
  clean_nix nix-store --check-validity "${_deferred_APP_PATHS[@]}" 2>/dev/null
}

# Download every output that the wrapper is built from
fetch() {
  _deferred_FETCHED=1
  clean_nix nix-store -r "${_deferred_APP_PATHS[@]}" >/dev/null </dev/null && return 0
  # Not in a binary cache: build it, if the derivation is here
  [ -f "$_deferred_DRV_PATH" ] && clean_nix nix-store -r "$_deferred_DRV_PATH" >/dev/null </dev/null &&
    is_available
}

# Print the store path with the checked commands, see lib/flatnix-launch.nix.
# Builds the wrapper if needed, but downloads nothing. The result depends on the
# recipe only.
prepare() {
  clean_nix nix-build --no-out-link \
    --option substitute false --option pure-eval false --option restrict-eval false \
    "$_deferred_RECIPE/launch.nix" </dev/null
}

wants_gc_root() {
  [ "$_deferred_GC_ROOT" = "1" ] || return 1
  [ -z "$_deferred_GC_ROOT_DIR" ] || return 0
  echo "deferred-apps: No GC root for $_deferred_PNAME: neither HOME nor XDG_DATA_HOME is set" >&2
  return 1
}

# Protect app and wrapper from garbage collection. The link is for Nix, this
# script never follows it.
#
# Nix may not know a link that is there, for example if the home directory was not mounted
# during a garbage collection. Then the app is gone, so after a download add it again.
add_gc_root() {
  local root="$_deferred_GC_ROOT_DIR/$_deferred_PNAME"
  [ -n "$_deferred_FETCHED" ] || [ "$(readlink "$root" 2>/dev/null)" != "$1" ] || return 0
  # Nix does not replace a link that leads out of the store
  [ ! -L "$root" ] || rm -f "$root" || true
  if ! mkdir -p "$_deferred_GC_ROOT_DIR" ||
    ! clean_nix nix-store --add-root "$root" -r "$1" >/dev/null </dev/null; then
    echo "deferred-apps: Could not create a GC root for $_deferred_PNAME" >&2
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

# Put the arguments into flatnix's desktop command. Sets _deferred_COMMAND.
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
  _deferred_COMMAND=()
  for word in "${words[@]}"; do
    case "$word" in
      =*) _deferred_COMMAND+=("${word#=}") ;;
      U) _deferred_COMMAND+=("$@") ;;
      F) _deferred_COMMAND+=("${paths[@]}") ;;
      u) _deferred_COMMAND+=("${@:1:1}") ;;
      f) _deferred_COMMAND+=("${paths[@]:0:1}") ;;
      "~u"*) _deferred_COMMAND+=("${word:2}") && _deferred_COMMAND[-1]="${_deferred_COMMAND[-1]//$'\x01'/"${1-}"}" ;;
      "~f"*) _deferred_COMMAND+=("${word:2}") && _deferred_COMMAND[-1]="${_deferred_COMMAND[-1]//$'\x01'/"${paths[0]-}"}" ;;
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
  local _deferred_launch _deferred_program _deferred_arg _deferred_urgency
  local -a _deferred_words

  if ! is_available; then
    [ "${DEFERRED_APPS_OFFLINE-}" != "1" ] ||
      die "{app} is not on this machine, and downloads are turned off."
    # GNOME shows no popup for low urgency
    _deferred_urgency=normal
    [ ! -t 2 ] || _deferred_urgency=low
    notify "$_deferred_urgency" "Starting {app}..." "Downloading application (first run only)..." >/dev/null 2>&1 &
    fetch || die "Could not download {app}."
  fi

  _deferred_launch=$(prepare) ||
    die "{app} has no working flatnix sandbox and was not started."
  # One path in the store, whatever happened above
  [[ "$_deferred_launch" == "$_deferred_STORE_DIR"/* && "$_deferred_launch" != *$'\n'* && "$_deferred_launch" != *..* && -f "$_deferred_launch/terminal" ]] ||
    die "{app} has no working flatnix sandbox and was not started."

  if wants_gc_root; then
    add_gc_root "$_deferred_launch"
    # A timer removes the root by its date, see lib/keep-for.nix
    [ "$_deferred_KEEP_FOR" != "1" ] ||
      touch -h -c -- "$_deferred_GC_ROOT_DIR/$_deferred_PNAME" 2>/dev/null || true
  fi

  # flatnix's launcher can ask nix-store for the dependencies of host files, and
  # that happens outside the sandbox, too
  export NIX_USER_CONF_FILES=/dev/null

  if [ "$_deferred_LAUNCH" = "desktop" ]; then
    [ -f "$_deferred_launch/desktop" ] ||
      die "flatnix made no desktop entry for this program of {app}."
    mapfile -d '' -t _deferred_words <"$_deferred_launch/desktop"
    # Apps that take one file (%u, %f) are started once for each file
    if [ $# -gt 1 ] && takes_one_argument "${_deferred_words[@]}"; then
      for _deferred_arg in "${@:2}"; do
        expand_command "${_deferred_words[@]}" -- "$_deferred_arg"
        (
          set +euo pipefail +p
          PATH="$_deferred_USER_PATH"
          exec "${_deferred_COMMAND[@]}"
        ) &
      done
      set -- "$1"
    fi
    expand_command "${_deferred_words[@]}" -- "$@"
  else
    _deferred_program=$(<"$_deferred_launch/terminal")
    _deferred_COMMAND=("$_deferred_program" "$@")
  fi

  PATH="$_deferred_USER_PATH"
  # The app gets all of these options if the user exports SHELLOPTS
  set +euo pipefail +p
  exec "${_deferred_COMMAND[@]}"
}
