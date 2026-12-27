#!/usr/bin/env bash

# Evaluate default.nix, the entry point without flakes. `nix flake check` is
# pure and cannot do this. An evaluation warning fails too: every user of
# default.nix would see it.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
log=$(mktemp)
copy=$(mktemp -d)
trap 'rm -rf "$log" "$copy"' EXIT

if ! nix-instantiate --eval --strict --expr "
  let
    deferredApps = import ./default.nix;
  in
  [
    (deferredApps.mkDeferredApp { pname = \"hello\"; }).drvPath
    (deferredApps.lib.\${builtins.currentSystem}.mkDeferredApp { pname = \"hello\"; }).drvPath
    (map (app: app.drvPath) (deferredApps.mkDeferredApps [ \"hello\" ]))
    (map (app: app.drvPath) (deferredApps.mkDeferredAppsFrom \"nixpkgs\" [ \"hello\" ]))
    deferredApps.packages.\${builtins.currentSystem}.deferred-apps.drvPath
    (builtins.attrNames deferredApps.nixosModules)
    (builtins.attrNames deferredApps.homeManagerModules)
    (builtins.attrNames deferredApps.overlays)
  ]
" 2> "$log"; then
  cat "$log" >&2
  exit 1
fi
cat "$log" >&2

if grep -q 'evaluation warning' "$log"; then
  printf 'default.nix evaluates with warnings\n' >&2
  exit 1
fi

# It can only download nixpkgs from GitHub
cp default.nix "$copy"
sed 's/"type": "github"/"type": "git"/' flake.lock > "$copy/flake.lock"
if nix-instantiate --eval "$copy" 2> "$log" || ! grep -q 'Unsupported nixpkgs input type: git$' "$log"; then
  cat "$log" >&2
  printf 'default.nix has no message for another type of input\n' >&2
  exit 1
fi
