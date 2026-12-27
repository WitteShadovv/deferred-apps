#!/usr/bin/env bash

# The old name of `release.py tag`. Remove it together with prepare-release.sh.

set -euo pipefail

if [[ $# != 4 || "$1 $3 $4" != '--version --field tag' ]]; then
  printf 'Usage: %s --version <version> --field tag\n' "$0" >&2
  exit 1
fi
exec "$(dirname "$0")/release.py" tag "$2"
