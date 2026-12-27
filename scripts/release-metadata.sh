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

release_asset_url() {
  local tag="$1"
  printf 'https://github.com/WitteShadovv/deferred-apps/releases/download/%s/deferred-apps-%s.tar.gz\n' "$tag" "$tag"
}

usage() {
  printf 'Usage: %s --version <version> --field <tag|asset-url>\n' "$0" >&2
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  version=''
  field=''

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
    asset-url)
      release_asset_url "$tag"
      ;;
    *)
      usage
      exit 1
      ;;
  esac
fi
