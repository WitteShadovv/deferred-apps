# Tasks for local development; `just` lists them. The tools come from the
# development shell (`nix develop`). CI runs the same scripts and recipes.

system := `nix eval --impure --raw --expr builtins.currentSystem`
example := 'github:WitteShadovv/deferred-apps/v[0-9][0-9A-Za-z.-]*'

[private]
default:
    @just --list

# Everything a pull request must pass, except the VM test
gates:
    ./scripts/quality-gates.sh

# Format all Nix and Python files
fmt:
    git ls-files '*.nix' | xargs nixfmt
    git ls-files '*.py' | xargs ruff format

# Every linter, without changing a file
lint: lint-nix lint-scripts lint-workflows lint-vm-tests lint-changelog lint-versions

[private]
lint-nix:
    git ls-files '*.nix' | xargs nixfmt --check
    git ls-files '*.nix' | xargs deadnix --fail
    git ls-files '*.nix' | xargs -n 1 statix check

[private]
lint-scripts:
    git ls-files 'scripts/*.sh' 'docs/*.sh' | xargs shellcheck --external-sources --source-path=SCRIPTDIR
    git ls-files '*.py' | xargs ruff format --check
    git ls-files '*.py' | xargs ruff check

[private]
lint-workflows:
    actionlint
    zizmor --offline .github

# CI and the weekly workflow run every VM test
[private]
lint-vm-tests:
    { sed -n 's/^  \([a-z0-9-]*\) = import .*/\1/p' tests/vm/default.nix; \
      sed -n 's/^ *test: \[\(.*\)\]$/\1/p' .github/workflows/ci.yml .github/workflows/channels.yml \
        | tr -d '" ' | tr , '\n' | grep .; } | sort | uniq -c \
      | awk '$1 != 3 { print $2 " is not in all three lists"; bad = 1 } END { exit bad || !NR }'

[private]
lint-changelog:
    ./scripts/changelog.py check

# All flake examples pin the same release. A script updates the tarball ones in README.md.
[private]
lint-versions:
    git grep -hoE '{{ example }}' | sort | uniq -c | awk '{ print } END { exit NR != 1 }'

# Build one check, for example `just test lib-basic`
test name:
    nix build --print-build-logs --no-link .#checks.{{ system }}.{{ name }}

# Run a VM test (slow, needs KVM)
vm name="first-launch":
    nix build --print-build-logs --no-link .#vmTests.{{ name }}

# All checks against the pinned stable NixOS release
check-stable:
    ./scripts/check-stable.sh

# Name a version in all flake examples, for example `just examples-version v0.4.0`
examples-version version: && lint-versions
    tag=$(./scripts/release-metadata.sh --version {{ quote(version) }} --field tag) \
      && git grep -lE '{{ example }}' \
      | xargs sed -i -E "s|{{ example }}|github:WitteShadovv/deferred-apps/$tag|g"

# Update the lists of apps in lib/ and search/ from nixpkgs (downloads several GB)
update-data:
    #!/usr/bin/env bash
    set -euo pipefail
    directory=$(mktemp -d)
    trap 'rm -r "$directory"' EXIT
    # The index of update-app-ids.py, once for all scripts
    index=$(grep -o 'https://[^"]*index-x86_64-linux' scripts/update-app-ids.py)
    python3 -c 'import sys, urllib.request as r; r.urlretrieve(*sys.argv[1:])' "$index" "$directory/files"
    ./scripts/update-app-ids.py "$directory"
    ./scripts/update-desktop-entries.py "$directory"
    # Reads what the first two have written
    ./scripts/update-shared-names.py
    ./scripts/update-search-ids.py "$directory"

# Rehearse a release in a throwaway repository
release-smoke:
    ./scripts/smoke-test-release-tooling.sh
