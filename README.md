# Deferred Apps

[![CI](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml/badge.svg)](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

**Nix apps that show up in your launcher right away and download the first time you open them.**

<img src="docs/media/demo.webp" width="880" alt="Screen recording of an Xfce desktop. A terminal shows that the store path of Pinta does not exist. Pinta is started from the application menu, a notification says that it is being downloaded, and its window opens after 13 seconds. Pinta is closed and started again, and the window opens after 3 seconds.">

*Real speed, uncut, recorded in a virtual machine. The first launch of Pinta took 13 seconds including the download, the second one 3 seconds without a download. Only 34 MB had to be downloaded, because the desktop already had most of the libraries; from an empty Nix store it would be about 286 MB. This is the fastest of several runs, a slower connection or machine takes longer. v0.4.0 will also show the size and the progress in the notification. [About the recording](docs/media/README.md#about-the-current-recording)*

A module for NixOS and Home Manager. You list packages; each one gets a launcher entry, an icon and a terminal command, but the package itself stays out of your system until you use it. It suits large apps you open now and then. The first launch has to wait for the download and needs a network connection, so install the apps you use every day the normal way.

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

The deferred rows are what Nix needs to build the launchers: build tools, and the Papirus icon theme, because an app's own icon is inside the package that is not downloaded yet. v0.3.0 needs the theme with all its dependencies, v0.4.0 only its source. The cost is the same for one app as for three, so deferring a single small app saves little.

Measured on 2026-12-23 with that day's nixos-unstable (Blender 5.3.1, OBS Studio 33.0.3, GIMP 3.2.8) on x86_64-linux. Four packages stand in for the desktop; a full one shares more, so the real saving can be smaller. [Method and more numbers](docs/measurements.md).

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
> - **The first launch waits for the whole download.** v0.3.0 only sends one notification, without size or progress, and a terminal shows nothing; v0.4.0 shows both. The notification has low priority. According to their source code, KDE Plasma shows it as a popup by default, but GNOME only puts it in the notification list, so it can look as if nothing happens ([not tested on either](docs/options.md#notifications)).
> - **If your caches do not have the package yet, Nix builds it on your machine instead**, which can take long for a large app.
> - **Spotify, Discord, Steam and VS Code are unfree** and not in the public binary cache. They need extra settings and are built on your machine at first launch: read [Unfree apps](#unfree-apps) first.

### v0.3.0 and v0.4.0

The latest release is v0.3.0, and the examples on this page use it. **v0.4.0 is not released yet.** This page and the reference pages describe both and say so where something needs v0.4.0:

| | v0.3.0 | v0.4.0 (not released yet) |
|---|---|---|
| During a download | one notification | size and progress, in the notification and in a terminal |
| When a launch fails | message in the terminal only, without the reason | notification with the reason, details in the terminal or a log file |
| Whole icon theme in your system | yes, unless `iconTheme.enable = false` | no, unless `iconTheme.enable = true` |
| Files and links open with a deferred app | no | [for some packages, or for the types you list](docs/options.md#desktop-entries) |
| Apps without a launcher entry | no | [`cliPackages`, `cliApps`](#command-line-tools) |
| Download together with the rebuild | no | [`preload`](#apps-that-must-work-offline) |
| Rules for downloads | no | [offline mode, confirmation with the size, your own check, minimum free space](docs/options.md#when-an-app-may-be-downloaded) |
| Build unfree apps after a garbage collection | only if their build recipe is still there | [`keepDrv`](docs/options.md#packages-that-no-cache-has) |
| `gcRoot` after an update | protects the old version | protects the new version |
| See, fetch and clean up apps | no | [`deferred-apps` command](docs/cli.md) |

To try v0.4.0 before its release, use the development branch: `github:WitteShadovv/deferred-apps/development` instead of `github:WitteShadovv/deferred-apps/v0.3.0`. It can change at any time. `flake.lock` keeps the revision you got until you update it.

<details>
<summary>Look at a wrapper without changing your configuration</summary>

This builds one for the small package `hello` and needs the `nix-command` and `flakes` features. It uses the development branch, because `cliOnly` needs v0.4.0.

```bash
nix build --impure -o hello-wrapper --expr '
  let
    f = builtins.getFlake "github:WitteShadovv/deferred-apps/development";
    s = builtins.currentSystem;
  in f.lib.${s}.mkDeferredApp {
    package = f.inputs.nixpkgs.legacyPackages.${s}.hello;
    cliOnly = true;
  }'
grep ^OUT_PATH= hello-wrapper/bin/hello   # the store path it will fetch
hello-wrapper/bin/hello                   # fetches it if missing, prints "Hello, world!"
```

</details>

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

This is a small project with one maintainer. The automated tests check evaluation and the generated files on x86_64 and aarch64. On x86_64, a virtual machine also downloads and launches small test programs. No test launches a real desktop app. The full list is in [Limits](docs/limits.md).

## How it works

<img src="docs/images/flow.svg" width="880" alt="Diagram. 1. Rebuild: installs a small wrapper with launcher entry, icon and terminal command; the app is not downloaded. 2. First launch: Nix downloads or builds the app, then it starts; this needs a network. 3. Later launches: the app starts from the Nix store without a download. After garbage collection or an update, the next launch downloads again.">

1. **Rebuild.** Nix evaluates your packages as usual, but only builds a small wrapper for each: 35 to 42 KB for the three apps above with v0.4.0, 8 to 15 KB with v0.3.0. The wrapper stores the package's exact store path as plain text, so the package does not become a dependency of your system. Evaluation takes as much work as installing the apps normally.
2. **First launch.** The wrapper runs `nix-store -r` on that path, which fetches it from your binary caches. If no cache has it, Nix builds it locally.
3. **Later launches.** The wrapper checks that the path exists and starts the app. This added roughly 10 to 20 ms per launch on a busy machine, with v0.3.0 5 to 10 ms.

The version is the one in your `flake.lock`, and overlays apply, because the wrapper is made from your own package. The app runs with your full user rights, like any installed app; deferring adds no sandbox. On NixOS or Home Manager with [flatnix](https://github.com/WitteShadovv/flatnix), an experimental option [starts deferred apps in its sandbox](docs/flatnix.md).

This describes the `packages` option. The `apps` option takes names instead and [works differently](docs/options.md#packages-or-apps).

## Compared with the alternatives

| | Deferred Apps | [Lazy Apps](https://git.sr.ht/~rycee/lazy-apps) | [comma](https://github.com/nix-community/comma) | `nix run` / `nix shell` | Installing normally |
|---|---|---|---|---|---|
| Launcher entry before the download | yes, generated | yes, if you write one | no | no | no, downloads at rebuild |
| You choose apps beforehand | yes | yes | no, runs any command in its index | no | yes |
| Downloads | at first launch | at first launch | at first use | at first use | at rebuild |
| Version comes from | your package (`packages`) | your package | `<nixpkgs>`, else the registry's `nixpkgs`, or `-F` | the flake you name | your package |
| Programs from one package | one | one | any | any | all |
| File associations | v0.4.0: from the package if known, or if you list them | yes, if you list them | no | no | yes |
| Man pages | no | no | yes, `, man <command>` | yes, inside `nix shell` | yes |
| Works offline right after a rebuild | v0.4.0: apps in `preload` | no | no | no | yes |
| Best for | large desktop apps you rarely open | commands, and launcher entries you write yourself | one-off terminal commands | one-off runs of a known package | apps you rely on |

**Lazy Apps** is older and does the same thing with much less code: a few lines around `nix-store --realise`. It can open files from the file manager, and its notification stays until the download has finished and then says so. Deferred Apps does neither before v0.4.0. The Lazy Apps overlay offers a wrapped version, without launcher entry, of every nixpkgs package that names its main program. Deferred Apps adds a module that takes a list of packages, generates the entries with icons, stops the rebuild when two apps want the same command, builds packages no cache has, and can protect downloads from garbage collection. v0.4.0 also shows the progress and explains failures. The Lazy Apps README calls it experimental, and its author [wrote in May 2025](https://discourse.nixos.org/t/63769) that he will not develop it further, though it got small fixes until December 2025.

**comma** needs no list and is the better tool for trying commands in a terminal. It also remembers the store path of a command until it is garbage collected.

## Configuration

### Home Manager

Import `deferred-apps.homeManagerModules.default`; the options are the same.

<details>
<summary>Standalone Home Manager</summary>

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.3.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    homeConfigurations.myuser = home-manager.lib.homeManagerConfiguration {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      modules = [
        ./home.nix
        deferred-apps.homeManagerModules.default
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [ blender obs-studio gimp ];
            iconTheme.enable = false;
          };
        })
      ];
    };
  };
}
```

Run `home-manager switch`. On distributions other than NixOS, your desktop only shows the entries if its session includes your Nix profile in `XDG_DATA_DIRS`. This is not tested.

</details>

<details>
<summary>Home Manager as a NixOS module</summary>

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.3.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        home-manager.nixosModules.home-manager
        {
          home-manager.users.myuser = { pkgs, ... }: {
            imports = [ deferred-apps.homeManagerModules.default ];
            programs.deferredApps = {
              enable = true;
              packages = with pkgs; [ blender obs-studio gimp ];
              iconTheme.enable = false;
            };
          };
        }
      ];
    };
  };
}
```

Run `sudo nixos-rebuild switch --flake .#myhost`.

</details>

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

With standalone Home Manager, pass `pkgs = import nixpkgs { system = "x86_64-linux"; config.allowUnfree = true; };` instead. With Home Manager as a NixOS module, also set `home-manager.useGlobalPkgs = true;` so that it uses the same setting.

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

## Reference

- [Options](docs/options.md): every option, `packages` or `apps`, per-app settings, file associations, rules for downloads, another nixpkgs, icons, notifications, garbage collection
- [The `deferred-apps` command](docs/cli.md) (v0.4.0): see, fetch and clean up deferred apps
- [Library and flake outputs](docs/library.md): build wrappers without the module
- [Limits](docs/limits.md): everything it does not do, and what to do when a launch fails
- [Measurements](docs/measurements.md): the numbers on this page and how to repeat them

## FAQ

**Does it save disk space?**
Only for apps you do not open, or that you open and later garbage collect. Three unopened apps can save gigabytes. One small app can cost more than it saves: building its wrapper downloads icons and build tools, which then stay until the next garbage collection.

**Can I download an app ahead of time, for example before a trip?**
Yes. With v0.4.0, set `programs.deferredApps.cli.enable = true` and run `deferred-apps fetch blender`, or `deferred-apps fetch --all`. [`preload`](#apps-that-must-work-offline) does it at every rebuild. Without the command, take the store path from the wrapper:

```bash
nix-store -r "$(sed -n 's/^ *OUT_PATH="\(.*\)"$/\1/p' "$(command -v blender)")"
```

The app stays in the store until the next garbage collection. For apps no cache has, [build them instead](docs/limits.md#unfree-and-custom-packages-can-lose-their-build-recipe).

**Why is there no icon, or a generic one?**
Papirus has no icon under the app's name. The build log prints a warning. Set [`extraApps.<name>.icon`](docs/options.md#per-app-settings) to another icon name or to an image file.

**NixOS module or Home Manager module?**
The NixOS module adds the apps for all users, the Home Manager module for one user and without root access. Options and wrappers are the same.

**A clicked entry does nothing. What now?**
It may still be downloading, which is easy to miss, above all with v0.3.0. Otherwise see [When a launch fails](docs/limits.md#when-a-launch-fails).

## Contributing

Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md) and [TESTING.md](TESTING.md). Report security problems as described in [SECURITY.md](SECURITY.md).

Icons come from the [Papirus icon theme](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme) by default.

## License

GNU General Public License, version 3 or any later version ([GPL-3.0-or-later](LICENSE)). This applies to the current code and to v0.4.0. **Releases up to v0.3.0, which the examples above use, are under the GNU Affero General Public License**; see the `LICENSE` file in each tag.

Maintained by [WitteShadovv](https://witteshadovv.dev).
