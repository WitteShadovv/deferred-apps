# Contributing to Deferred Apps

Thanks for contributing.

Deferred Apps is a small project with a strict bar for correctness: wrappers must stay lightweight, documentation must match behavior, and contributor changes should be easy to review.

## Your First Contribution

Look through the [open issues](https://github.com/WitteShadovv/deferred-apps/issues), or fix something that bothers you. If there is an issue for it, leave a comment before you start, so that two people do not do the same work. You do not need permission.

Reports from a real desktop help as much as code, because the automated tests do not cover GNOME or KDE.

If you get stuck, open a draft pull request with what you have and ask there. If you cannot run all checks, say which ones you left out. A half-finished pull request is fine as long as it says so.

One person reviews everything in spare time, so an answer can take a while. No response time is promised.

## Before You Start

- Read the [README](README.md) for user-facing behavior and examples.
- Read [TESTING.md](TESTING.md) before changing code or tests.
- If you are changing core behavior, read the comments at the top of `package.nix`, `modules/shared.nix` and `wrappers/`.
- Keep changes focused. Small, reviewable patches are preferred.

## Development Setup

### Requirements

- [Nix](https://nixos.org/)
- Flakes enabled
- A Linux environment for the full test and module workflow

### Enter the development shell

```bash
nix develop
```

This provides the tools used by local checks and CI. `just` lists the available tasks.

## Recommended Workflow

1. Start a branch from `development`. Pull requests go there; `main` only receives finished work from `development`.
2. Understand the requirement before editing code.
3. Add or update tests first when behavior changes.
4. Implement the smallest change that satisfies the requirement.
5. Update docs in the same patch when user-facing behavior or options change.
6. Run local quality gates before opening a PR.

## Required Quality Gates

Run this before submitting a pull request:

```bash
./scripts/quality-gates.sh
```

It runs the linters (`just lint`), evaluates `default.nix`, rehearses a release and runs `nix flake check`. `just fmt` or `nix fmt` fixes the formatting. If any check fails, fix it before requesting review.

CI also runs the checks on aarch64 and on the current stable NixOS release, and the VM test. The `CI Success` job sums them all up.

## Testing Expectations

### When tests are required

Add or update tests for:

- library behavior in `package.nix`
- module option behavior in `modules/shared.nix`
- regression fixes
- new configuration surface
- collision detection or closure-size-sensitive behavior

Documentation-only changes usually do not need new tests, but they should still keep examples and option references accurate.

### Pick the right test style

- Use `mkCheck` for pure evaluation assertions.
- Use `mkBuildCheck` for wrapper output structure.
- Use `mkClosureCheck` for closure-size and dependency guarantees.
- Use `testShouldFail` / `testListShouldFail` for expected failures.

See [TESTING.md](TESTING.md) for categories, commands, and manual checks.

## Documentation Parity

Documentation is part of the product.

If your change affects user-visible behavior, also update the relevant docs in the same PR:

- `README.md` and `docs/` for user-facing configuration and behavior
- `TESTING.md` for contributor-facing test guidance
- inline code comments where they explain non-obvious design constraints

Examples in documentation should be realistic and consistent with the current module surface.

## Changelog

A change that users notice adds a file to `changelog.d/`, for example `changelog.d/my-branch.fixed.md`. [Its README](changelog.d/README.md) describes the format. Do not edit `CHANGELOG.md` by hand.

## Commit Messages

Use concise, descriptive commits:

```text
<type>: <short description>
```

Common types:

- `feat`
- `fix`
- `docs`
- `test`
- `refactor`
- `chore`

Examples:

- `fix: prevent terminal command collisions in cli mode`
- `docs: document cliPackages and notification overrides`

## Pull Requests

PRs should explain both the change and the reason for it.

Include:

- a short summary
- relevant context or linked issue
- tests run locally
- screenshots or launcher behavior notes if desktop-facing behavior changed

Before opening a PR, confirm:

- the patch is scoped and reviewable
- tests and checks are green locally
- docs were updated for any user-facing change
- no unrelated cleanup was bundled in

## Maintenance

- **Updates:** Dependabot opens monthly pull requests against `development` for nixpkgs, the GitHub Actions and the pre-commit hooks. Review and merge them by hand once CI is green.
- **Early warning:** the `Newest nixpkgs` workflow runs all checks and VM tests weekly on the newest unstable and stable nixpkgs. A failure does not affect users or pull requests; it shows what the next update will need.
- **New NixOS release:** twice a year, change the branch in `.github/nixpkgs-stable/flake.nix`, then run `nix flake update --flake ./.github/nixpkgs-stable` and `just check-stable`.

GitHub reads `dependabot.yml` and the schedules from `main`, so changes to them take effect after a merge to `main`. It also disables scheduled workflows after 60 days without activity in the repository; the Actions tab has a button to enable them again.

## Releases

1. Edit the [versions that no script updates](#version-edits-by-hand) and merge that into `development`.
2. Run the `Prepare release` workflow with the version, for example `0.4.0`. It opens a pull request against `development` that updates the tarball hash in `README.md` and moves the changelog fragments into `CHANGELOG.md`.
3. Approve its CI run, review it, and merge it. Merge `development` into `main`.
4. Tag that commit on `main` and push the tag: `git tag v0.4.0 && git push origin v0.4.0`. The `Release` workflow runs all of CI, checks the hash and the changelog, and publishes the release.

The hash covers every file except `README.md`, `CHANGELOG.md` and `changelog.d/`. If any other file changes between steps 2 and 4, the `Release` workflow stops; prepare the release again.

A release candidate works the same way, with a version such as `0.4.0-rc.1`; it is published as a prerelease. Preparing `0.4.0` later merges the changelog sections of its candidates into one.

### Version edits by hand

`git grep -nF v0.3.0`, with the version of the last release, finds most of these places. All of them except `README.md` count for the hash, so edit them before you prepare the release. `just lint` fails if the flake examples pin different versions:

- `README.md`: the version in the flake examples (the script only updates the `fetchTarball` ones), and the notes on which version has what
- `docs/`: the same notes, "not released yet", and the version in the flakes of `home-manager.md` and in the command in `faq-and-trust.md`. In `docs/images/`, edit the light pictures and run `make-dark.sh`.
- `templates/`: the version in `README.md` and in each `flake.nix`, and the comments in `deferred-apps.nix`, which must stay the same file in all templates
- `examples/`: the comments about versions, and the options that only the new release has
- `flake.nix`: the welcome texts of the templates
- `scripts/check-templates.sh`: the version it writes into a test flake
- `SUPPORT.md`, and the placeholders in `.github/ISSUE_TEMPLATE/`

`nix flake init -t` reads the default branch, so the templates name the new release as soon as `main` has them: push the tag right after that merge. After the tag is pushed, run `./scripts/check-templates.sh`: it fetches the new release like a user would. Before that, test the working tree:

```bash
./scripts/check-templates.sh --override-input deferred-apps "path:$PWD"
```

## Issue Reports and Feature Requests

Please use the [issue forms](https://github.com/WitteShadovv/deferred-apps/issues/new/choose).

For bugs, include:

- Nix / NixOS / Home Manager context
- whether you used `packages`, `apps`, `cliPackages`, `cliApps`, or `extraApps`
- the exact error message
- a minimal reproducer when possible

## Review Guidelines

The fastest-reviewed contributions tend to:

- preserve existing architecture
- avoid expanding closure size accidentally
- include regression coverage
- keep option docs synchronized with `modules/shared.nix`
- explain tradeoffs clearly when behavior changes

## Need Help?

See [SUPPORT.md](SUPPORT.md) for questions. If you plan a larger change, open an issue with the idea first, so that you do not spend time on something that does not fit the project.
