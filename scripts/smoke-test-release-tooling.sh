#!/usr/bin/env bash

# Rehearse a release candidate and then its final release in a throwaway
# repository: prepare each, commit the result as the preparation pull request
# does, run the check that release.yml runs on the tag, and fetch the tarball
# with the hash the README then shows.

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

candidate='v0.0.0-rc.1'
version='v0.0.0'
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
git add --all
git commit --quiet --message 'snapshot'

prepare_and_check() {
  ./scripts/release.py prepare "$1"
  git add --all
  git commit --quiet --message "prepare $1"
  # What release.yml runs on the tag
  ./scripts/release.py check "$1" \
    || fail "the committed README does not match $1"
}

expect_note() {
  [[ $(./scripts/changelog.py notes "$1" | grep -cxF -- "$2") == 1 ]] \
    || fail "the notes of $1 do not hold once: $2"
}

# Preparing without anything to release changes no file. In the pull request of a
# release and on its tag, there are no fragments to begin with.
git rm --quiet --ignore-unmatch -- 'changelog.d/*.md' ':(exclude)changelog.d/README.md'
git commit --quiet --allow-empty --message 'no fragments'
if ./scripts/release.py prepare "$version" > /dev/null 2>&1; then
  fail 'a release without changes was prepared'
fi
[[ -z $(git status --porcelain) ]] || fail 'a failed preparation changed files'

printf -- '- Smoke test: in the candidate.\n' > changelog.d/smoke-test.added.md
git add --all
git commit --quiet --message 'first change'

# Only release versions are accepted, with or without the v
[[ $(./scripts/release.py tag "${version#v}") == "$version" ]] \
  || fail "the tag of ${version#v} is not $version"
for wrong in '' v 0.0 0.0.0.0 vv0.0.0 v0.0.0- v0.0.0_1 'v0.0.0 ' $'v0.0.0\n' latest --check; do
  if ./scripts/release.py tag "$wrong" > /dev/null 2>&1; then
    fail "this has a tag, but is not a version: '$wrong'"
  fi
  if ./scripts/release.py prepare "$wrong" > /dev/null 2>&1; then
    fail "this was prepared, but is not a version: '$wrong'"
  fi
done
[[ -z $(git status --porcelain) ]] || fail 'a refused version changed files'

prepare_and_check "$candidate"
expect_note "$candidate" '- Smoke test: in the candidate.'

# The old names, as long as prepare-release.yml on main calls them. Preparing
# again changes nothing.
[[ $(./scripts/release-metadata.sh --version "$candidate" --field tag) == "$candidate" ]] \
  || fail 'release-metadata.sh does not print the tag'
./scripts/prepare-release.sh --version "$candidate"
./scripts/prepare-release.sh --version "$candidate" --check
[[ -z $(git status --porcelain) ]] || fail 'preparing again changed files'
if ./scripts/prepare-release.sh --version 0.0 --check > /dev/null 2>&1; then
  fail 'prepare-release.sh accepted a wrong version'
fi
git tag "$candidate"

# The documentation must not call the final release unreleased
printf '%s is not released yet.\n' "$version" > docs/smoke-test.md
git add --all
git commit --quiet --message 'old documentation'
if ./scripts/release.py prepare "$version" > /dev/null 2>&1; then
  fail 'a release was prepared that the documentation calls unreleased'
fi
[[ -z $(git status --porcelain) ]] || fail 'a refused preparation changed files'
git rm --quiet docs/smoke-test.md
git commit --quiet --message 'new documentation'

# The hash is that of the commit. The changelog and the README do not count.
printf '# not committed\n' >> package.nix
if ./scripts/release.py prepare "$version" > /dev/null 2>&1; then
  fail 'a release was prepared with changes that its hash does not cover'
fi
[[ $(git status --porcelain) == ' M package.nix' ]] || fail 'a refused preparation changed files'
git checkout --quiet -- package.nix
printf '\n' >> README.md

# The final release needs no further change. Its notes hold those of the
# candidate, also when it is prepared again later because of another change.
prepare_and_check "$version"
expect_note "$version" '- Smoke test: in the candidate.'
if grep -qF "## $candidate " CHANGELOG.md; then
  fail 'CHANGELOG.md lists the candidate next to its final release'
fi
sed -i "s/^## $version - .*/## $version - 2000-01-01/" CHANGELOG.md
# Text that somebody has added by hand stays
sed -i "/^## $version /a \\\nSmoke test: an introduction.\\n\\n### Known problems\\n\\n- Smoke test: by hand." CHANGELOG.md
printf -- '- Smoke test: after the candidate.\n' > changelog.d/smoke-test.added.md
git add --all
git commit --quiet --message 'second change'
prepare_and_check "$version"
expect_note "$version" '- Smoke test: in the candidate.'
expect_note "$version" '- Smoke test: after the candidate.'
expect_note "$version" 'Smoke test: an introduction.'
expect_note "$version" '### Known problems'
expect_note "$version" '- Smoke test: by hand.'
if grep -qF "## $version - 2000-01-01" CHANGELOG.md; then
  fail 'preparing again kept the date of the first preparation'
fi

# What release.yml publishes. That job has no Nix.
mkdir "$tmpdir/bin"
printf '#!/bin/sh\nexit 1\n' > "$tmpdir/bin/nix"
chmod +x "$tmpdir/bin/nix"
mv "dist/deferred-apps-$version.tar.gz" "$tmpdir/checked.tar.gz"
tarball=$(PATH="$tmpdir/bin:$PATH" ./scripts/release.py tarball "$version")
[[ $tarball == "$clone/dist/deferred-apps-$version.tar.gz" ]] \
  || fail "the tarball has another path: $tarball"
cmp "$tarball" "$tmpdir/checked.tar.gz" || fail 'the published tarball is not the checked one'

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
if ./scripts/release.py check "$version" > /dev/null 2>&1; then
  fail 'a change after the preparation was not noticed'
fi

# A published version must not be prepared again
git tag "$version"
if ./scripts/release.py prepare "$version" > /dev/null 2>&1; then
  fail 'a version that has a tag was prepared again'
fi
[[ -z $(git status --porcelain) ]] || fail 'a refused preparation changed files'

printf 'Release tooling smoke test passed\n'
