# shellcheck shell=bash
#
# Package mode: fetch a known store path with nix-store and run it.
#
# Configuration: _deferred_OUT_PATH is the output that holds the executable, _deferred_DRV_PATH its
# derivation. Both are plain strings. Only with keepDrv is the derivation part of
# the wrapper's closure, the output never is.
#
# With updates = "background", update.sh comes before this file, with keepCompressed
# archive.sh.

_deferred_OUT_PATHS=("$_deferred_OUT_PATH")

# Ask Nix what a download would do, first for the output, then for the derivation
look_up_size() {
  local target
  for target in "$_deferred_OUT_PATH" "$_deferred_DRV_PATH"; do
    case "$target" in *.drv) [ -f "$target" ] || break ;; esac
    run_nix "" nix-store --realise "$target" --dry-run "${_deferred_NIX_OPTIONS[@]}" || true
    [ -z "$_deferred_DOWNLOAD_SIZE$_deferred_WILL_BUILD" ] || break
  done
}

# What to do about a package that is in no binary cache
cache_advice() {
  echo "This happens with packages from overlays, modified, unfree and private packages.
To start it now, build it in your configuration:
https://github.com/WitteShadovv/deferred-apps/blob/main/docs/limits.md#unfree-and-custom-packages-can-lose-their-build-recipe
To avoid this from the next rebuild on:
  1. Set 'keepDrv = true' for this app, so that it can be built when needed
  2. Use the 'apps' option instead of 'packages' for this package
  3. Set up your own binary cache"
}

# Download or build with a GC root from the start, so that no garbage collection
# can come in between.
#
# Usage: realise <store path or derivation>
realise() {
  local -a root=()
  local final=""
  case "$1" in
    *.drv)
      make_temp_roots
      [ -z "$_deferred_TEMP_ROOTS" ] || root=(--add-root "$_deferred_TEMP_ROOTS/root" --indirect)
      ;;
    *)
      if wants_gc_root && mkdir -p "$_deferred_GC_ROOT_DIR"; then
        root=(--add-root "$_deferred_GC_ROOT_DIR/$_deferred_ROOT_NAME" --indirect)
        final=1
      fi
      ;;
  esac
  _deferred_ROOT_UNKNOWN=1
  run_nix 1 nix-store --realise "$1" "${root[@]}" "${_deferred_NIX_OPTIONS[@]}" || return
  _deferred_ROOT_ADDED="$final"
}

fetch() {
  local errors

  # Strategy 1: Fetch the output directly from a binary cache.
  # This works for most nixpkgs packages.
  if realise "$_deferred_OUT_PATH"; then
    return 0
  fi
  errors="$_deferred_NIX_ERRORS"
  # Only the GC root failed
  if is_present "$_deferred_OUT_PATH" && [ -z "$_deferred_STORE_UNREACHABLE" ]; then
    return 0
  fi

  # Strategy 2: If the .drv exists locally (from evaluation, or with keepDrv),
  # use it like `nix-store --realise` does. This works for packages built locally
  # or with custom overlays.
  if [ -f "$_deferred_DRV_PATH" ]; then
    if realise "$_deferred_DRV_PATH"; then
      return 0
    fi
    # What went wrong here matters more than the cache miss before, unless Nix does
    # not know the derivation although its file exists
    case "$_deferred_NIX_ERRORS" in
      *"failed to obtain derivation of"*) ;;
      *) errors="$_deferred_NIX_ERRORS" ;;
    esac
  fi
  die_download "$errors" "$_deferred_OUT_PATH"
}

main() {
  local _deferred_present=""
  if is_present "$_deferred_OUT_PATH"; then
    _deferred_present=1
    leave_to_first "$@"
  else
    # It may be another one after the download
    _deferred_EXEC_STATUS=""
    remember_stopped
    # Before an old version starts: this is fast, and needs no network
    [ -z "$_deferred_ARCHIVE_DIR" ] || unpack_archives "$@"
  fi
  if [ -z "$_deferred_present" ] && ! is_present "$_deferred_OUT_PATH"; then
    # Only returns if the launch has to wait for the download
    [ "$_deferred_UPDATES" != "background" ] || start_old_version "$@"
    lock_download "$@"
    if ! is_present "$_deferred_OUT_PATH"; then
      note_launch "$@"
      [ "$_deferred_UPDATES" != "background" ] || name_download
      open_log
      prepare_download
      fetch
      # Remember for the next launch that it is valid
      is_present "$_deferred_OUT_PATH" || die_download "$_deferred_NIX_ERRORS" "$_deferred_OUT_PATH"
    fi
    update_notification low "{app} is ready" "" --expire-time=2000
  fi
  ensure_gc_root "$_deferred_OUT_PATH"
  clean_temp_roots
  # Whatever is wrong with its files, the app can start
  [ "$_deferred_UPDATES" != "background" ] || remember_version || true

  run_app "$_deferred_OUT_PATH/bin/$_deferred_EXE" "$@"
}

main "$@"
