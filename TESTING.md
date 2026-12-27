# Testing

## Commands

Run everything that a pull request needs, except the VM tests:

```bash
./scripts/quality-gates.sh
```

Inside `nix develop`, `just` lists the single steps:

```bash
just lint              # formatting, statix, deadnix, shellcheck, ruff, actionlint, zizmor
just test <test-name>  # one check
just vm                # the VM test first-launch, `just vm updates` for another one
just check-stable      # all checks on the current stable NixOS release
just release-smoke     # rehearse a release
```

Without `just`:

```bash
nix build .#checks.x86_64-linux.<test-name> -L
nix flake show --json | jq '.checks["x86_64-linux"] | keys'   # names of all checks
```

## Test files

These are in `tests/`:

| File | Focus |
| --- | --- |
| `internal.nix` | internal helpers |
| `library.nix` | `mkDeferredApp` with `pname` |
| `package-mode.nix` | `mkDeferredApp` with `package` |
| `batch.nix` | functions that take a list |
| `collision.nix` | two apps with the same command, name or desktop entry |
| `module.nix` | NixOS module, and the launchers of both modules |
| `home-manager.nix` | what is different in the Home Manager module |
| `nested.nix` | attribute paths like `python313Packages.numpy` |
| `error.nix` | the texts of errors |
| `cli-mode.nix` | launchers with `cliOnly` |
| `wrapper/` | launcher scripts with fake `nix` commands and with a real Nix, and shellcheck. Each file has one subject |
| `wrapper-output.nix` | manifest, desktop entry, icon and commands of a launcher |
| `app-set.nix` | how the modules combine the app lists, `extraApps` and global settings |
| `cli.nix` | the `deferred-apps` command |
| `cli-rescue.nix` | `deferred-apps rescue` |
| `cli-savings.nix` | `deferred-apps savings` |
| `system-fetch.nix` | the fetch service and the warning for confined SELinux logins |
| `deferred-paths.nix` | folders that download themselves |
| `keep-compressed.nix` | compressed copies |
| `keep-recipes.nix` | where the modules keep the `.drv` files of `keepDrv` |
| `open-with.nix` | launchers under "Open with" |
| `search.nix` | the app search with its own tests in `search/tests/`, and its option. Its window opens on a virtual display |
| `templates.nix` | templates, examples and snippets of `docs/options.md` |
| `flatnix-recipe.nix` | flatnix integration, with a stub of flatnix |

The checks named `*-real-nix*` also run with the newest Nix (`<name>-latest`) and with Lix (`<name>-lix`).

Two directories are flakes of their own, so that their inputs stay out of `flake.lock`. `nix flake check` does not run them:

| Directory | Focus |
| --- | --- |
| `tests/flatnix/` | [the real flatnix](docs/flatnix.md#tests), run by its own workflow |
| `tests/selinux/` | [nixos-selinux](docs/selinux.md#tests) in enforcing mode, also weekly in the `SELinux` workflow |

## VM tests

`tests/vm/` boots a NixOS machine and starts real launchers. These tests need KVM and are not part of `nix flake check`. CI runs them on x86_64.

```bash
nix build .#vmTests.first-launch -L
```

| Test | What it covers |
| --- | --- |
| `first-launch` | download from a local binary cache as an ordinary user, launch without the cache, error if the cache is unreachable, `gcRoot`, `launchers`, `deferred-apps status` and `doctor` |
| `system-fetch` | the [fetch service](docs/selinux.md#the-fetch-service) where users may not use the Nix daemon |
| `updates` | `updates = "background"`, `keepFor` and `openAfterDownload` with two versions of an app |
| `deferred-paths` | [folders](docs/deferred-folders.md): what starts a download, waiting readers, garbage collection, sleep and switches |
| `keep-compressed` | [compressed copies](docs/options.md#compressed-copies): offline launch, garbage collection, unsigned and damaged archives, access rights, a cache with a password |
| `gnome` | a real app on a real GNOME desktop: popup, progress, second click, Stop button, window, start without the cache |
| `plasma` | the same on a real KDE Plasma desktop, also a failed download and a popup that the user closes |
| `search-gnome` | the [app search](search/README.md) in the overview of GNOME: results, the window with the question, a closed window during a download, a start without one, the list behind the icon |
| `search-plasma` | the same in KRunner, with the results below installed apps |
| `open-file-gnome`, `open-file-plasma` | [a file that no app opens](search/README.md#files-that-no-app-opens): the list, the download, the app with the file, and a file that an installed app keeps |

## Test helpers

They are in `tests/lib.nix`.

| Helper | Use it for |
| --- | --- |
| `mkCheck` | conditions that need no build, such as option values |
| `mkChecks` | several of them, each with a name for the error |
| `mkLauncherCheck` | commands, script variables and desktop entries of launchers |
| `mkBuildCheck` | files, commands and scripts in a built launcher |
| `mkClosureCheck` | the size and the content of a closure |

```nix
mkCheck "name" (someCondition == true)

mkLauncherCheck "name" [
  {
    args.pname = "hello";
    commands = [ "hello" ];
    script = [ ''GC_ROOT="0"'' ];
    entry = [ "Name=Hello" ];
  }
]

mkBuildCheck "name" derivation ''
  test -f "$drvPath/libexec/deferred-foo" || exit 1
''

mkClosureCheck "name" derivation {
  maxPaths = 5;
  forbiddenPatterns = [ "papirus" ".drv$" ];
}
```

The tests in `tests/wrapper/` share `harness.nix`. It has the fake `nix` commands and helpers such as `mkRuntimeCheck`, which runs a launcher against them. Its first comment explains the `FAKE_` variables. List a new file in `tests/wrapper/default.nix`.

## Which tests to change

- Launcher scripts: the file of the subject in `wrapper/`
- Library: `library.nix`, `package-mode.nix`, `collision.nix`, `error.nix` or `cli-mode.nix`
- Module options: `module.nix` and `home-manager.nix`
- Anything that can add store paths to a launcher: a `mkClosureCheck`. Launchers must not contain the icon theme. The modules keep the `.drv` files of `keepDrv` outside of the launchers, see `keep-recipes.nix`.

Checks with `builtins.tryEval` pass for every error. If the text matters, add a line to `error.nix`, or to `app-set-error-texts` for the modules.

A bug fix should come with a test that fails without it. If something is hard to test automatically, describe in the pull request how you checked it.

## Check by hand

The automated tests do not cover these:

- the first launch of an app given by name, with the real nixpkgs
- menu entries, icons and notifications on desktops other than GNOME and KDE Plasma

`nixos-rebuild build` or `home-manager build` with your own configuration is a good start.

`nix flake check` cannot evaluate `default.nix`. `./scripts/check-default-nix.sh` does that and is part of the quality gates.

## Debugging

```bash
nix eval .#checks.x86_64-linux.<test-name> --show-trace
nix build .#checks.x86_64-linux.<test-name> -L --keep-failed
nix path-info -rsSh .#checks.x86_64-linux.<test-name>
```
