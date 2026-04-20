#!/usr/bin/env bash

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
tmpdir=$(mktemp -d)

cleanup() {
  rm -rf "$tmpdir"
}

trap cleanup EXIT

version='v0.0.0-smoke'
readme_copy="$tmpdir/README.md"
tarball_path="$tmpdir/release.tar.gz"

cp "$repo_root/README.md" "$readme_copy"

"$repo_root/scripts/prepare-release.sh" \
  --version "$version" \
  --ref HEAD \
  --output "$tarball_path" \
  --readme "$readme_copy"

"$repo_root/scripts/prepare-release.sh" \
  --version "$version" \
  --ref HEAD \
  --output "$tarball_path" \
  --readme "$readme_copy" \
  --check

printf 'Release tooling smoke test passed for %s\n' "$version"
