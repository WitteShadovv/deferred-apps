#!/usr/bin/env bash

# The old name of `release.py prepare` and `release.py check`. GitHub runs
# prepare-release.yml from main with the scripts of development. Remove this file
# when prepare-release.yml on main calls release.py.

set -euo pipefail

case "$#:${1-}:${3-}" in
  2:--version:) command=prepare ;;
  3:--version:--check) command=check ;;
  *)
    printf 'Usage: %s --version <version> [--check]\n' "$0" >&2
    exit 1
    ;;
esac
exec "$(dirname "$0")/release.py" "$command" "$2"
