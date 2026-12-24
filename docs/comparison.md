# Deferred Apps and the alternatives

| What you want | Use |
|---|---|
| An app you use every week, need offline or open files with | [Normal installation](#normal-installation) |
| One command, once, in a terminal | [comma](#comma), or [`nix run` and `nix shell`](#nix-run-and-nix-shell) |
| A sandbox, or app updates that do not wait for your system | [Flatpak](#flatpak) |
| One or two on-demand apps, set up by hand | [Lazy Apps](#lazy-apps), or [a few lines of Nix](#a-few-lines-of-nix) |
| A list of large apps you rarely open, all in your menu | Deferred Apps |

You can mix them. A common setup is to install daily apps normally and defer the large ones you rarely open.

## Overview

| | Deferred Apps | Normal installation | `nix run`, `nix shell` | comma | Flatpak | Lazy Apps |
|---|---|---|---|---|---|---|
| App is downloaded | at first launch | at rebuild | at first use | at first use | when you install it | at first launch |
| Menu entry before the download | yes, generated | no | no | no | no | yes, if you write one |
| You list the app beforehand | yes | yes | no | no | yes | yes |
| Version comes from | your package [^apps] | your package | the flake you name | `<nixpkgs>` or a flake | the Flatpak remote | your package |
| Overlays from your configuration apply | yes [^apps] | yes | not with `nixpkgs#name` | no, by default | no | yes |
| Download progress | in a notification and in the terminal | in the terminal | in the terminal | in the terminal | in the terminal or app store | no, but it reports when it is done |
| Opens files from the file manager | [some apps, or if you list the file types](options.md#desktop-entries) | yes | no | no | yes | yes, if you list the file types |
| Programs from one package | one | all | any | any | the app | one |
| Starts offline after setup | only once downloaded | yes | only once downloaded | only once downloaded | yes | only once downloaded |
| Nix garbage collection removes the app | yes, unless [`gcRoot` or `keepFor`](options.md#garbage-collection) is set | no, while it is configured | yes | yes | no, it is outside the Nix store | yes |
| Sandbox | only with [flatnix](flatnix.md) | no | no | no | yes, permissions differ per app | no |

[^apps]: With the `packages` option. The `apps` option looks names up in a flake at launch, so your overlays do not apply. See [Options](options.md#packages-or-apps).

## Normal installation

`environment.systemPackages` or `home.packages` is the right choice for most apps. The app starts at once and offline. You get every command, file association and man page of the package. A failed download or build shows up during the rebuild. Every user of the machine can start the app, while a deferred app needs a user with access to the Nix daemon or the [fetch service](selinux.md).

Deferred Apps makes the rebuild smaller, also for updates:

| Download of a rebuild | Next to a GNOME-like desktop | Empty Nix store |
|---|--:|--:|
| Blender, OBS Studio and GIMP, installed | 1,069 MB | 1,442 MB |
| The same three, deferred | 32 MB | 54 MB |
| GIMP alone, installed | 107 MB | 306 MB |
| GIMP alone, deferred | 32 MB | 54 MB |

The app's own download comes on top when you open it. [Measurements](measurements.md) has the details.

Unfree apps such as Spotify and Discord are not in the public binary cache. A deferred one is [built on your machine at first launch](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe), so a normal installation is often better for them.

## `nix run` and `nix shell`

`nix run nixpkgs#gimp` starts an app without installing it. `nix shell nixpkgs#gimp` puts its commands in your `PATH` until you leave the shell. Both come with Nix and need no configuration. You can use any flake, and `nix shell` gives you every command of a package.

Use them to try something or if you need it once. Deferred Apps puts the app in your menu and takes the package from your configuration with your overlays.

## comma

[comma](https://github.com/nix-community/comma) runs any command from nixpkgs, for example `, cowsay hello`. It finds the package for you and needs no list. It can also open a man page, open a shell with the package or install it. It remembers store paths, so later runs are fast but can use an older version than your nixpkgs has.

comma is the better tool for commands in a terminal. Deferred Apps is for desktop apps that you open from the menu. Its commands keep their normal names, so scripts and tab completion find them.

## Flatpak

[Flatpak](https://docs.flatpak.org/) installs desktop apps from a remote such as Flathub. Apps run in a sandbox with permissions that the packager sets. `flatpak update` works without a rebuild and downloads only what changed. You can use a graphical app store, and Nix garbage collection does not touch the apps.

Flatpak downloads an app when you install it and updates it even if you never open it. [nix-flatpak](https://github.com/gmodena/nix-flatpak) and [declarative-flatpak](https://github.com/in-a-dil-emma/declarative-flatpak) let you declare Flatpak apps in Nix.

Use Flatpak if you want its sandbox, faster app updates or an app that nixpkgs does not have. Deferred Apps gives you the version from your nixpkgs, and the menu entries follow your configuration and its rollbacks.

## Lazy Apps

[Lazy Apps](https://git.sr.ht/~rycee/lazy-apps) by Robert Helgesson is older than this project and works the same way. A small script knows a store path, fetches it at first launch and starts it.

It is one short Nix file. You write the desktop entries yourself, so you control the file types and the icon name. Building its wrappers downloads no icons. Its notification stays visible during the download and then says how long it took.

Deferred Apps takes a list of packages and adds these parts:

- generated menu entries with icons
- a local build if no binary cache has the package
- the reason when a download fails, in the terminal or a notification
- an error at the rebuild if two apps want the same command
- [protection from garbage collection](options.md#garbage-collection), rules for downloads and a [command](cli.md) to manage apps

It also works without a notification service, for example on a text console. The script of Lazy Apps stops there before the first download.

In May 2025 the author of Lazy Apps [wrote](https://discourse.nixos.org/t/63769) that they will not develop it further and that others are welcome to take it over. The last change we saw is from December 2025.

## A few lines of Nix

This makes a command that downloads its package on first use:

```nix
{ pkgs, lib, ... }:

let
  deferred = package: name: pkgs.writeShellScriptBin name ''
    exe=${builtins.unsafeDiscardStringContext (lib.getExe' package name)}
    [ -e "$exe" ] || nix-store --realise "$exe" >/dev/null || exit
    exec "$exe" "$@"
  '';
in {
  environment.systemPackages = [ (deferred pkgs.hello "hello") ];
}
```

This is enough for a few terminal commands. There are similar snippets on NixOS Discourse [from January 2024](https://discourse.nixos.org/t/38861) and in [the thread about this project](https://discourse.nixos.org/t/73673).

## Related projects

- [Styx](https://github.com/dnr/styx) registers a package with Nix but fetches the data of its files when something reads them. Updates download differences. It needs a custom kernel and a patched Nix, and its README advises against production systems.
- [lazy-drv](https://github.com/fricklerhandwerk/lazy-drv) turns the packages in a Nix file into commands that call `nix-build` when run. It fits development shells and makes no menu entries.
- [lazy-desktop](https://discourse.nixos.org/t/39781) from 2024 made a menu entry for every nixpkgs package with a desktop file. Each one started `nix run`.

This page was checked on 2026-12-23 against the documentation of the other tools. For Lazy Apps (commit `4ddc92c7`) and comma (2.4.2) we also read the source code. If something is out of date, please [open an issue](https://github.com/WitteShadovv/deferred-apps/issues).
