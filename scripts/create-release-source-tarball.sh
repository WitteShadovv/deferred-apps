#!/usr/bin/env bash

set -euo pipefail

script_dir=$(dirname "$(readlink -f "$0")")
# shellcheck source=./release-metadata.sh
source "$script_dir/release-metadata.sh"

usage() {
  printf 'Usage: %s --version <version>\n' "$0" >&2
}

version=''

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || {
        usage
        exit 1
      }
      version="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 1
      ;;
  esac
done

[[ -n "$version" ]] || {
  usage
  exit 1
}

tag=$(normalize_release_tag "$version")

repo_root=$(git rev-parse --show-toplevel)
output="$repo_root/dist/deferred-apps-$tag.tar.gz"
mkdir -p "$repo_root/dist"

tmp_output="${output}.tmp"
prefix="deferred-apps-${tag}/"

rm -f "$tmp_output"
# The README shows the hash of this tarball, so it cannot be in it. The changelog
# is written after the hash too. GitHub's own source archives have them.
git -C "$repo_root" archive --format=tar --prefix="$prefix" HEAD -- \
  . ':(exclude)README.md' ':(exclude)CHANGELOG.md' ':(exclude)changelog.d' |
  gzip -n > "$tmp_output"
mv "$tmp_output" "$output"

printf '%s\n' "$output"
