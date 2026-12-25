#!/usr/bin/env bash

set -euo pipefail

script_dir=$(dirname "$(readlink -f "$0")")
# shellcheck source=./release-metadata.sh
source "$script_dir/release-metadata.sh"

usage() {
  printf 'Usage: %s --version <version> [--ref <git-ref>] [--output <path>] [--readme <path>] [--check]\n' "$0" >&2
}

version=''
ref='HEAD'
output=''
readme=''
check_only='0'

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
    --readme)
      [[ $# -ge 2 ]] || {
        usage
        exit 1
      }
      readme="$2"
      shift 2
      ;;
    --check)
      check_only='1'
      shift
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

repo_root=$(git rev-parse --show-toplevel)
scripts_dir="$repo_root/scripts"
tag=$(normalize_release_tag "$version")

if [[ "$check_only" != '1' ]] && git rev-parse --quiet --verify "refs/tags/$tag" > /dev/null; then
  printf '%s is released already: the tag exists\n' "$tag" >&2
  exit 1
fi

# The hash is that of the commit, without the files that do not count for it
if [[ "$check_only" != '1' && "$ref" == 'HEAD' ]]; then
  changes=$(git -C "$repo_root" status --porcelain -- \
    . ':(exclude)README.md' ':(exclude)CHANGELOG.md' ':(exclude)changelog.d')
  if [[ -n "$changes" ]]; then
    printf 'Commit these changes first, or the hash does not cover them:\n%s\n' "$changes" >&2
    exit 1
  fi
fi

# The documentation is edited by hand, see CONTRIBUTING.md. A candidate is not the release.
if [[ "$tag" != *-* ]] &&
  git grep -nE "${tag//./\\.}[^.]{0,40}not released yet" "$ref" -- >&2; then
  printf 'These places say that %s is not released yet. Edit them first.\n' "$tag" >&2
  exit 1
fi

tarball_args=(--version "$version" --ref "$ref")
if [[ -n "$output" ]]; then
  tarball_args+=(--output "$output")
fi

tarball_path=$("$scripts_dir/create-release-source-tarball.sh" "${tarball_args[@]}")

update_args=(--version "$version" --tarball "$tarball_path")
if [[ -n "$readme" ]]; then
  update_args+=(--readme "$readme")
fi

if [[ "$check_only" != '1' ]]; then
  # First, because it changes nothing if there is nothing to release
  "$scripts_dir/changelog.py" release "$tag"
  "$scripts_dir/update-readme-release-snippets.py" "${update_args[@]}"
fi
"$scripts_dir/update-readme-release-snippets.py" "${update_args[@]}" --check
"$scripts_dir/changelog.py" released "$tag"

hash=$("$scripts_dir/compute-release-nix-hash.sh" --tarball "$tarball_path")
mode='Prepared'
if [[ "$check_only" == '1' ]]; then
  mode='Verified'
fi
printf '%s release %s\nTarball: %s\nNix sha256: %s\n' "$mode" "$tag" "$tarball_path" "$hash"
