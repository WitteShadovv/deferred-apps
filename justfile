# Tasks for local development; `just` lists them. The tools come from the
# development shell (`nix develop`). CI runs the same scripts and recipes.

system := `nix eval --impure --raw --expr builtins.currentSystem`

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
lint: lint-nix lint-scripts lint-workflows lint-changelog lint-versions

[private]
lint-nix:
    git ls-files '*.nix' | xargs nixfmt --check
    git ls-files '*.nix' | xargs deadnix --fail
    git ls-files '*.nix' | xargs -n 1 statix check

[private]
lint-scripts:
    git ls-files 'scripts/*.sh' | xargs shellcheck --external-sources --source-path=SCRIPTDIR
    git ls-files '*.py' | xargs ruff format --check
    git ls-files '*.py' | xargs ruff check

[private]
lint-workflows:
    actionlint
    zizmor --offline .github

[private]
lint-changelog:
    ./scripts/changelog.py check

# All flake examples pin the same release. A script updates the tarball ones in README.md.
[private]
lint-versions:
    git grep -hoE 'github:WitteShadovv/deferred-apps/v[0-9][0-9A-Za-z.-]*' | sort | uniq -c | awk '{ print } END { exit NR != 1 }'

# Build one check, for example `just test lib-basic-pname`
test name:
    nix build --print-build-logs --no-link .#checks.{{ system }}.{{ name }}

# Run a VM test (slow, needs KVM)
vm name="first-launch":
    nix build --print-build-logs --no-link .#vmTests.{{ name }}

# All checks against the pinned stable NixOS release
check-stable:
    ./scripts/check-stable.sh

# Rehearse a release in a throwaway repository
release-smoke:
    ./scripts/smoke-test-release-tooling.sh
