# shellcheck shell=bash
#
# Package mode: fetch a known store path with nix-store and run it.
#
# Configuration: OUT_PATH is the output that holds the executable, DRV_PATH its
# derivation. Both are plain strings. Only with keepDrv is the derivation part of
# the wrapper's closure, the output never is.

OUT_PATHS=("$OUT_PATH")

# Ask Nix what a download would do, first for the output, then for the derivation
look_up_size() {
  local target
  for target in "$OUT_PATH" "$DRV_PATH"; do
    case "$target" in *.drv) [ -f "$target" ] || break ;; esac
    run_nix "" nix-store --realise "$target" --dry-run || true
    [ -z "$DOWNLOAD_SIZE$WILL_BUILD" ] || break
  done
}

# What to do about a package that is in no binary cache
cache_advice() {
  echo "This happens with packages from overlays, modified, unfree and private packages.
Solutions:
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
      [ -z "$TEMP_ROOTS" ] || root=(--add-root "$TEMP_ROOTS/root" --indirect)
      ;;
    *)
      if wants_gc_root && mkdir -p "$GC_ROOT_DIR"; then
        root=(--add-root "$GC_ROOT_DIR/$PNAME" --indirect)
        final=1
      fi
      ;;
  esac
  ROOT_UNKNOWN=1
  run_nix 1 nix-store --realise "$1" "${root[@]}" || return
  ROOT_ADDED="$final"
}

fetch() {
  local errors

  # Strategy 1: Fetch the output directly from a binary cache.
  # This works for most nixpkgs packages.
  if realise "$OUT_PATH"; then
    return 0
  fi
  errors="$NIX_ERRORS"
  # Only the GC root failed
  if is_present "$OUT_PATH" && [ -z "$STORE_UNREACHABLE" ]; then
    return 0
  fi

  # Strategy 2: If the .drv exists locally (from evaluation, or with keepDrv),
  # use it like `nix-store --realise` does. This works for packages built locally
  # or with custom overlays.
  if [ -f "$DRV_PATH" ]; then
    if realise "$DRV_PATH"; then
      return 0
    fi
    # What went wrong here matters more than the cache miss before
    errors="$NIX_ERRORS"
  fi
  die_download "$errors" "$OUT_PATH"
}

main() {
  if ! is_present "$OUT_PATH"; then
    take_lock
    if ! is_present "$OUT_PATH"; then
      open_log
      prepare_download
      fetch
      # Remember for the next launch that it is valid
      is_present "$OUT_PATH" || die_download "$NIX_ERRORS" "$OUT_PATH"
      update_notification low "{app} is ready" "" --expire-time=2000
    fi
  fi
  ensure_gc_root "$OUT_PATH"
  clean_temp_roots

  run_app "$OUT_PATH/bin/$EXE" "$@"
}

main "$@"
