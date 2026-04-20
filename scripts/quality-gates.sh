#!/usr/bin/env bash

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)

cd "$repo_root"

printf '==> nix flake check\n'
nix flake check --print-build-logs

printf '==> statix check .\n'
nix develop .#ci --command statix check .

printf '==> deadnix --fail -L .\n'
nix develop .#ci --command deadnix --fail -L .

printf '==> release tooling smoke test\n'
./scripts/smoke-test-release-tooling.sh

printf '==> nix fmt . -- --check\n'
nix fmt . -- --check
