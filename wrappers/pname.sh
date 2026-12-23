# shellcheck shell=bash
#
# Pname mode: look the package up in a flake and run it, like `nix shell`.
#
# The package is evaluated once per launch, by `resolve`. All further steps use
# the store paths it returns.

INSTALLABLE="$FLAKE_REF#$PNAME"

OUT_PATHS=()  # store paths of the outputs that `nix shell` would use
DERIVATION="" # their derivation with the names of the outputs: <drv>!bin,man

# shellcheck disable=SC2329 # called by run_nix, see ON_SLOW
notify_lookup() {
  notify low "$NOTIFICATION_TITLE" "Looking the application up..."
}

# Evaluate the package. With --dry-run, Nix neither downloads nor builds it, but
# it may have to download the flake.
#
# Usage: resolve [<option of nix>...]
resolve() {
  local -a command=(nix build --dry-run --json --no-link "$@" "$INSTALLABLE")
  local rest names=""
  if [ "$NEEDS_IMPURE" = "1" ]; then
    command=(env NIXPKGS_ALLOW_UNFREE=1 "${command[@]}" --impure)
  fi

  ON_SLOW=notify_lookup
  if ! run_nix "" "${command[@]}"; then
    ON_SLOW=""
    return 1
  fi
  ON_SLOW=""

  # [{"drvPath":"<path>","outputs":{"<name>":"<path>",...}}]
  OUT_PATHS=()
  DERIVATION=""
  if [[ ${NIX_OUTPUT[0]:-} =~ \"drvPath\":\"([^\"]+)\" ]]; then
    DERIVATION="${BASH_REMATCH[1]}"
    rest="${NIX_OUTPUT[0]#*\"outputs\":\{}"
    rest="${rest%%\}*}"
    while [[ $rest =~ ^,?\"([^\"]+)\":\"([^\"]+)\"(.*)$ ]]; do
      names+="${names:+,}${BASH_REMATCH[1]}"
      OUT_PATHS+=("${BASH_REMATCH[2]}")
      rest="${BASH_REMATCH[3]}"
    done
    DERIVATION+="!$names"
  fi
  if [ "${#OUT_PATHS[@]}" = 0 ]; then
    NIX_ERRORS+="error: Nix did not report the store paths of $INSTALLABLE"
    return 1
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
  explain_failure "$errors"
  if [[ $CAUSE == *network* ]] && resolve --offline; then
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
      prepare_download "$DERIVATION"
      # A failure can also mean that only the GC root could not be created
      realise "$DERIVATION" || true
      is_present "${OUT_PATHS[@]}" ||
        die_download "$NIX_ERRORS" "${OUT_PATHS[0]}"
    fi
  fi
  update_notification low "{app} is ready" "" --expire-time=2000
  ensure_gc_root "${OUT_PATHS[@]}"
  remove_temp_roots

  extend_path "${OUT_PATHS[@]}"
  # Only look inside the package: PATH can also contain this wrapper
  program=$(PATH="$PACKAGE_PATH" type -P -- "$EXE") || program="${OUT_PATHS[0]}/bin/$EXE"
  run_app "$program" "$@"
}

main "$@"
