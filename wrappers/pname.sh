# shellcheck shell=bash
#
# Pname mode: look the package up in a flake and run it, like `nix shell`.
#
# The package is evaluated once per launch, by `resolve`. The steps after it use the
# store paths it returns. Only `fetch` evaluates again: a flake can bring its own
# binary caches (`nixConfig`), and only commands that get the flake use them.

_deferred_INSTALLABLE="$_deferred_FLAKE_REF#$_deferred_PNAME"

_deferred_OUT_PATHS=() # store paths of the outputs that `nix shell` would use

_deferred_NIX_COMMAND=(nix build)
if [ "$_deferred_NEEDS_IMPURE" = "1" ]; then
  _deferred_NIX_COMMAND=(env NIXPKGS_ALLOW_UNFREE=1 nix build --impure)
fi
# Works on systems that have not enabled these features
_deferred_NIX_COMMAND+=(--extra-experimental-features "nix-command flakes")
_deferred_RESOLVED_OFFLINE=""

# shellcheck disable=SC2329 # called by run_nix, see _deferred_ON_SLOW
notify_lookup() {
  notify low "$_deferred_NOTIFICATION_TITLE" "Looking the application up..."
}

# Read the store paths from the JSON output of `nix build`
#
# Result: _deferred_OUT_PATHS, unchanged on failure
read_out_paths() {
  local rest
  local -a paths=()
  # [{"drvPath":"<path>","outputs":{"<name>":"<path>",...}}]
  if [[ ${_deferred_NIX_OUTPUT[0]:-} == *\"outputs\":\{* ]]; then
    rest="${_deferred_NIX_OUTPUT[0]#*\"outputs\":\{}"
    rest="${rest%%\}*}"
    while [[ $rest =~ ^,?\"[^\"]+\":\"([^\"]+)\"(.*)$ ]]; do
      paths+=("${BASH_REMATCH[1]}")
      rest="${BASH_REMATCH[2]}"
    done
  fi
  if [ "${#paths[@]}" = 0 ]; then
    _deferred_NIX_ERRORS+="error: Nix did not report the store paths of $_deferred_INSTALLABLE"
    return 1
  fi
  _deferred_OUT_PATHS=("${paths[@]}")
}

# Evaluate the package. With --dry-run, Nix neither downloads nor builds it, but
# it may have to download the flake. It also reports the size of the download.
#
# Usage: resolve [--offline]
resolve() {
  local status=0
  _deferred_DOWNLOAD_SIZE="" _deferred_UNPACKED_SIZE="" _deferred_WILL_BUILD=""
  _deferred_ON_SLOW=notify_lookup
  run_nix "" "${_deferred_NIX_COMMAND[@]}" --dry-run --json --no-link "$@" "$_deferred_INSTALLABLE" || status=$?
  _deferred_ON_SLOW=""
  [ "$status" = 0 ] || return 1
  _deferred_RESOLVED_OFFLINE="${1:-}"
  read_out_paths
}

look_up_size() {
  # Offline, Nix does not ask the binary caches
  if [ -n "$_deferred_RESOLVED_OFFLINE" ]; then
    resolve || true
  fi
}

# A flake decides itself what is in which cache, so there is no general advice
cache_advice() {
  echo "Set up a binary cache that has it, or check the caches of $_deferred_FLAKE_REF."
}

# Download or build the package. It is protected by temporary roots until
# ensure_gc_root adds the final ones.
fetch() {
  local -a options=(--json)
  make_temp_roots
  if [ -n "$_deferred_TEMP_ROOTS" ]; then
    options+=(--out-link "$_deferred_TEMP_ROOTS/root")
  else
    options+=(--no-link)
  fi
  # Stay with the version of the flake that was looked up
  if [ -n "$_deferred_RESOLVED_OFFLINE" ]; then
    options+=(--tarball-ttl 4294967295)
  fi
  _deferred_ROOT_UNKNOWN=1
  # A failure can also mean that only the GC root could not be created
  if run_nix 1 "${_deferred_NIX_COMMAND[@]}" "${options[@]}" "$_deferred_INSTALLABLE"; then
    # The flake may have changed since `resolve`
    read_out_paths || true
  fi
}

find_package() {
  local _deferred_errors

  # Downloading a newer version of the flake is a download, too. So do without
  # the network until the check allows it.
  if [ "$_deferred_OFFLINE" = "1" ] || [ -n "$_deferred_PRE_DOWNLOAD_CHECK" ]; then
    if resolve --offline; then
      return 0
    fi
    if [ "$_deferred_OFFLINE" = "1" ]; then
      open_log
      say "$_deferred_NIX_ERRORS"
      die "{app} could not be looked up, and offline mode is on."
    fi
    run_pre_download_check
  fi

  if resolve; then
    return 0
  fi
  _deferred_errors="$_deferred_NIX_ERRORS"
  # Without a network, use the version of the flake that is here already
  if [[ $_deferred_errors =~ $_deferred_NETWORK_ERROR|$_deferred_NO_NETWORK ]] && resolve --offline; then
    return 0
  fi
  open_log
  say "$_deferred_errors"
  die_download "$_deferred_errors"
}

# Extend PATH like `nix shell`, including packages that a package propagates
#
# Result: _deferred_PACKAGE_PATH, the part that was added
extend_path() {
  local -a queue=("$@") propagated
  local path seen=" "
  _deferred_PACKAGE_PATH=""
  while [ "${#queue[@]}" -gt 0 ]; do
    path="${queue[0]}"
    queue=("${queue[@]:1}")
    case "$seen" in *" $path "*) continue ;; esac
    seen+="$path "
    _deferred_PACKAGE_PATH+="${_deferred_PACKAGE_PATH:+:}$path/bin"
    if [ -f "$path/nix-support/propagated-user-env-packages" ]; then
      propagated=()
      read -r -d '' -a propagated <"$path/nix-support/propagated-user-env-packages" || true
      queue+=("${propagated[@]}")
    fi
  done
  export PATH="$_deferred_PACKAGE_PATH:$PATH"
}

main() {
  local _deferred_program

  find_package
  if ! is_present "${_deferred_OUT_PATHS[@]}"; then
    lock_download "$@"
    if ! is_present "${_deferred_OUT_PATHS[@]}"; then
      note_download "${_deferred_OPEN_AFTER_DOWNLOAD/always/open}"
      open_log
      prepare_download
      fetch
      is_present "${_deferred_OUT_PATHS[@]}" ||
        die_download "$_deferred_NIX_ERRORS" "${_deferred_OUT_PATHS[0]}"
    fi
  fi
  update_notification low "{app} is ready" "" --expire-time=2000
  ensure_gc_root "${_deferred_OUT_PATHS[@]}"
  clean_temp_roots

  extend_path "${_deferred_OUT_PATHS[@]}"
  # Only look inside the package: PATH can also contain this wrapper
  _deferred_program=$(PATH="$_deferred_PACKAGE_PATH" type -P -- "$_deferred_EXE") || _deferred_program="${_deferred_OUT_PATHS[0]}/bin/$_deferred_EXE"
  run_app "$_deferred_program" "$@"
}

main "$@"
