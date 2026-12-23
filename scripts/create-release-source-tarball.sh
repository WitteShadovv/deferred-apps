#!/usr/bin/env bash

set -euo pipefail

script_dir=$(dirname "$(readlink -f "$0")")
# shellcheck source=./release-metadata.sh
source "$script_dir/release-metadata.sh"

usage() {
  printf 'Usage: %s --version <version> [--ref <git-ref>] [--output <path>]\n' "$0" >&2
}

version=''
ref='HEAD'
output=''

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
    --ref)
      [[ $# -ge 2 ]] || {
        usage
        exit 1
      }
      ref="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || {
        usage
        exit 1
      }
      output="$2"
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
git -C "$repo_root" rev-parse --verify "${ref}^{commit}" >/dev/null

if [[ -z "$output" ]]; then
  output=$(release_output_path "$repo_root" "$tag")
elif [[ "$output" != /* ]]; then
  output="$repo_root/$output"
fi

mkdir -p "$(dirname "$output")"

tmp_output="${output}.tmp"
prefix="deferred-apps-${tag}/"

rm -f "$tmp_output"
# The README shows the hash of this tarball, so it cannot be in it. The changelog
# is written after the hash too. GitHub's own source archives have them.
git -C "$repo_root" archive --format=tar --prefix="$prefix" "$ref" -- \
  . ':(exclude)README.md' ':(exclude)CHANGELOG.md' ':(exclude)changelog.d' |
  gzip -n > "$tmp_output"
mv "$tmp_output" "$output"

printf '%s\n' "$output"
