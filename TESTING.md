# Testing

This document explains how Deferred Apps is tested, which helpers to use, and which checks still require manual verification.

## Quick Commands

Run the full local test and quality suite:

```bash
./scripts/quality-gates.sh
```

Inside the development shell (`nix develop`), `just` lists the single steps:

```bash
just lint              # formatting, statix, deadnix, shellcheck, ruff, actionlint, zizmor
just test <test-name>  # one check
just vm                # a VM test, `just vm updates` for another one
just check-stable      # all checks on the current stable NixOS release
just release-smoke     # rehearse a release
```

Run a specific check:

```bash
nix build .#checks.x86_64-linux.<test-name>
```

Run a specific check with logs:

```bash
nix build .#checks.x86_64-linux.<test-name> -L
```

List available checks:

```bash
nix flake show --json | jq '.checks["x86_64-linux"] | keys'
```

## Test Categories

The test suite is organized in `tests/`.

| File | Focus |
| --- | --- |
| `internal.nix` | internal helper behavior |
| `library.nix` | `mkDeferredApp` in pname mode |
| `package-mode.nix` | `mkDeferredApp` in package mode |
| `batch.nix` | batch helpers |
| `collision.nix` | terminal command collision detection |
| `module.nix` | NixOS module integration |
| `home-manager.nix` | Home Manager module integration |
| `nested.nix` | nested attribute paths like `python313Packages.numpy` |
| `error.nix` | expected failures and validation errors |
| `compat.nix` | `default.nix` compatibility checks |
| `cli-mode.nix` | CLI-only wrappers, `cliPackages`, and `cliApps` |
| `wrapper.nix` | wrapper scripts run against fake `nix` commands and a real Nix, and shellcheck; `notification-server.py` plays the desktop for the real `notify-send`, `hidden-terminal.py` a terminal that nobody sees |
| `wrapper-output.nix` | manifest, desktop entry, icon and commands of a wrapper |
| `app-set.nix` | how the modules combine the app lists, `extraApps` and global settings |
| `cli.nix` | the `deferred-apps` command |
| `cli-rescue.nix` | `deferred-apps rescue`, on made-up configurations and an evaluated NixOS |
| `cli-savings.nix` | `deferred-apps savings`, on a small made-up profile |
| `system-fetch.nix` | the fetch service and the warning for confined SELinux logins |
| `deferred-paths.nix` | folders that download themselves: units, refused settings and the service script |
| `keep-compressed.nix` | compressed copies: evaluation, and the service script with a real Nix and binary caches in directories |
| `templates.nix` | flake templates and examples |
| `flatnix-recipe.nix` | flatnix integration, with a stub of flatnix |

The checks named `*-real-nix*` also run with the newest Nix and with Lix, as `<name>-latest` and `<name>-lix`, because the launchers and the command read what Nix prints.

Two directories are flakes of their own, so that their inputs stay out of `flake.lock`. `nix flake check` in the root does not run them:

