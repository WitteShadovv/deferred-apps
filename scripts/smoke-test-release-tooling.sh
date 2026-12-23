#!/usr/bin/env bash

# Rehearse a release in a throwaway repository: prepare it, commit the result
# as the preparation pull request does, run the check that release.yml runs on
# the tag, and fetch the tarball with the hash the README then shows.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

version='v0.0.0-smoke'
clone="$tmpdir/repo"

fail() {
  printf 'Release smoke test: %s\n' "$1" >&2
  exit 1
}

# The tracked files as they are in the working tree, so that uncommitted
# changes to the tooling are tested too.
mkdir "$clone"
(cd "$repo_root" && git ls-files -z | while IFS= read -r -d '' file; do
  if [[ -e "$file" ]]; then printf '%s\0' "$file"; fi
done | tar --null --files-from=- -cf -) | tar -xf - -C "$clone"

cd "$clone"
git init --quiet
git config user.name 'Smoke test'
git config user.email 'smoke-test@example.invalid'
git config commit.gpgSign false
printf -- '- A change only the smoke test makes.\n' > changelog.d/smoke-test.added.md
git add --all
git commit --quiet --message 'snapshot'

./scripts/prepare-release.sh --version "$version"
git add --all
git commit --quiet --message 'prepare release'

# What release.yml runs on the tag
./scripts/prepare-release.sh --version "$version" --check \
  || fail 'the committed README does not match the release'
./scripts/changelog.py notes "$version" | grep -qF 'only the smoke test makes' \
  || fail 'the release notes miss a changelog fragment'

# What a user runs
sha256=$(sed -n 's/^ *sha256 = "\(.*\)";$/\1/p' README.md | sort -u)
nix-instantiate --eval --expr "
  builtins.pathExists \"\${fetchTarball {
    url = \"file://$clone/dist/deferred-apps-$version.tar.gz\";
    sha256 = \"$sha256\";
  }}/default.nix\"
" | grep -qx true || fail 'the tarball does not have the hash in the README'

# A change after the preparation must not be released under the old hash
printf '# changed\n' >> package.nix
git commit --quiet --all --message 'late change'
if ./scripts/prepare-release.sh --version "$version" --check > /dev/null 2>&1; then
  fail 'a change after the preparation was not noticed'
fi

printf 'Release tooling smoke test passed\n'
