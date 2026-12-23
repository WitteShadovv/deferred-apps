#!/usr/bin/env bash

# Run all flake checks against the stable NixOS release pinned in
# .github/nixpkgs-stable instead of the nixpkgs in flake.lock.
# Arguments go to `nix flake check`.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

rev=$(jq -er '.nodes.nixpkgs.locked.rev' .github/nixpkgs-stable/flake.lock)

nix flake check --print-build-logs --no-write-lock-file \
  --override-input nixpkgs "github:NixOS/nixpkgs/$rev" "$@"