| Directory | Focus |
| --- | --- |
| `tests/flatnix/` | the real flatnix, run by a separate CI workflow; see [docs/flatnix.md](docs/flatnix.md#what-was-tested) |
| `tests/selinux/` | nixos-selinux in enforcing mode, run by hand; see [docs/selinux.md](docs/selinux.md#tests) |

## VM Tests

`tests/vm/` boots a real NixOS machine and launches real wrappers. These tests are slow and need KVM, so `nix flake check` does not build them. CI runs them on x86_64. Run them explicitly:

```bash
nix build .#vmTests.first-launch -L
nix build .#vmTests.system-fetch -L
nix build .#vmTests.updates -L
nix build .#vmTests.deferred-paths -L
nix build .#vmTests.keep-compressed -L
```

`first-launch` covers package mode: the app is absent from the store and the system closure at boot, is fetched from a local binary cache on first launch by an unprivileged user, runs again with the cache off, fails with a clear error when the cache is unreachable, and survives `nix-collect-garbage` when `gcRoot = true`. A systemd user service also starts the app through `launchers`. It also checks what `deferred-apps status` and `deferred-apps doctor` say about this.

`system-fetch` covers the [fetch service](docs/selinux.md#the-fetch-service) on a machine where ordinary users may not use the Nix daemon.

`updates` covers `updates = "background"` and `keepFor` with two versions of a small app: the old one starts without a network and the user is told, a download that is killed starts again, a second click does not download twice, the launch waits if nobody can be told, a rollback does not start the newer version, the timer ends the protection after 60 days, and an app is not garbage collected while the question of `openAfterDownload` is open. A stand-in for `notify-send` records the notifications; how they look needs a real desktop.

`deferred-paths` covers [folders that download themselves](docs/deferred-folders.md): what starts a download, waiting and failing readers, garbage collection, sleep, and switches while a folder is in use or read all the time.

`keep-compressed` covers [compressed copies](docs/options.md#compressed-copies) from a signed binary cache: the service waits for a network without failing, an ordinary user launches the app offline, also after a garbage collection and on a system that lost a shared dependency, an archive without a valid signature is refused, a damaged one is replaced, nothing of the service runs as root, the Nix daemon cannot write to the copies or follow links there, it can use a cache with a password, and removed names leave nothing behind.

## Test Helpers

Shared helpers live in `tests/lib.nix`.

### `mkCheck`

Use for pure evaluation assertions that do not require building a derivation.

```nix
mkCheck "name" (someCondition == true)
```

Best for:

- option evaluation
- list lengths
- simple invariants

### `mkBuildCheck`

Use when you need to build a wrapper and inspect its output.

```nix
mkBuildCheck "name" derivation ''
  test -f "$drvPath/libexec/deferred-foo" || exit 1
''
```

Best for:

- wrapper file layout
- desktop file presence or absence
- terminal command symlinks
- generated script content

### `mkClosureCheck`

Use to protect closure-size-sensitive behavior.

```nix
mkClosureCheck "name" derivation {
  maxPaths = 5;
  forbiddenPatterns = [ "papirus" ".drv$" ];
}
```

Best for:

- preventing accidental theme/package references
- ensuring `.drv` files do not leak into closures
- keeping CLI-only outputs minimal

### `testShouldFail` and `testListShouldFail`

Use for validation behavior that should fail during evaluation.

Best for:

- invalid `pname` input
- missing attributes
- invalid combinations of options

## Choosing the Right Coverage

### If you change library behavior

Usually update one or more of:

- `library.nix`
- `package-mode.nix`
- `collision.nix`
- `error.nix`
- `cli-mode.nix`

### If you change module options

Usually update one or more of:

- `module.nix`
- `home-manager.nix`
- docs in `docs/options.md` (and `README.md` if the basics change)

### If you change closure-sensitive behavior

Add or update `mkClosureCheck` coverage.

This project is intentionally strict about:

- not pulling large icon themes into runtime closures
- not dragging `.drv` files into system closures
- keeping CLI-only wrappers lightweight

## Manual Checks Still Needed

Some important behaviors are not fully covered by `nix flake check`.

### Runtime wrapper behavior

`tests/wrapper.nix` runs the wrapper scripts against fake `nix`, `nix-store` and `notify-send` commands, and lints them with shellcheck. The VM tests cover real package mode downloads and GC roots. Manual verification may still be needed for:

- first launch of an app given by name, with the real nixpkgs
- how notifications look
- real launcher integration in a desktop environment

### NixOS and Home Manager integration

Automated tests cover evaluation and package generation, but not full activation behavior.

Useful manual checks:

```bash
# NixOS
nixos-rebuild build

# Home Manager
home-manager build
```

Then verify desktop entries, icons, and launcher behavior in a real environment.

### `default.nix` compatibility

`nix flake check` cannot evaluate `default.nix`, because it needs impure evaluation. `./scripts/check-default-nix.sh` does, and is part of the quality gates. It also fails on evaluation warnings.

## Common Debugging Commands

```bash
nix eval .#checks.x86_64-linux.<test-name> --show-trace
nix build .#checks.x86_64-linux.<test-name> -L --keep-failed
nix path-info -rsSh .#checks.x86_64-linux.<test-name>
```

## When in Doubt

Prefer adding a focused regression test over relying on reviewer memory.

If a behavior is difficult to test automatically, document the manual verification steps in the PR.
