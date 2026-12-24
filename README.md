<img src="docs/images/icon.svg" width="96" height="96" alt="">

# Deferred Apps

[![CI](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml/badge.svg)](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

**For large Nix apps you rarely open but still want in your menu.**

A module for NixOS and Home Manager. Each package you list gets a menu entry, usually with an icon, and a terminal command. The app itself downloads when you first open it.

Next to a GNOME-like set of packages, installing Blender adds a 709 MB download. Deferred, the rebuild downloads 67 MB with v0.3.0, the latest release, and 32 MB with v0.4.0, which is [not released yet](#v030-and-v040). Updates skip Blender until you open it, but may download the icons and build tools again.

**The first launch waits for the whole download and needs a network.** v0.3.0 shows no progress meanwhile, v0.4.0 does. After an update to the app or a garbage collection, you wait again. Install the apps you use every week the normal way.

<img src="docs/media/demo.webp" width="880" alt="Screen recording of an Xfce desktop on NixOS. Eight apps are added to a list and the system is rebuilt. All eight are in the application menu, and none is downloaded. Pinta is opened from the menu, a notification shows the download size of 38.1 MiB and the progress in percent, and its window opens after 10.4 seconds. Closed and opened again, it takes 2.0 seconds. At the end, only Pinta is downloaded.">

*Recorded in a virtual machine with the code that becomes v0.4.0, and edited: the wait for the rebuild is cut out, and faster parts are labelled. The clock shows real seconds, on a connection limited to 50 Mbit/s. Only 40 MB (38.1 MiB) had to be downloaded, because the desktop already had most of the libraries; from an empty Nix store it would be about 304 MB. v0.3.0 shows neither size nor progress. [How it was made, and all timings](docs/media/README.md)*

What a rebuild downloads, for three apps:

| | With a GNOME-like desktop | From an empty Nix store |
|---|--:|--:|
| Blender, installed normally | 709 MB | 994 MB |
| OBS Studio, installed normally | 292 MB | 549 MB |
| GIMP, installed normally | 107 MB | 306 MB |
| All three, installed normally (they share dependencies) | 1,069 MB | 1,442 MB |
| **All three, deferred** (v0.3.0) | **67 MB** | **226 MB** |
| **All three, deferred** (v0.4.0, [not released yet](#v030-and-v040)) | **32 MB** | **54 MB** |

**The download is postponed, not avoided.** You pay it for each app you open.

The deferred rows are what Nix needs to build the menu entries: build tools and icons. They cost the same for one app as for three, so deferring a single small app saves little.

Measured on 2026-12-23 with that day's nixos-unstable (Blender 5.3.1, OBS Studio 33.0.3, GIMP 3.2.8) on x86_64-linux. Four packages stand in for the desktop; a full one shares more, so you may save less. [Method and more numbers](docs/measurements.md).

## Quick start

You need Linux (x86_64 or aarch64) and a flake-based NixOS configuration. There are also instructions for [Home Manager](#home-manager) and for use [without flakes](#without-flakes).

Already have a flake? Add the four marked parts.

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # 1. The input, pinned to the latest release.
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.3.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  # 2. `deferred-apps` in the arguments.
  outputs = { nixpkgs, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        # 3. The module.
        deferred-apps.nixosModules.default
        # 4. Your apps.
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [ blender obs-studio gimp ];
            # v0.3.0 also installs the whole icon theme unless you turn that off.
            iconTheme.enable = false;
          };
        })
      ];
    };
  };
}
```

If your flake uses `outputs = inputs:` or `outputs = { ... }@inputs:`, skip step 2 and write `inputs.deferred-apps.nixosModules.default` in step 3.

Run `sudo nixos-rebuild switch --flake .#myhost`, then open GIMP from your launcher or type `gimp` in a terminal. It is the smallest of the three: the window opens after a download of 107 to 306 MB.

