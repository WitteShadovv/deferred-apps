#!/usr/bin/env bash

# The gates of a pull request, as CI runs them on x86_64-linux.

set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

printf '==> just lint\n'
nix develop .#ci --command just lint

printf '==> default.nix\n'
./scripts/check-default-nix.sh

printf '==> release tooling smoke test\n'
nix develop .#ci --command ./scripts/smoke-test-release-tooling.sh

printf '==> nix flake check\n'
nix flake check --print-build-logs
