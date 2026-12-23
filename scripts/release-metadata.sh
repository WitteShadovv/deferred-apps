#!/usr/bin/env bash

set -euo pipefail

normalize_release_tag() {
  local version="$1"

  if [[ -z "$version" ]]; then
    printf 'release version must not be empty\n' >&2
    return 1
  fi

  version="v${version#v}"
  if [[ ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    printf 'not a release version (such as 0.4.0 or v0.4.0-rc.1): %s\n' "$version" >&2
    return 1
  fi
  printf '%s\n' "$version"
}

release_version_from_tag() {
  local tag="$1"
  printf '%s\n' "${tag#v}"
}

release_asset_name() {
  local tag="$1"
  printf 'deferred-apps-%s.tar.gz\n' "$tag"
}

release_asset_url() {
  local tag="$1"
  local asset_name

  asset_name=$(release_asset_name "$tag")
  printf 'https://github.com/WitteShadovv/deferred-apps/releases/download/%s/%s\n' "$tag" "$asset_name"
}

release_output_path() {
  local repo_root="$1"
  local tag="$2"
  local asset_name

  asset_name=$(release_asset_name "$tag")
  printf '%s/dist/%s\n' "$repo_root" "$asset_name"
}

usage() {
  printf 'Usage: %s --version <version> --field <tag|version|asset-name|asset-url|output-path> [--repo-root <path>]\n' "$0" >&2
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  version=''
  field=''
  repo_root=''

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
      --field)
        [[ $# -ge 2 ]] || {
          usage
          exit 1
        }
        field="$2"
        shift 2
        ;;
      --repo-root)
        [[ $# -ge 2 ]] || {
          usage
          exit 1
        }
        repo_root="$2"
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

  [[ -n "$version" && -n "$field" ]] || {
    usage
    exit 1
  }

  tag=$(normalize_release_tag "$version")

  case "$field" in
    tag)
      printf '%s\n' "$tag"
      ;;
    version)
      release_version_from_tag "$tag"
      ;;
    asset-name)
      release_asset_name "$tag"
      ;;
    asset-url)
      release_asset_url "$tag"
      ;;
    output-path)
      [[ -n "$repo_root" ]] || {
        printf '--repo-root is required for output-path\n' >&2
        exit 1
      }
      release_output_path "$repo_root" "$tag"
      ;;
    *)
      usage
      exit 1
      ;;
  esac
fi
