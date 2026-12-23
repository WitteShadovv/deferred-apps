#!/usr/bin/env bash
# Make the dark versions from the light ones. Edit only the light files.
# Readers see their own system font, so check that the text also fits with a
# wide one such as DejaVu Sans.
set -euo pipefail
cd "$(dirname "$0")"
for name in first-launch rebuild-download; do
  sed -e 's/#ffffff/#0d1117/g; s/#f6f8fa/#161b22/g; s/#fff4ec/#2b1a10/g; s/#d0d7de/#30363d/g' \
    -e 's/#8c959f/#6e7681/g; s/#57606a/#9da7b3/g; s/#1f2328/#f0f6fc/g' \
    -e 's/#257de0/#338ced/g; s/#f47230/#e76624/g' "$name-light.svg" >"$name-dark.svg"
done
