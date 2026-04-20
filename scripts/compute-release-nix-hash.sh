#!/usr/bin/env bash

set -euo pipefail

usage() {
  printf 'Usage: %s --tarball <path>\n' "$0" >&2
}

tarball=''

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tarball)
      [[ $# -ge 2 ]] || {
        usage
        exit 1
      }
      tarball="$2"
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

[[ -n "$tarball" ]] || {
  usage
  exit 1
}

if [[ "$tarball" != /* ]]; then
  tarball="$PWD/$tarball"
fi

[[ -f "$tarball" ]] || {
  printf 'Tarball not found: %s\n' "$tarball" >&2
  exit 1
}

tmpdir=$(mktemp -d)
cleanup() {
  rm -rf "$tmpdir"
}
trap cleanup EXIT

tar -xzf "$tarball" -C "$tmpdir"

shopt -s nullglob
entries=("$tmpdir"/*)
shopt -u nullglob

if [[ ${#entries[@]} -ne 1 || ! -d "${entries[0]}" ]]; then
  printf 'Expected exactly one top-level directory in %s\n' "$tarball" >&2
  exit 1
fi

nix hash path --type sha256 --base32 "${entries[0]}"
