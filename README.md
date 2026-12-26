<img src="docs/images/icon.svg" width="96" height="96" alt="">

# Deferred Apps

[![CI](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml/badge.svg)](https://github.com/WitteShadovv/deferred-apps/actions/workflows/ci.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](LICENSE)

Put Nix apps in your menu and download them when you first open them.

This is a module for NixOS and Home Manager. Every package you list gets a menu entry with an icon and a terminal command. The package itself stays out of your system until you open the app. After that it starts like any other app.

It works best for large apps like Blender that you only need now and then.

<img src="docs/media/demo.webp" width="880" alt="Screen recording of an Xfce desktop on NixOS. Eight apps are added to a list and the system is rebuilt. All eight are in the application menu, and none is downloaded. Pinta is opened from the menu, a notification shows the download size of 38.1 MiB and the progress in percent, and its window opens after 10.4 seconds. Closed and opened again, it takes 2.0 seconds. At the end, only Pinta is downloaded.">

The first launch in the video downloads 40 MB on a 50 Mbit/s connection. [How it was recorded](docs/media/README.md).

## How much does it save?

Download size of a rebuild on a system that already has a GNOME-like desktop:

| | Installed | Deferred |
|---|--:|--:|
| Blender | 709 MB | 32 MB |
| Blender, OBS Studio and GIMP | 1,069 MB | 32 MB |

The 32 MB are icons and build tools. They are the same for one app or many. When you open an app you download it once. Updates only download the apps you use.

To see what you would save on your own system:

```bash
nix run github:WitteShadovv/deferred-apps#savings
```

More numbers are in [Measurements](docs/measurements.md).

## Install

Add the input and the module to your flake:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.7.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        deferred-apps.nixosModules.default
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [ blender obs-studio gimp ];
          };
        })
      ];
    };
  };
}
```

Rebuild and open GIMP from your menu.

You can also start from a template:

```bash
nix flake init -t github:WitteShadovv/deferred-apps               # add it to a flake you have
nix flake init -t github:WitteShadovv/deferred-apps#nixos         # new flake for NixOS
nix flake init -t github:WitteShadovv/deferred-apps#home-manager  # new flake for Home Manager
```

The [template guide](templates/README.md) has the next steps. There are more setups in [examples](examples/README.md).

### Home Manager

Use `deferred-apps.homeManagerModules.default`. The options are the same. See [Home Manager](docs/home-manager.md) for complete flakes.

### Without flakes

<details>
<summary>NixOS</summary>

<!-- BEGIN MANAGED RELEASE TARBALL EXAMPLE: nixos -->
```nix
{ pkgs, ... }:

let
  deferred-apps = import (fetchTarball {
    url = "https://github.com/WitteShadovv/deferred-apps/releases/download/v0.6.2/deferred-apps-v0.6.2.tar.gz";
    sha256 = "1gsc9hsrnfp8cszwn4jrc4y3mkvcr2gvj7qmvinygyq83g22g8h1";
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
    url = "https://github.com/WitteShadovv/deferred-apps/releases/download/v0.6.2/deferred-apps-v0.6.2.tar.gz";
    sha256 = "1gsc9hsrnfp8cszwn4jrc4y3mkvcr2gvj7qmvinygyq83g22g8h1";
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

## Usage

### Unfree apps

Allow them in nixpkgs like you would for a normal install:

```nix
nixpkgs.config.allowUnfree = true;
programs.deferredApps.packages = with pkgs; [ spotify discord ];
```

The public cache has no unfree apps. Nix fetches the files from the vendor and builds the package on your machine at the first launch.

### Command-line tools

These get a command but no menu entry:

```nix
programs.deferredApps.cliPackages = with pkgs; [ ripgrep fd jq ];
```

### Keep downloaded apps

Garbage collection removes apps you downloaded. To keep them:

```nix
programs.deferredApps.gcRoot = true;      # keep all of them
# or
programs.deferredApps.keepFor = "60d";    # keep the ones you opened in the last 60 days
```

### Search for new apps

```nix
programs.deferredApps.search.enable = true;
```

Log out and in after the rebuild. Then type what you need into the search of GNOME, KRunner or Noctalia, for example `video editor`. Pick an app, and it downloads and starts without a rebuild. On other desktops open "Get Apps" from the menu. The list has about 270 apps.

It can also suggest apps for files that no app on your computer opens. See [App search](search/README.md).

### The `deferred-apps` command

```nix
programs.deferredApps.cli.enable = true;
```

```bash
deferred-apps status            # what is downloaded
deferred-apps fetch blender     # download it now, for example before a trip
deferred-apps fetch --updates   # download updates of the apps you use
deferred-apps doctor            # look for problems
```

See [the command](docs/cli.md) for the rest.

### More options

- [Ask before a download](docs/options.md#when-an-app-may-be-downloaded) or only on a metered connection
- [Start the old version while an update downloads](docs/options.md#updates-in-the-background)
- [Set the name, icon, command or file types of an app](docs/options.md#all-options)
- [Keep compressed copies for offline use](docs/options.md#compressed-copies)
- [Folders that download themselves](docs/deferred-folders.md), for example for TeX Live
- [Start apps in the flatnix sandbox](docs/flatnix.md)
- [Let users without Nix access download apps](docs/selinux.md)

All of them are in [Options](docs/options.md).

## How it works

<img src="docs/images/flow.svg" width="880" alt="Diagram. 1. Rebuild: installs a small wrapper with launcher entry, icon and terminal command. 2. First launch: Nix downloads or builds the app, then it starts. 3. Later launches: the app starts from the Nix store.">

The module builds a small launcher script for each package. The script contains the store path of the package as plain text, so Nix does not pull the package into your system.

When you open the app the script runs `nix-store -r` on that path and then starts the app. A notification shows the progress. Click the app again during the download to get a button that stops it. If the app is already there it starts right away and the script adds about 5 ms.

You always get the version from your `flake.lock` with your overlays applied.

## When to install normally

Install an app the normal way if you use it every day or need it offline right after an update. Also do that for apps that need udev rules, D-Bus services or their own NixOS module like `programs.steam`.

[Limits](docs/limits.md) has the details. [Comparison](docs/comparison.md) looks at comma, `nix run`, Flatpak and Lazy Apps.

## FAQ

**Does it save disk space?**
Yes, for apps you don't open. An app you opened takes its normal space until it is garbage collected.

**Can I use it offline?**
Yes, once the app is downloaded. Use `deferred-apps fetch` to download it ahead of time.

**I clicked an app and nothing happened.**
It is probably still downloading. Run its command in a terminal to see the progress. If it fails see [When a launch fails](docs/limits.md#when-a-launch-fails).

**What does it run on my machine?**
A bash script that you can read. [FAQ and trust](docs/faq-and-trust.md) explains what it does and how to remove it.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and [TESTING.md](TESTING.md). For questions see [SUPPORT.md](SUPPORT.md). Please report security problems as described in [SECURITY.md](SECURITY.md).

I use AI tools to help with development.

The icons come from the [Papirus icon theme](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme).

## License

[GPL-3.0-or-later](LICENSE). Releases up to v0.3.0 are under the AGPL.
