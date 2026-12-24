# The `deferred-apps` command

An optional command that shows which deferred apps are downloaded, downloads them
ahead of time, and helps to free space again. It needs v0.4.0, which is
[not released yet](../README.md#v030-and-v040).

```console
$ deferred-apps status
NAME     STATE                  ON DISK
blender  not downloaded         -
hello    downloaded, protected  36.3 MiB

Together 36.3 MiB. Sizes include dependencies, which apps can share.
```

"Protected" means that a GC root made by Deferred Apps (`gcRoot = true`, or
[`keepFor`](options.md#keep-apps-as-long-as-you-use-them)) keeps the package. Everything else is removed by the next garbage collection, unless
something else on your system uses it. With
[`updates = "background"`](options.md#updates-in-the-background) (v0.5.0), "update
downloading" or "update waiting" means that the app still starts in an older
version.

## Install

Set `programs.deferredApps.cli.enable = true`, in NixOS or Home Manager. To try it
without changing your configuration:

```console
$ nix run github:WitteShadovv/deferred-apps/development#deferred-apps -- status
```

## Commands

| Command | What it does | Network |
|---------|--------------|---------|
| `status [NAME...] [--json]` | Downloaded or not, protected or not, size on disk. `list` is the same. | no, unless `--online` |
| `size [NAME...\|--all] [--json]` | Download size, asked from your binary caches. Downloads no package. | yes |
| `fetch NAME...\|--all` | Downloads apps now, for example before a trip. Creates the GC root of apps with `gcRoot = true`. | yes |
| `clean NAME...\|--stale\|--all` | Removes GC root links. | no |
| `doctor [--json]` | Looks for problems with Nix, the manifests and the GC roots. | no, unless `--online` |

`deferred-apps COMMAND --help` lists all options. Completions for bash, zsh and
fish are included.

### Free space

`clean` removes only links in `~/.local/share/deferred-apps/gcroots` (or below
`$XDG_DATA_HOME`). It shows them first and asks. Without a terminal it changes
nothing unless you add `--yes`. It never deletes a package and never starts a
garbage collection. To free the space, run `nix-collect-garbage` afterwards.

`--stale` picks links that have no use any more: the package is gone, the app is
not installed, it is another version than the installed one, or `gcRoot` is off. An older version
that still starts because its update is missing is not one of them.
If a manifest cannot be read, links of unknown apps are kept.

### Limits

- Apps from the `apps` option are looked up in their flake. Without a network,
  that only works if Nix has the flake cached; the state is `unknown` otherwise.
  For an unlocked flake such as `nixpkgs`, the answer can change when Nix
  refreshes it.
- Nix reports download sizes rounded. For an app that `must be built`, the build
  can download more than shown, such as an installer of the vendor.
- `fetch` always downloads. The options `offline`, `preDownloadCheck`,
  `confirmDownload` and `minFreeSpaceMb` are only about launches.
- An app fetched without `gcRoot = true` is only there until the next garbage
  collection.
- Launchers from v0.3.0 and older have no manifest and are not seen: `status` then
  says "found no apps".
- Users who may not use the Nix daemon cannot use this command. If the administrator
  runs the [fetch service](selinux.md#the-fetch-service), `deferred-apps-fetch NAME`
  downloads an app for them.

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Something failed: a download, an app that no cache has (`size`), an error found by `doctor`, or a "no" to the question of `clean` |
| 2 | Wrong usage, or `clean` needs `--yes` |
| 3 | No such app |
| 4 | Nix is missing or does not answer |
| 130 | Stopped with Ctrl+C |

## JSON

The output has `"schema": 1`. Fields may be added, but not changed or removed
without a new number. Sizes are in bytes, unknown values are `null`.

- `status`: `apps`, `totalDiskSize` and `problems`. Each app has `name`,
  `displayName`, `mode`, `state` (`downloaded`, `not-downloaded`, `unknown`),
  `update` (`downloading`, `waiting` or `null`; v0.5.0),
  `protected`, `gcRoot`, `diskSize`, `storePaths`, `installable`, `exe`,
  `desktopId`, `cliOnly`, `manifest` and `reason` (why the state is unknown).
- `size`: `apps`, `totalDownloadSize`, `totalUnpackedSize` and `problems`. Each
  app has `name`, `state` (`downloaded`, `download`, `build`, `unavailable`,
  `unknown`), `downloadSize`, `unpackedSize` and `reason`.
- `doctor`: `ok` and `checks`. Each check has `id`, `status` (`ok`, `warning`,
  `error`) and `message`. Messages are for people and can change.

`problems` lists manifests that were skipped, with `file` and `message`.

The totals count shared dependencies once, so they are smaller than the sum.

```bash
# Names of all apps that still have to be downloaded
deferred-apps status --json | jq -r '.apps[] | select(.state == "not-downloaded") | .name'
```

## How it finds apps

Each launcher ships a manifest, `share/deferred-apps/apps.d/<name>.json`. The
command reads this directory in, first match wins:

1. `$XDG_DATA_HOME`, or `~/.local/share`
2. every entry of `$XDG_DATA_DIRS`
3. `/run/current-system/sw`
4. `/etc/profiles/per-user/$USER`
5. `~/.nix-profile` and `~/.local/state/nix/profile`
6. `/nix/var/nix/profiles/default`

Manifests are treated as untrusted: a manifest with an unexpected name, path or
flake reference is skipped and reported by `doctor`, and control characters are
never printed.

The command needs only a minimal Python, about 25 MiB more than NixOS already
has. It uses the Nix in your `PATH`.
