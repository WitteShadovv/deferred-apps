# Contributing

Bug reports, ideas and pull requests are welcome. Reports from your desktop help as much as code.

Look through the [open issues](https://github.com/WitteShadovv/deferred-apps/issues) or fix something that bothers you. If there is an issue for it, leave a comment before you start. For a larger change open an issue with the idea first.

If you get stuck, open a draft pull request and ask there.

## Setup

You need Linux and [Nix](https://nixos.org/) with flakes enabled.

```bash
nix develop
```

This has all the tools that CI uses. `just` lists the tasks.

The comments at the top of `package.nix`, `modules/shared.nix` and the files in `wrappers/` explain how the parts fit together.

## Making a change

1. Start a branch from `development`. Pull requests go there. `main` only gets finished work from `development`.
2. Add or update tests if the behavior changes. [TESTING.md](TESTING.md) shows which ones.
3. Update `README.md` and `docs/` if users notice the change. The docs describe the latest release only.
4. Add a file to `changelog.d/` if users notice the change. [Its README](changelog.d/README.md) has the format. Do not edit `CHANGELOG.md`.
5. Run the checks:

   ```bash
   ./scripts/quality-gates.sh
   ```

This runs the linters, evaluates `default.nix`, rehearses a release and runs `nix flake check`. `just fmt` fixes the formatting. If you cannot run everything, say in the pull request what you left out.

CI also runs the checks on aarch64 and on the stable NixOS release, and the VM tests. The `CI Success` job sums them up.

If a change should not change any output, `./scripts/compare-outputs.sh development` shows whether that is true. It compares the derivations of the checks, some launchers and two configurations with those of your commit.

Keep a pull request to one topic. Add a screenshot if something looks different on the desktop.

## Commit messages

```text
<type>: <short description>
```

Types are `feat`, `fix`, `docs`, `test`, `refactor` and `chore`. For example `fix: prevent terminal command collisions in cli mode`.

## Maintenance

- Dependabot opens monthly pull requests against `development` for nixpkgs, the GitHub Actions and the pre-commit hooks. Review and merge them by hand once CI is green.
- The `Newest nixpkgs` workflow runs all checks and VM tests weekly on the newest unstable and stable nixpkgs. A failure shows what the next update will need.
- After a new NixOS release, change the branch in `.github/nixpkgs-stable/flake.nix`. Then run `nix flake update --flake ./.github/nixpkgs-stable` and `just check-stable`.

GitHub reads `dependabot.yml` and the schedules from `main`. It disables scheduled workflows after 60 days without activity in the repository. You can enable them again in the Actions tab.

## Releases

1. Edit the [versions that no script updates](#version-edits-by-hand). Run `./scripts/update-app-ids.py`, which adds the IDs of new apps to `lib/app-ids.json`. Run `./scripts/update-desktop-entries.py`, which updates the menu entries in `lib/desktop-entries.json` and downloads several GB for that. Run `./scripts/update-shared-names.py` after these two, which updates the names that several packages share. Run `./scripts/update-search-ids.py`, which updates the Flathub IDs in `search/index.json`. Merge all of it into `development`.
2. Run the `Prepare release` workflow with the version, for example `0.4.0`. It opens a pull request against `development`. This updates the tarball version and hash in `README.md` and moves the changelog fragments into `CHANGELOG.md`.
3. Approve its CI run, review it and merge it. Merge `development` into your local `main` with `git merge --no-ff development`. Do not push `main` yet.
4. Tag that commit and push only the tag: `git tag v0.4.0 && git push origin v0.4.0`. The `Release` workflow runs all of CI, checks the hash and the changelog and publishes the release.
5. Push `main` when the release is published: `git push origin main`.
6. Run `./scripts/check-templates.sh`. It fetches the new release like a user would.

The README and the templates on `main` name the new release. With this order it exists before anybody reads about it.

The hash covers every file except `README.md`, `CHANGELOG.md` and `changelog.d/`. If any other file changes between steps 2 and 4, the `Release` workflow stops. Prepare the release again in that case.

A release candidate works the same way with a version such as `0.4.0-rc.1` and is published as a prerelease. Preparing `0.4.0` later merges the changelog sections of its candidates into one.

### Version edits by hand

`git grep -nF v0.3.0`, with the version of the last release, finds these places. All except `README.md` count for the hash, so edit them before you prepare the release.

- `README.md`: the flake examples. The script only updates the `fetchTarball` ones.
- `docs/`: the flakes in `home-manager.md` and the command in `faq-and-trust.md`. Change the version in `measurements.md` only if you measure again.
- `templates/`: `README.md` and each `flake.nix`
- `flake.nix`: the welcome text of the `add` template
- `scripts/check-templates.sh`: the version it writes into a test flake
- `.github/ISSUE_TEMPLATE/`: the placeholders

Also look for notes that say "not released yet". Preparing the release fails if one names the new version. In `docs/images/` edit the light pictures and run `make-dark.sh`. `deferred-apps.nix` must stay the same file in all templates.

`just lint` fails if the flake examples pin different versions. To test the templates before the release:

```bash
./scripts/check-templates.sh --override-input deferred-apps "path:$PWD"
```
