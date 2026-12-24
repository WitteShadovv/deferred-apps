#!/usr/bin/env bash
# Make the demo video again: docs/media/record.sh [output directory]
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

for attr in vm info tools font; do
  nix-build "$here/vm.nix" -A "$attr" -o "$out/$attr" \
    --max-jobs "${DEMO_JOBS:-2}" --cores "${DEMO_JOBS:-2}" "${args[@]}"
done
export PATH="$out/tools/bin:$PATH" PYTHONDONTWRITEBYTECODE=1

if [ -z "${DEMO_EDIT_ONLY:-}" ]; then
  for number in $(seq "${DEMO_TAKES:-3}"); do
    python3 "$here/record.py" "$out" "$out/take-$number"
  done
fi
python3 "$here/edit.py" "$out" "$out"/take-*
