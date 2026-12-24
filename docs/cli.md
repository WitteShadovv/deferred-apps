# The `deferred-apps` command

An optional command that shows which deferred apps are downloaded, downloads them
ahead of time, and helps to free space again. It needs v0.4.0.

```console
$ deferred-apps status
NAME     STATE                  ON DISK
hello    downloaded, protected  36.3 MiB
blender  not downloaded         -

1 of 2 apps are downloaded.
Together 36.3 MiB. Sizes include dependencies, which can be shared.
```

"Protected" means that a GC root made by Deferred Apps (`gcRoot = true`) keeps the
package. Everything else is removed by the next garbage collection, unless something
else on your system uses it.

The experimental options add these states:

| State | Meaning |
|-------|---------|
| `downloaded, protected for 43 more days` | [`keepFor`](options.md#keep-apps-as-long-as-you-use-them): the time that is left if you do not start the app |
| `1.0 in use, update to 2.0 is downloading` | [`updates = "background"`](options.md#updates-in-the-background): the version you used last is still there, and starts until the update is |
| `1.0 in use, update to 2.0 missing for 3 days, the last download failed` | The same, but nothing is downloading it now. The next launch tries again. |

Apps in [`keepCompressed`](options.md#compressed-copies) also show `compressed copy
ready` or `compressed copy missing`. The size in the table is that of the unpacked
app, without the copy.

[Folders that download themselves](deferred-folders.md) (v0.4.0, NixOS) have a table
of their own, unless you give names of apps:

```console
FOLDER             STATE                                     ON DISK
/deferred/jdk      downloaded, protected                     612.3 MiB
/deferred/texlive  downloading                               -
/deferred/voices   not downloaded, the last download failed  -
```

A folder is protected while it is in use, or always with `pathSettings.gcRoot`. With
"update waiting", it is in use and still shows the version from before the update.
`status` does not touch the folders, so it starts no download and does not hang.

## Install

Set `programs.deferredApps.cli.enable = true`, in NixOS or Home Manager. To try it
without changing your configuration:

```console
$ nix run github:WitteShadovv/deferred-apps#deferred-apps -- status
```

## Commands

| Command | What it does | Network |
|---------|--------------|---------|
| `status [NAME...] [--json]` | Downloaded or not, protected or not, updates, size on disk. `list` is the same. | no, unless `--online` |
| `size [NAME...\|--all] [--json]` | Download size, asked from your binary caches. Downloads no package. | yes |
| `savings [NAME...] [--json]` | What deferring your installed apps would free. Needs v0.4.0. | no, unless `--check-cache` |
| `fetch NAME...\|--all` | Downloads apps now, for example before a trip. Creates the GC root of apps with `gcRoot = true` or `keepFor`. | yes |
| `fetch --updates [NAME...]` | [Downloads updates](#updates-of-the-apps-you-use) of the apps that you use. Not released yet. | yes |
| `stop NAME...\|--all` | Stops downloads that were started by opening an app. Needs v0.4.0. | no |
| `clean NAME...\|--stale\|--all` | Removes GC root links. Does not touch compressed copies. | no |
| `rescue FLAKE#NAME` | Builds your system without the one app that fails to build. Needs v0.4.0. | yes |
| `doctor [--json]` | Looks for problems with Nix, the manifests and the GC roots. After v0.4.0, `--online` also finds apps that are in no cache and cannot be built. | no, unless `--online` |
| `doctor NAME... [--json]` | Says why an app is not in the menu, and why its last start from the menu failed. Needs v0.4.0. | no |

`deferred-apps COMMAND --help` lists all options. Completions for bash, zsh and
fish are included.

### Updates of the apps you use

Not released yet. After a rebuild with newer packages, the next launch of an app has to
download it again. `deferred-apps fetch --updates` does that ahead of time, but only for
apps of which an older version is still on your computer. Apps that you never opened are
left alone.

It knows an older version from the GC root of the app, so from `gcRoot = true` or `keepFor`,
or from its launcher with `updates = "background"`. Other apps are not found; name them
without `--updates`. The time of `keepFor` goes on: an app that you no longer start still
goes away. Like every `fetch`, it does not ask first, also not on a metered connection.

### An app is missing in the menu, or does not start

Experimental. Needs v0.4.0. With the name of an app, `doctor` explains what happened
to it. It only reads. This is an example:

```console
$ deferred-apps doctor blender
error    menu: blender: the desktop hides the menu entry /home/alice/.local/share/applications/blender.desktop: it has NoDisplay=true
warning  last-start: blender: the last start from the menu failed on 2026-03-01 18:20: the disk was full. Details: /home/alice/.local/state/deferred-apps/log/blender.log
```

- **`menu`:** does the desktop look in the directory with the menu entry
  (`XDG_DATA_HOME`, `XDG_DATA_DIRS`)? Does another entry with the same name come
  first, such as your own copy or a normal install of the app? Does the entry hide
  itself (`NoDisplay`, `Hidden`, `TryExec`, `OnlyShowIn`, `NotShowIn`), or is its
  program gone?
- **`last-start`:** how the last start without a terminal ended, from the
  [log of the launcher](limits.md#when-a-launch-fails). A start that works later, also
  in a terminal, replaces a failure.
- **`session`:** the search path of the desktop comes from
  `systemctl --user show-environment`, or from the shell if the desktop does not pass
  it on. Over SSH, on a console without a desktop and in `nix develop`, the shell can
  have another path. Problems with the menu are then only warnings.

It reads files and does not ask the desktop. So it cannot see a menu that has not
noticed a change yet (log out and in again), or an app that you hid in the settings
of the desktop. It does not know about an app that started and then crashed. Launchers
with a [flatnix sandbox](flatnix.md) write no log, so it cannot say why they failed.

### What would I save?

Experimental. Needs v0.4.0. `savings` answers this for your own computer, before
you use Deferred Apps. It does not need the module, root or a configuration. The
output looks like this, with made-up numbers:

```console
$ nix run github:WitteShadovv/deferred-apps#savings
NAME        WOULD FREE  ADVICE
blender     1.1 GiB     defer if you rarely open it
obs-studio  350.0 MiB   defer if you rarely open it
spotify     330.0 MiB   keep, unfree, no binary cache has it

20 other app(s) would free less than 100 MiB each, see: --all
Deferring 2 large apps frees 1.5 GiB together, which includes libraries that only they share.
```

It looks at the running system and your own profiles, and only reads. It does not
know how often you open an app and does not try to find out. After the table comes
the configuration for the large apps, to copy. For other apps, give their names:
`savings blender gimp`. If it is not worth it, it says so.

- **What counts:** an app frees only what nothing else in the system or your
  profiles needs. Libraries that several apps share are freed when all of them are
  deferred, so the total can be more than the sum.
- **When the space is free:** after a rebuild, once old generations are deleted and
  `nix-collect-garbage` has run. A `result` link or a development shell can still
  keep something. With `auto-optimise-store`, it can be less than shown.
- **Advice:** `keep` stands for apps that are smaller than `--min-size` (100 MiB),
  that something else needs, that install services or device rules, or that no
  binary cache has, such as unfree ones. Those would be built on your computer at
  the first launch.
- **`--check-cache`:** without it, Nix's own record of where a package came from
  decides. With it, your configured binary caches are asked, and they see the
  hashes of the store paths, as they do when Nix installs something. Nothing else
  leaves your computer.
- **Names:** the names in the configuration are looked up in the `nixpkgs` of your
  flake registry, without a network. `# check this name` marks those that were not
  found there.
- **Apps from a module** such as `programs.firefox`: turn that module off, too.
- The first `nix run` downloads this flake's nixpkgs and a small Python.

### Stop a download

`stop` ends the download of an app that you have opened, like the Stop button that
[a second click](options.md#a-second-click-and-stopping-a-download) shows:

```console
$ deferred-apps stop blender
blender: stopped
```

The app does not open, and starts that were waiting for this download end too. An
update that downloads [in the background](options.md#updates-in-the-background) is
stopped as well, and the next start of the app tries it again. If nothing is
downloading, `stop` says so and succeeds. `--all` stops all of these downloads.

It only stops launchers of your own user, and only while they download. It does not
stop `deferred-apps fetch` (press Ctrl+C there), the
[fetch service](selinux.md#the-fetch-service),
[folders](deferred-folders.md) or apps in [flatnix's recipe mode](flatnix.md).
If a launcher was killed, its download can go on without it. `stop` says so, but does
not end that download.

### Free space

`clean` removes only links in `~/.local/share/deferred-apps/gcroots` (or below
`$XDG_DATA_HOME`). It shows them first and asks. Without a terminal it changes
nothing unless you add `--yes`. It never deletes a package and never starts a
garbage collection. To free the space, run `nix-collect-garbage` afterwards.

`--stale` picks links that have no use any more: the package is gone, the app is
not installed, it is another version than the installed one, or neither `gcRoot` nor
`keepFor` is set. An older version that still starts because its update is missing is
not one of them.
If a manifest cannot be read, links of unknown apps are kept.

### One app stops the rebuild

Experimental. Needs v0.4.0. A rebuild fails as a whole when a single app cannot be
built or downloaded, for example because the server of its vendor is down.
`rescue` builds the same NixOS or Home Manager configuration once with a launcher
in place of that app:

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

- It first builds everything else, as your rebuild would, to find what fails.
- It changes no file and does not switch. Without a terminal it stops at the
  question, unless you add `--yes`.
- It is for this one build. The next normal rebuild tries the real package again.
- The launcher gets the app when you open it. As long as the problem lasts, that
  fails, too.
- Your configuration does not need the deferred-apps module. If it has the module,
  the launcher follows its settings. Otherwise it has the default settings, and an
  icon only if your icon theme has one.
- The name can be a host in `nixosConfigurations` or a user in
  `homeConfigurations`, such as `.#alice` or `.#alice@laptop`. Without a name, it is
  the host name. Add `--impure` if your rebuild needs it.

It explains the problem and stops when a launcher would not help, or when the
configuration changed during the first build. A launcher does not help when several
installed packages need what failed, more than one app failed, a service or
another part of the system needs it as well, the package has no known program, or
Nix refuses the package because it is marked as broken, insecure or unfree.

### Limits

- Apps from the `apps` option are looked up in their flake. Without a network,
  that only works if Nix has the flake cached; the state is `unknown` otherwise.
  For an unlocked flake such as `nixpkgs`, the answer can change when Nix
  refreshes it.
- Nix reports download sizes rounded. For an app that `must be built`, the build
  can download more than shown, such as an installer of the vendor.
- `fetch` unpacks the compressed copy of an app in `keepCompressed` if it is ready, and
  downloads otherwise. The options `confirmDownload` and `minFreeSpaceMb` are only about
  launches.
- An app fetched without `gcRoot = true` or `keepFor` is only there until the next garbage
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
| 1 | Something failed: a download, an app that no cache has (`size`), an error found by `doctor`, a "no" to the question of `clean` or `rescue`, or a build that `rescue` cannot help with |
| 2 | Wrong usage, such as `doctor NAME --online`, or `clean` or `rescue` needs `--yes` |
| 3 | No such app |
| 4 | Nix is missing or does not answer |
| 130 | Stopped with Ctrl+C |

## JSON

The output has `"schema": 1`. Fields may be added, but not changed or removed
without a new number. Sizes are in bytes, unknown values are `null`.

- `status`: `apps`, `folders` (v0.4.0), `totalDiskSize` and `problems`. Each app has `name`,
  `displayName`, `mode`, `state` (`downloaded`, `not-downloaded`, `unknown`),
  `update` (v0.4.0; `null`, or `state` (`downloading`, `waiting`), `usedVersion`,
  `version`, `missingSince` in seconds since 1970, and `failure`, the reason if the
  last download failed),
  `protected`, `protectedUntil` (with `keepFor`, in seconds since 1970; v0.4.0),
  `gcRoot`, `compressedCopy` (`ready`, `missing`, or `null` without `keepCompressed`;
  v0.4.0), `diskSize`, `storePaths`, `installable`, `exe`,
  `desktopId`, `cliOnly`, `manifest` and `reason` (why the state is unknown).
  Each folder has `name`, `path`, `state` (`downloaded`, `not-downloaded`),
  `download` (`downloading`, `failed` or `null`), `update` (`waiting` or `null`),
  `protected`, `diskSize` and `storePath`.
- `size`: `apps`, `totalDownloadSize`, `totalUnpackedSize` and `problems`. Each
  app has `name`, `state` (`downloaded`, `download`, `build`, `unavailable`,
  `unknown`), `downloadSize`, `unpackedSize` and `reason`.
- `savings`: `apps`, `chosen` (the names it suggests, or the ones you gave),
  `chosenFreedSize`, `allFreedSize`, `installedSize`, `deferredApps` (how many
  launchers are installed), `worthIt` and `config`. Each app has `name`,
  `storePath`, `desktopIds`, `profiles` (`system`, `user`), `freedSize`, `verdict`
  (`defer`, `small`, `needed`, `not-cached`, `integration`), `reason`, `neededBy`,
  `source` (`cache`, `local`, `unknown`), `attr` and `unfree`.
- `doctor`: `ok` and `checks`. Each check has `id`, `status` (`ok`, `warning`,
  `error`) and `message`. Messages are for people and can change. With names (v0.4.0),
  the checks `menu` and `last-start` also have `app` and `code`, one fixed word for the
  result such as `not-searched`, `hidden` or `disk-full`, or `null`. New words can be
  added.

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
