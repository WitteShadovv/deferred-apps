#!/usr/bin/env bash
# Record the demo again: docs/media/record.sh [output directory]
# See docs/media/README.md.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here/../../dist/demo-media}
mkdir -p "$out"
out=$(cd "$out" && pwd)

args=()
if [ -n "${DEMO_NIXPKGS:-}" ]; then
  args+=(--argstr nixpkgs "$DEMO_NIXPKGS")
fi
if [ -n "${DEMO_DEFERRED_APPS:-}" ]; then
  args+=(--argstr deferredApps "$DEMO_DEFERRED_APPS")
fi
if [ -n "${DEMO_APP:-}" ]; then
  args+=(--argstr app "$DEMO_APP")
fi

for attr in vm info tools; do
  nix-build "$here/vm.nix" -A "$attr" -o "$out/$attr" \
    --max-jobs "${DEMO_JOBS:-2}" --cores "${DEMO_JOBS:-2}" "${args[@]}"
done

PATH="$out/tools/bin:$PATH" python3 "$here/record.py" "$out"
