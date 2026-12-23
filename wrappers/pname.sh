# shellcheck shell=bash
#
# Pname mode: look the package up in a flake and run it, like `nix shell`.
#
# The package is evaluated once per launch, by `resolve`. The steps after it use the
# store paths it returns. Only `fetch` evaluates again: a flake can bring its own
# binary caches (`nixConfig`), and only commands that get the flake use them.

INSTALLABLE="$FLAKE_REF#$PNAME"

OUT_PATHS=() # store paths of the outputs that `nix shell` would use

NIX_COMMAND=(nix build)
if [ "$NEEDS_IMPURE" = "1" ]; then
  NIX_COMMAND=(env NIXPKGS_ALLOW_UNFREE=1 nix build --impure)
fi
# Works on systems that have not enabled these features
NIX_COMMAND+=(--extra-experimental-features "nix-command flakes")
RESOLVED_OFFLINE=""

# shellcheck disable=SC2329 # called by run_nix, see ON_SLOW
notify_lookup() {
  notify low "$NOTIFICATION_TITLE" "Looking the application up..."
}

# Read the store paths from the JSON output of `nix build`
#
# Result: OUT_PATHS, unchanged on failure
read_out_paths() {
  local rest
  local -a paths=()
  # [{"drvPath":"<path>","outputs":{"<name>":"<path>",...}}]
  if [[ ${NIX_OUTPUT[0]:-} == *\"outputs\":\{* ]]; then
    rest="${NIX_OUTPUT[0]#*\"outputs\":\{}"
    rest="${rest%%\}*}"
    while [[ $rest =~ ^,?\"[^\"]+\":\"([^\"]+)\"(.*)$ ]]; do
      paths+=("${BASH_REMATCH[1]}")
      rest="${BASH_REMATCH[2]}"
    done
  fi
  if [ "${#paths[@]}" = 0 ]; then
    NIX_ERRORS+="error: Nix did not report the store paths of $INSTALLABLE"
    return 1
  fi
  OUT_PATHS=("${paths[@]}")
}

# Evaluate the package. With --dry-run, Nix neither downloads nor builds it, but
# it may have to download the flake. It also reports the size of the download.
#
# Usage: resolve [--offline]
resolve() {
  local status=0
  DOWNLOAD_SIZE="" UNPACKED_SIZE="" WILL_BUILD=""
  ON_SLOW=notify_lookup
  run_nix "" "${NIX_COMMAND[@]}" --dry-run --json --no-link "$@" "$INSTALLABLE" || status=$?
  ON_SLOW=""
  [ "$status" = 0 ] || return 1
  RESOLVED_OFFLINE="${1:-}"
  read_out_paths
}

look_up_size() {
  # Offline, Nix does not ask the binary caches
  if [ -n "$RESOLVED_OFFLINE" ]; then
    resolve || true
  fi
}

# A flake decides itself what is in which cache, so there is no general advice
cache_advice() {
  echo "Set up a binary cache that has it, or check the caches of $FLAKE_REF."
}

# Download or build the package. It is protected by temporary roots until
# ensure_gc_root adds the final ones.
fetch() {
  local -a options=(--json)
  make_temp_roots
  if [ -n "$TEMP_ROOTS" ]; then
    options+=(--out-link "$TEMP_ROOTS/root")
  else
    options+=(--no-link)
  fi
  # Stay with the version of the flake that was looked up
  if [ -n "$RESOLVED_OFFLINE" ]; then
    options+=(--tarball-ttl 4294967295)
  fi
  ROOT_UNKNOWN=1
  # A failure can also mean that only the GC root could not be created
  if run_nix 1 "${NIX_COMMAND[@]}" "${options[@]}" "$INSTALLABLE"; then
    # The flake may have changed since `resolve`
    read_out_paths || true
  fi
}

find_package() {
  local errors

  # Downloading a newer version of the flake is a download, too. So do without
  # the network until the check allows it.
  if [ "$OFFLINE" = "1" ] || [ -n "$PRE_DOWNLOAD_CHECK" ]; then
    if resolve --offline; then
      return 0
    fi
    if [ "$OFFLINE" = "1" ]; then
      open_log
      say "$NIX_ERRORS"
      die "{app} could not be looked up, and offline mode is on."
    fi
    run_pre_download_check
  fi

  if resolve; then
    return 0
  fi
  errors="$NIX_ERRORS"
  # Without a network, use the version of the flake that is here already
  if [[ $errors =~ $NETWORK_ERROR|$NO_NETWORK ]] && resolve --offline; then
    return 0
  fi
  open_log
  say "$errors"
  die_download "$errors"
}

# Extend PATH like `nix shell`, including packages that a package propagates
#
# Result: PACKAGE_PATH, the part that was added
extend_path() {
  local -a queue=("$@") propagated
  local path seen=" "
  PACKAGE_PATH=""
  while [ "${#queue[@]}" -gt 0 ]; do
    path="${queue[0]}"
    queue=("${queue[@]:1}")
    case "$seen" in *" $path "*) continue ;; esac
    seen+="$path "
    PACKAGE_PATH+="${PACKAGE_PATH:+:}$path/bin"
    if [ -f "$path/nix-support/propagated-user-env-packages" ]; then
      propagated=()
      read -r -d '' -a propagated <"$path/nix-support/propagated-user-env-packages" || true
      queue+=("${propagated[@]}")
    fi
  done
  export PATH="$PACKAGE_PATH:$PATH"
}

main() {
  local program

  find_package
  if ! is_present "${OUT_PATHS[@]}"; then
    take_lock
    if ! is_present "${OUT_PATHS[@]}"; then
      open_log
      prepare_download
      fetch
      is_present "${OUT_PATHS[@]}" ||
        die_download "$NIX_ERRORS" "${OUT_PATHS[0]}"
    fi
  fi
  update_notification low "{app} is ready" "" --expire-time=2000
  ensure_gc_root "${OUT_PATHS[@]}"
  clean_temp_roots

  extend_path "${OUT_PATHS[@]}"
  # Only look inside the package: PATH can also contain this wrapper
  program=$(PATH="$PACKAGE_PATH" type -P -- "$EXE") || program="${OUT_PATHS[0]}/bin/$EXE"
  run_app "$program" "$@"
}

main "$@"
