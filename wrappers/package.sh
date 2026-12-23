# shellcheck shell=bash
#
# Package mode: fetch a known store path with nix-store and run it.
#
# Configuration: OUT_PATH is the output that holds the executable, DRV_PATH its
# derivation. Both are plain strings. Only with keepDrv is the derivation part of
# the wrapper's closure, the output never is.

OUT_PATHS=("$OUT_PATH")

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
      local -a targets=("$OUT_PATH")
      if [ -f "$DRV_PATH" ]; then
        targets+=("$DRV_PATH")
      fi
      prepare_download "${targets[@]}"
      fetch
      # Remember for the next launch that it is valid
      is_present "$OUT_PATH" || die_download "$NIX_ERRORS" "$OUT_PATH"
      update_notification low "{app} is ready" "" --expire-time=2000
    fi
  fi
  ensure_gc_root "$OUT_PATH"
  remove_temp_roots

  run_app "$OUT_PATH/bin/$EXE" "$@"
}

main "$@"