> [!IMPORTANT]
> - **The first launch waits for the whole download.** v0.3.0 only sends one notification, without size or progress, and a terminal shows nothing; v0.4.0 shows both. According to its source code, GNOME shows no popup for the notification of v0.3.0, only an entry in the notification list, so it can look as if nothing happens. With v0.4.0 it should be a popup ([not tested on GNOME](docs/options.md#notifications)).
> - **If your caches do not have the package yet, Nix builds it on your machine instead**, which can take long for a large app.
> - **Spotify, Discord, Steam and VS Code are unfree** and not in the public binary cache. They need extra settings and are built on your machine at first launch: read [Unfree apps](#unfree-apps) first.

### Start from a template

The templates come with v0.4.0. Until it is released, they are only in the development branch, so the commands name it; after that, leave `/development` out. They pin v0.3.0 like the example above.

```bash
# You have a flake for NixOS or Home Manager: adds one file and prints the changes to make
nix flake init -t github:WitteShadovv/deferred-apps/development

# NixOS without a flake
nix flake init -t github:WitteShadovv/deferred-apps/development#nixos

# Home Manager on its own
nix flake init -t github:WitteShadovv/deferred-apps/development#home-manager
```

Existing files are not overwritten. **The last two follow nixos-unstable: on a stable release, change the inputs first.** The next steps, and how to turn flakes on, are in [templates](templates/README.md). For several machines, unfree apps, one app from unstable or `adb` and `fastboot`, see [examples](examples/README.md).

### v0.3.0 and v0.4.0

The latest release is v0.3.0, and the examples on this page use it. **v0.4.0 is not released yet.** This page and the reference pages describe both and say so where something needs v0.4.0:

| | v0.3.0 | v0.4.0 (not released yet) |
|---|---|---|
| During a download | one notification | size and progress, in the notification and in a terminal |
| When a launch fails | message in the terminal only; for a failed download without the reason | notification with the reason, details in the terminal or a log file |
| Whole icon theme in your system | yes, unless `iconTheme.enable = false` | no, unless `iconTheme.enable = true` |
| Files and links open with a deferred app | no | [for some packages, or for the types you list](docs/options.md#desktop-entries) |
| Apps without a launcher entry | no | [`cliPackages`, `cliApps`](#command-line-tools) |
| Download together with the rebuild | no | [`preload`](#apps-that-must-work-offline) |
| Rules for downloads | no | [offline mode, confirmation with the size, your own check, minimum free space](docs/options.md#when-an-app-may-be-downloaded) |
| Build unfree apps after a garbage collection | only if their build recipe is still there | [`keepDrv`](docs/options.md#packages-that-no-cache-has) |
| `gcRoot` after an update, with `packages` | protects the old version | protects the new version |
| See, fetch and clean up apps | no | [`deferred-apps` command](docs/cli.md) |

To try v0.4.0 before its release, use the development branch: `github:WitteShadovv/deferred-apps/development` instead of `github:WitteShadovv/deferred-apps/v0.3.0`. It can change at any time. `flake.lock` keeps the revision you got until you update it. With v0.3.0, an option that needs v0.4.0 stops the rebuild with "The option ... does not exist".

To look at a launcher script first, [build one for a small package](docs/faq-and-trust.md#what-runs-on-your-machine).

## Is it for you?

**A good fit:**

- You want large, rarely used apps to be findable in the launcher.
- You want rebuilds and updates not to download apps you have not opened.
- You set up several machines from one configuration and use different apps on each.

**Not a good fit, install normally instead:**

- **You use the app every week.** After the first launch it takes the same disk space as an installed one.
- **You need it offline.** An app you have not opened yet will not start without a network. An update or a garbage collection means downloading again. With v0.4.0, [`preload`](#apps-that-must-work-offline) makes exceptions for single apps.
- **You need several programs from one package.** Each package gets one command. `android-tools`, for example, does not give you `adb` unless you [name it yourself](docs/options.md#terminal-commands).
- **You mostly open files from the file manager.** With v0.3.0, "Open with" does not list the app. With v0.4.0 it does for packages such as Firefox and VS Code, but for others, including Blender, OBS Studio and GIMP, you have to [list the file types yourself](docs/options.md#desktop-entries).
- **The app needs system integration.** Man pages, shell completions, D-Bus services, udev rules and systemd units are not installed. Apps with their own NixOS module, such as `programs.steam`, are not replaced by this.
- **You want a rebuild to prove that everything works.** A package that fails to download or build now fails when you open it. With v0.3.0, you see no error message when you start it from a launcher.

To see what deferring would free on your computer, run `nix run github:WitteShadovv/deferred-apps/development#savings`. It changes nothing. Experimental, and not released yet; see [What would I save?](docs/cli.md#what-would-i-save)

This is a small project with one maintainer. The automated tests check evaluation and the generated files on x86_64 and aarch64. On x86_64, a virtual machine also downloads and launches small test programs. No test launches a real desktop app. The full list is in [Limits](docs/limits.md). [FAQ and trust](docs/faq-and-trust.md) says what runs on your machine, what is verified and how to remove everything.

## How it works

<img src="docs/images/flow.svg" width="880" alt="Diagram. 1. Rebuild: installs a small wrapper with launcher entry, icon and terminal command; the app is not downloaded. 2. First launch: Nix downloads or builds the app, then it starts; this needs a network. 3. Later launches: the app starts from the Nix store without a download. After garbage collection or an update, the next launch downloads again.">

1. **Rebuild.** Nix evaluates your packages as usual, but only builds a small wrapper for each: 63 to 70 KB for the three apps above with v0.4.0, 8 to 15 KB with v0.3.0. The wrapper stores the package's exact store path as plain text, so the package does not become a dependency of your system. Evaluation takes as much work as installing the apps normally.
2. **First launch.** The wrapper runs `nix-store -r` on that path, which fetches it from your binary caches. If no cache has it, Nix builds it locally.
3. **Later launches.** The wrapper checks that the path exists and starts the app. This added roughly 10 to 20 ms per launch on a busy machine, with v0.3.0 5 to 10 ms.

The version is the one in your `flake.lock`, and overlays apply, because the wrapper is made from your own package. The app runs with your full user rights, like any installed app; deferring adds no sandbox. On NixOS or Home Manager with [flatnix](https://github.com/WitteShadovv/flatnix), an experimental option of v0.4.0 [starts deferred apps in its sandbox](docs/flatnix.md).

This describes the `packages` option. The `apps` option takes names instead and [works differently](docs/options.md#packages-or-apps).

## Compared with the alternatives

Other tools fit better for some jobs:

- **Normal installation:** apps you use every week, need offline or open files with.
- **[comma](https://github.com/nix-community/comma), `nix run` or `nix shell`:** commands in a terminal, without a list. They give you no menu entry.
- **Flatpak:** a sandbox by default, and app updates independent of your system.
- **[Lazy Apps](https://git.sr.ht/~rycee/lazy-apps):** older, and does the same core job with much less code. You write the menu entries yourself. Its README calls it experimental.

Deferred Apps takes a list of packages from your own nixpkgs and generates the menu entries with icons. It stops the rebuild when two apps want the same command, builds packages that no cache has, and can protect downloads from garbage collection. [Full comparison](docs/comparison.md).

## Configuration

### Home Manager

Import `deferred-apps.homeManagerModules.default` instead of the NixOS module; the options are the same, except those for [restricted users](docs/selinux.md) and [folders](docs/deferred-folders.md), which only NixOS has. Complete flakes: [standalone](docs/home-manager.md#standalone), [as a NixOS module](docs/home-manager.md#as-a-nixos-module).

### Unfree apps

Allow them in nixpkgs, as you would for a normal install. Without this, evaluation stops with an error.

```nix
{ pkgs, ... }:

{
  nixpkgs.config.allowUnfree = true;
  programs.deferredApps = {
    enable = true;
    packages = with pkgs; [ spotify discord ];
    iconTheme.enable = false;
  };
}
```

This works in the NixOS module and in standalone Home Manager. With Home Manager as a NixOS module, put `nixpkgs.config.allowUnfree = true;` and `home-manager.useGlobalPkgs = true;` in the NixOS configuration, not in `home-manager.users.<name>`. Only `programs.deferredApps` goes there.

cache.nixos.org has no builds of Spotify, Discord, Steam or VS Code. Unless you use another cache that does, the first launch downloads the vendor's files and builds the package on your machine. That needs the package's build recipe (its `.drv` file), which **garbage collection may delete and which is missing on a machine that got its system from another one**. The launch then fails. With v0.4.0, `keepDrv = true` [keeps the recipe](docs/options.md#packages-that-no-cache-has). [How to recover](docs/limits.md#unfree-and-custom-packages-can-lose-their-build-recipe).

### Command-line tools

Needs v0.4.0. `cliPackages` creates the terminal command only, without launcher entry or icon:

```nix
programs.deferredApps.cliPackages = with pkgs; [ ripgrep fd jq ];
```

### Apps that must work offline

Needs v0.4.0. `preload` names apps that are downloaded with the rebuild. They stay in your system like installed apps:

```nix
programs.deferredApps = {
  packages = with pkgs; [ blender obs-studio gimp ];
  preload = [ "gimp" ];
};
```

### Keeping downloaded apps

Garbage collection removes downloaded apps by default. If yours runs automatically (`nix.gc.automatic`), expect to download an app again after each run. To keep them:

```nix
programs.deferredApps.gcRoot = true;
```

Nothing removes the protection when you remove an app from your configuration, and v0.3.0 keeps protecting the old version after an update: see [Garbage collection](docs/options.md#garbage-collection).

### Without flakes

These examples pin v0.3.0, so options that [need v0.4.0](#v030-and-v040) do not work in them. The import also downloads the nixpkgs revision from this project's lock file, in addition to your own.

<details>
<summary>NixOS</summary>

<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: nixos -->
```nix
{ pkgs, ... }:

let
  deferred-apps = import (fetchTarball {
    url = "https://github.com/WitteShadovv/deferred-apps/archive/refs/tags/v0.3.0.tar.gz";
    sha256 = "17afqfj95bbpy55vgs20m27p6x0irkyn74l1qka1yc7hwkzc3y3i";
  });
in {
  imports = [ deferred-apps.nixosModules.default ];
  programs.deferredApps = {
    enable = true;
    packages = with pkgs; [ blender obs-studio gimp ];
    iconTheme.enable = false;
  };
}
```
<!-- END MANAGED RELEASE TARBALL EXAMPLE: nixos -->

</details>

<details>
<summary>Home Manager</summary>

<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: home-manager -->
```nix
{ pkgs, ... }:

let
  deferred-apps = import (fetchTarball {
    url = "https://github.com/WitteShadovv/deferred-apps/archive/refs/tags/v0.3.0.tar.gz";
    sha256 = "17afqfj95bbpy55vgs20m27p6x0irkyn74l1qka1yc7hwkzc3y3i";
  });
in {
  imports = [ deferred-apps.homeManagerModules.default ];
  programs.deferredApps = {
    enable = true;
    packages = with pkgs; [ blender obs-studio gimp ];
    iconTheme.enable = false;
  };
}
```
<!-- END MANAGED RELEASE TARBALL EXAMPLE: home-manager -->

</details>

### Experimental in v0.4.0

**Not released yet, and new:** these have been tested in virtual machines and with stand-ins, not in daily use, and can still change. The options are off by default.

- [`updates = "background"`](docs/options.md#updates-in-the-background): after an update, the version you have starts at once and the new one downloads behind it. A notification says so; if it cannot be sent, the launch waits.
- [`keepFor = "60d"`](docs/options.md#keep-apps-as-long-as-you-use-them): garbage collection spares an app until you have not opened it for that long.
- [`openAfterDownload = "ask"`](docs/options.md#a-question-before-the-app-opens): after a long download, a notification with an Open button instead of a window that opens by itself.
- [`confirmDownload = "metered"`](docs/options.md#ask-only-on-a-metered-connection): asks before a download only if NetworkManager calls the connection metered, such as a phone hotspot.
- [`paths`](docs/deferred-folders.md), NixOS only: folders that download themselves when a program reads them, for LaTeX, JDKs or SDKs. Downloads and updates of folders are silent.
- [`deferred-apps rescue`](docs/cli.md#one-app-stops-the-rebuild) builds your system once without the one app that fails. For `savings`, see [Is it for you?](#is-it-for-you)

## Reference

- [Options](docs/options.md): all options except those for flatnix, restricted users and folders, `packages` or `apps`, per-app settings, file associations, rules for downloads, another nixpkgs, icons, notifications, garbage collection
- [Home Manager](docs/home-manager.md): complete flakes
- [The `deferred-apps` command](docs/cli.md) (v0.4.0): see, fetch and clean up deferred apps
- [Library and flake outputs](docs/library.md): build wrappers without the module
- [Limits](docs/limits.md): what it does not do, and what to do when a launch fails
- [Comparison](docs/comparison.md): normal installation, `nix run`, comma, Flatpak, Lazy Apps
- [FAQ and trust](docs/faq-and-trust.md): what runs, what is downloaded and verified, how to remove it
- [Templates](templates/README.md) and [examples](examples/README.md): files to start from
- Experimental, v0.4.0: [flatnix sandbox](docs/flatnix.md), [users who may not use Nix](docs/selinux.md)
- Experimental, v0.4.0: [background updates, `keepFor`, folders that download themselves and more](#experimental-in-v040)
- [Measurements](docs/measurements.md): the numbers on this page and how to repeat them

## FAQ

**Does it save disk space?**
Only for apps you do not open, or that you open and later garbage collect. Three unopened apps can save gigabytes. One small app can cost more than it saves: building its wrapper downloads icons and build tools, which then stay until the next garbage collection.

**Can I download an app ahead of time, for example before a trip?**
Yes. With v0.4.0, set `programs.deferredApps.cli.enable = true` and run `deferred-apps fetch blender`, or `deferred-apps fetch --all`. [`preload`](#apps-that-must-work-offline) does it at every rebuild. Without the command, take the store path from the wrapper. This works with both versions:

```bash
nix-store -r "$(sed -n 's/^ *\(_deferred_\)\{0,1\}OUT_PATH="\(.*\)"$/\2/p' "$(command -v blender)")"
```

The app stays in the store until the next garbage collection. For apps no cache has, [build them instead](docs/limits.md#unfree-and-custom-packages-can-lose-their-build-recipe).

**NixOS module or Home Manager module?**
The NixOS module adds the apps for all users, the Home Manager module for one user and without root access. The wrappers are the same, and so are the options, except those for [restricted users](docs/selinux.md) and [folders](docs/deferred-folders.md).

**A clicked entry does nothing. What now?**
It may still be downloading, which is easy to miss, above all with v0.3.0. Otherwise see [When a launch fails](docs/limits.md#when-a-launch-fails).

## Contributing

Questions and problems: [SUPPORT.md](SUPPORT.md). Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) and [TESTING.md](TESTING.md). Report security problems as described in [SECURITY.md](SECURITY.md).

Icons come from the [Papirus icon theme](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme) by default.

Much of the v0.4.0 code, tests and documentation was written with AI agents. I decide what goes in.

## License

GNU General Public License, version 3 or any later version ([GPL-3.0-or-later](LICENSE)). This applies to the current code and to v0.4.0. **Releases up to v0.3.0, which the examples above use, are under the GNU Affero General Public License**; see the `LICENSE` file in each tag.

Maintained by [WitteShadovv](https://witteshadovv.dev).
