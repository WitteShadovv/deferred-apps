# Library and flake outputs

You can build wrappers without the module, for example to put them in a package list of your own.

This page describes v0.4.0, which is [not released yet](../README.md#v030-and-v040). Parts that v0.3.0 does not have are marked.

## Flake outputs

| Output | Description |
|--------|-------------|
| `nixosModules.default` | NixOS module for `programs.deferredApps` |
| `homeManagerModules.default` | Home Manager module for `programs.deferredApps` |
| `overlays.default` | Adds the library as `pkgs.deferredApps`, and the command as `pkgs.deferred-apps` (v0.4.0) |
| `packages.<system>.deferred-apps` | The [`deferred-apps` command](cli.md) (v0.4.0) |
| `apps.<system>.savings` | [What deferring your installed apps would free](cli.md#what-would-i-save), for `nix run` (v0.4.0) |
| `lib.<system>` | The library for `x86_64-linux` or `aarch64-linux` |

## Example

With `deferred-apps` passed to your modules (for example `specialArgs = { inherit deferred-apps; };`):

```nix
{ pkgs, deferred-apps, ... }:

{
  nixpkgs.overlays = [ deferred-apps.overlays.default ];

  environment.systemPackages =
    pkgs.deferredApps.mkDeferredPackages [ pkgs.blender pkgs.gimp ]
    ++ [ pkgs.libnotify ];  # for the download notification
}
```

By package name, which has the [drawbacks of `apps`](options.md#packages-or-apps):

```nix
environment.systemPackages =
  pkgs.deferredApps.mkDeferredApps [ "hello" "cowsay" ];
```

The library does not add `libnotify`. Without `notify-send` the wrappers work but show no notification.

## Functions

| Function | Description |
|----------|-------------|
| `mkDeferredApp { package = ...; }` | One app from a package |
| `mkDeferredApp { pname = "..."; }` | One app by package name |
| `mkDeferredPackages [ pkg1 pkg2 ]` | Several apps from packages |
| `mkDeferredApps [ "pkg1" "pkg2" ]` | Several apps by name |
| `mkDeferredAppsFrom flakeRef [ "pkg1" ]` | Several apps by name from another flake |
| `mkDeferredAppsAdvanced [ { ... } ]` | Several apps, each with the arguments of `mkDeferredApp` |
| `detectTerminalCollisions [ ... ]` | Error text if two apps would create the same command, otherwise `null` |
| `detectCollisions [ ... ]` | The same for commands, app names and `.desktop` files (v0.4.0) |

The functions that take a list stop evaluation when two apps would create the same command, with v0.4.0 also for the same name or `.desktop` file.

`mkDeferredApp` takes exactly one of `package` or `pname`, and optionally the settings from [`extraApps`](options.md#all-options): `exe`, `desktopName`, `description`, `icon`, `categories`, `flakeRef`, `createTerminalCommand`, `allowUnfree` and `gcRoot`. With v0.4.0 also `cliOnly`, `mimeTypes`, `keywords`, `actions`, `startupWMClass`, `desktopId`, `keepDrv`, `offline`, `confirmDownload`, `preDownloadCheck`, `minFreeSpaceMb`, `showNotification`, `notificationTitle`, `notificationBody` and `notificationDetail`. With v0.4.0 also the experimental `keepFor`, `updates`, `updatesMaxAge`, `openAfterDownload` and `openAfterDownloadThreshold`; only the modules install the timer that ends the protection of `keepFor`. There are no global settings here, so each has the default of the global option. `pnameOverride` gives a wrapper made from a package another name.

With v0.4.0, a wrapper has the attribute `deferred` with what is known about the app, such as `name`, `mode`, `outPath`, `exe` and `desktopId`. The same data is installed as a [manifest](cli.md#how-it-finds-apps), `share/deferred-apps/apps.d/<name>.json`, for other programs. The modules offer their wrappers as [`launchers.<name>`](options.md#use-an-app-elsewhere-in-the-configuration).
