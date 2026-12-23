# shellcheck shell=bash
#
# Pname mode: look the package up in a flake and run it with `nix shell`.

INSTALLABLE="$FLAKE_REF#$PNAME"

# Extra arguments for every nix command that evaluates the package
NIX_ARGS=()
if [ "$NEEDS_IMPURE" = "1" ]; then
  export NIXPKGS_ALLOW_UNFREE=1
  NIX_ARGS+=(--impure)
fi

# `nix path-info` evaluates the package but never downloads or builds it.
# --offline keeps this quick: if the flake itself still has to be fetched, the
# user should see the notification before that, not after it. The price is that
# an update of an unlocked flake may be downloaded without a notification.
is_available() {
  nix path-info --offline "${NIX_ARGS[@]}" "$INSTALLABLE" >/dev/null 2>&1
}

# Download the package and print its store paths, one for each output
fetch() {
  nix build "${NIX_ARGS[@]}" "$INSTALLABLE" --no-link --print-out-paths
}

main() {
  local output
  local -a store_paths

  # Only the notification needs to know, so skip the evaluation without it
  if notifications_enabled && ! is_available; then
    notify_download
  fi

  output=$(fetch) ||
    die "Could not download $PNAME." "Start it from a terminal to see the error."

  if [ "$GC_ROOT" = "1" ] && [ -n "$output" ]; then
    mapfile -t store_paths <<<"$output"
    add_gc_root "${store_paths[@]}"
  fi

  exec nix shell "${NIX_ARGS[@]}" "$INSTALLABLE" --command "$EXE" "$@"
}

main "$@"
