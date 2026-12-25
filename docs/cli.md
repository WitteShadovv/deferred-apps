# The `deferred-apps` command

An optional command that shows which apps are downloaded, fetches them ahead of time and helps to free space.

```console
$ deferred-apps status
NAME     STATE                  ON DISK
hello    downloaded, protected  36.3 MiB
blender  not downloaded         -

1 of 2 apps are downloaded.
Together 36.3 MiB. Sizes include dependencies, which can be shared.
```

## Install

Set `programs.deferredApps.cli.enable = true` in NixOS or Home Manager. To try it first:

```bash
nix run github:WitteShadovv/deferred-apps#deferred-apps -- status
```

## Commands

| Command | What it does | Network |
|---------|--------------|---------|
| `status [NAME...] [--json]` | Shows what is downloaded and how large it is. `list` is the same. | only with `--online` |
| `size [NAME...\|--all] [--json]` | Asks your binary caches for the download size. Downloads no package. | yes |
| `savings [NAME...] [--json]` | Shows what deferring your installed apps would free. | only with `--check-cache` |
| `fetch NAME...\|--all` | Downloads apps now. | yes |
| `fetch --updates [NAME...]` | Downloads updates of the apps you use. | yes |
| `stop NAME...\|--all` | Stops downloads that were started by opening an app. | no |
| `sandbox NAME [on\|off\|ask]` | Shows or changes whether an app runs in the flatnix sandbox. | no |
| `clean NAME...\|--stale\|--all` | Removes GC root links. | no |
| `rescue FLAKE#NAME` | Builds your system without the one app that fails to build. | yes |
| `doctor [--json]` | Looks for problems with Nix, the manifests and the GC roots. | only with `--online` |
| `doctor NAME... [--json]` | Says why an app is not in the menu or did not start from there. | no |

`deferred-apps COMMAND --help` lists all options. Completions for bash, zsh and fish are included.

### What `status` shows

