# shellcheck shell=bash
#
# Package mode: fetch a known store path with nix-store and run it.
#
# Configuration: OUT_PATH is the output that holds the executable, DRV_PATH its
# derivation. Both are plain strings, neither is part of the wrapper's closure.

is_available() {
  [ -d "$OUT_PATH" ]
}

# Download or build the package. Errors of Nix stay visible on stderr.
fetch() {
  # Strategy 1: Fetch the output directly from a binary cache.
  # This works for most nixpkgs packages.
  if nix-store -r "$OUT_PATH" >/dev/null; then
    return 0
  fi

  # Strategy 2: If the .drv exists locally (from evaluation), use it.
  # This works for packages built locally or with custom overlays.
  if [ -f "$DRV_PATH" ] && nix-store --realise "$DRV_PATH" >/dev/null; then
    return 0
  fi

  cat >&2 <<HELP

The package output ($OUT_PATH) could not be fetched from
a binary cache, and it could not be built from a local derivation file.

This can happen without a network connection, and with:
  - Packages from custom overlays
  - Packages modified locally
  - Private packages not in public caches

Solutions:
  1. Build the package once: nix build nixpkgs#$PNAME
  2. Use 'apps' option instead of 'packages' for this package
  3. Set up your own binary cache

HELP
  return 1
}

# The root must point to this version of the package, not to an older one
has_gc_root() {
  [ "$(readlink "$GC_ROOT_DIR/$PNAME" 2>/dev/null)" = "$OUT_PATH" ]
}

main() {
  local fetched=0

  if ! is_available; then
    notify_download
    fetch || die "Could not download $PNAME." "Start it from a terminal to see the error."
    fetched=1
  fi

  # After a download, an existing root is a leftover that Nix may have forgotten
  if [ "$GC_ROOT" = "1" ] && { [ "$fetched" = "1" ] || ! has_gc_root; }; then
    add_gc_root "$OUT_PATH"
  fi

  if [ ! -x "$OUT_PATH/bin/$EXE" ]; then
    die "$PNAME has no executable $OUT_PATH/bin/$EXE. Set the 'exe' option to the right name."
  fi
  exec "$OUT_PATH/bin/$EXE" "$@"
}

main "$@"