| State | Meaning |
|-------|---------|
| `protected` | A GC root from `gcRoot = true` keeps the app. Garbage collection can remove apps without it. |
| `protected for 43 more days` | The time left with [`keepFor`](options.md#keep-apps-as-long-as-you-use-them) if you don't start the app. |
| `1.0 in use, update to 2.0 is downloading` | The old version starts until the update is there. See [`updates = "background"`](options.md#updates-in-the-background). |
| `1.0 in use, update to 2.0 missing for 3 days, the last download failed` | The next launch tries the download again. |
| `compressed copy ready` or `missing` | The app is in [`keepCompressed`](options.md#compressed-copies). The size does not include the copy. |

[Folders that download themselves](deferred-folders.md) get their own table. They are protected while in use, or always with `pathSettings.gcRoot`. "Update waiting" means that a folder still shows the version from before the update. `status` does not open the folders, so it starts no download.

### Fetch updates of the apps you use

After a rebuild with newer packages the next launch has to download the app again. `deferred-apps fetch --updates` does that ahead of time. It skips apps that have no older version on your computer.

It finds apps with `gcRoot = true`, `keepFor` or `updates = "background"`. Name other apps without `--updates`. Fetching an update does not extend the time of `keepFor`.

`fetch` never asks first, even on a metered connection. It also ignores `minFreeSpaceMb`.

### An app is missing in the menu, or does not start

Give `doctor` the name of the app:

```console
$ deferred-apps doctor blender
error    menu: blender: the desktop hides the menu entry /home/alice/.local/share/applications/blender.desktop: it has NoDisplay=true
warning  last-start: blender: the last start from the menu failed on 2026-03-01 18:20: the disk was full. Details: /home/alice/.local/state/deferred-apps/log/blender.log
```

- `menu` checks if the desktop looks in the right directory and if another entry replaces or hides this one.
- `last-start` reads how the last start without a terminal ended. It comes from the [log of the launcher](limits.md#when-a-launch-fails).
- `session` appears if no desktop session was found. Run the command in a terminal on the desktop then.

If `doctor` finds nothing, log out and in again so that the desktop reads its menu again. `doctor` cannot see an app that started and then crashed. Launchers in [flatnix's recipe mode](flatnix.md) write no log.

`deferred-apps doctor --online` finds apps that are in no cache and cannot be built.

### What would I save?

`savings` looks at the apps you have installed now. It needs neither the module nor root and changes nothing. The numbers here are made up:

```console
$ nix run github:WitteShadovv/deferred-apps#savings
NAME        WOULD FREE  ADVICE
blender     1.1 GiB     defer if you rarely open it
obs-studio  350.0 MiB   defer if you rarely open it
spotify     330.0 MiB   keep, unfree, no binary cache has it

20 other app(s) would free less than 100 MiB each, see: --all
Deferring 2 large apps frees 1.5 GiB together, which includes libraries that only they share.
```

It then prints the configuration for the large apps. `--min-size` changes the limit of 100 MiB.

- The size only counts what nothing else on your system needs. Shared libraries are freed when all apps that use them are deferred, so the total can be more than the sum.
- The space is free after you rebuild, delete old generations and run `nix-collect-garbage`. With `auto-optimise-store` it can be less.
- `keep` means that the app is small, needed by something else, installs services or device rules, or is in no binary cache.
- `--check-cache` asks your binary caches if they have the apps. They see the hashes of the store paths. Without it `savings` uses Nix's own record of where a package came from.
- `# check this name` marks names that were not found in the `nixpkgs` of your flake registry.
- To defer an app from a module such as `programs.firefox`, turn off that module.

### Stop a download

```console
$ deferred-apps stop blender
blender: stopped
```

This is the same as the Stop button that [a second click](options.md#a-second-click-and-stopping-a-download) shows. The app does not open. It also stops an update that downloads [in the background](options.md#updates-in-the-background) until the next start.

It only stops launchers of your own user. It does not reach `deferred-apps fetch`, the [fetch service](selinux.md#the-fetch-service), [folders](deferred-folders.md) or [flatnix's recipe mode](flatnix.md). Press Ctrl+C to stop `fetch`.

### Run an app with or without the sandbox

This is for apps with [`flatnix.ask`](flatnix.md#ask-at-the-first-launch). It shows or changes your answer:

```console
$ deferred-apps sandbox gimp
gimp: runs without a sandbox
$ deferred-apps sandbox gimp on
gimp: runs in the sandbox
```

`off` runs the app without the sandbox and `ask` removes the answer. The change applies from the next launch on. For an app without the question, the command prints an error.

### Free space

`clean` removes links in `~/.local/share/deferred-apps/gcroots`. It lists them and asks first. Without a terminal you need `--yes`. It does not delete packages or compressed copies. Run `nix-collect-garbage` afterwards to free the space.

`--stale` picks links that have no use any more:

- the package is gone
- the app is not installed or is another version
- neither `gcRoot` nor `keepFor` is set

It keeps an older version that still starts while its update is missing.

### One app stops the rebuild

A rebuild fails if a single app cannot be built or downloaded. `rescue` builds the same NixOS or Home Manager configuration with a launcher in place of that app:

```console
$ deferred-apps rescue .#myhost
...
Failed: acme-src
  Reason: builder failed with exit code 1.
  > curl: (22) The requested URL returned error: 503

Only the app acme needs it, installed for: the system.
...
Build with a launcher instead of acme? [y/N] y
...
Nothing is active yet. To switch to it, run:

  sudo nix-env -p /nix/var/nix/profiles/system --set /nix/store/...-nixos-system-myhost \
    && sudo /nix/store/...-nixos-system-myhost/bin/switch-to-configuration switch
```

It changes no file and does not switch. The next normal rebuild tries the real package again. The launcher cannot start the app either until the problem is solved.

You don't need the module for this. The name is a host in `nixosConfigurations` or a user in `homeConfigurations`, such as `.#alice@laptop`. Without a name it is the host name. Add `--impure` if your rebuild needs it and `--yes` to skip the question.

`rescue` explains the problem and stops if a launcher would not help:

- more than one app failed, or several packages need what failed
- a service or another part of the system needs it
- the package has no known program
- Nix refuses the package because it is broken, insecure or unfree

### Limits

- Apps from the `apps` option are looked up in their flake. If that needs the network, `status` says `unknown` until you add `--online`.
- Nix rounds download sizes. An app that `must be built` can download more than shown.
- Without `gcRoot = true` or `keepFor`, a fetched app stays until the next garbage collection.
- The command needs access to the Nix daemon. Other users can use `deferred-apps-fetch NAME` if the administrator runs the [fetch service](selinux.md#the-fetch-service).

## Exit codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Something failed, `doctor` found an error, or you answered no |
| 2 | Wrong usage, or `--yes` is needed |
| 3 | No such app |
| 4 | Nix is missing or does not answer |
| 130 | Stopped with Ctrl+C |

## JSON

The output has `"schema": 1`. New fields can appear under the same number. Sizes are in bytes, times are in seconds since 1970 and unknown values are `null`.

`status` prints `apps`, `folders`, `totalDiskSize` and `problems`.

| Field of an app | Value |
|---|---|
| `name`, `displayName`, `exe`, `desktopId`, `cliOnly`, `gcRoot`, `manifest` | from the launcher |
| `mode` | `package` or `pname` |
| `state` | `downloaded`, `not-downloaded` or `unknown` |
| `reason` | why the state is unknown |
| `update` | `null`, or `state` (`downloading`, `waiting`), `usedVersion`, `version`, `missingSince` and `failure` |
| `protected`, `protectedUntil` | `protectedUntil` is only set with `keepFor` |
| `compressedCopy` | `ready`, `missing` or `null` |
| `diskSize`, `storePaths` | with dependencies in the size |
| `installable` | what Nix looks up, for apps given by name |

A folder has `name`, `path`, `state`, `download` (`downloading`, `failed` or `null`), `update` (`waiting` or `null`), `protected`, `diskSize` and `storePath`.

`size` prints `apps`, `totalDownloadSize`, `totalUnpackedSize` and `problems`. An app has `name`, `state` (`downloaded`, `download`, `build`, `unavailable`, `unknown`), `downloadSize`, `unpackedSize` and `reason`.

`savings` prints `apps`, `chosen`, `chosenFreedSize`, `allFreedSize`, `installedSize`, `deferredApps`, `worthIt` and `config`. An app has `name`, `storePath`, `desktopIds`, `profiles`, `freedSize`, `verdict` (`defer`, `small`, `needed`, `not-cached`, `integration`), `reason`, `neededBy`, `source` (`cache`, `local`, `unknown`), `attr` and `unfree`.

`doctor` prints `ok` and `checks`. A check has `id`, `status` (`ok`, `warning`, `error`) and `message`. With names, `menu` and `last-start` also have `app` and `code`, one word such as `hidden` or `disk-full`. Messages and the list of codes can change.

`problems` lists manifests that were skipped, with `file` and `message`. Totals count shared dependencies once.

```bash
# Names of all apps that still have to be downloaded
deferred-apps status --json | jq -r '.apps[] | select(.state == "not-downloaded") | .name'
```

## How it finds apps

Each launcher has a manifest in `share/deferred-apps/apps.d/<name>.json`. The command reads this directory in these places, and the first match wins:

1. `$XDG_DATA_HOME`, or `~/.local/share`
2. every entry of `$XDG_DATA_DIRS`
3. `/run/current-system/sw`
4. `/etc/profiles/per-user/$USER`
5. `~/.nix-profile` and `~/.local/state/nix/profile`
6. `/nix/var/nix/profiles/default`

Manifests are not trusted. One with an unexpected name, path or flake reference is skipped, and `doctor` reports it.

The command adds a minimal Python of about 25 MiB to your system. It uses the Nix in your `PATH`.
