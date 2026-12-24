# Deferred Apps and the alternatives

This page is written by the Deferred Apps project, so read it with that in mind. It describes v0.3.0, the latest release, and v0.4.0, which is [not released yet](../README.md#v030-and-v040), and says where they differ. We checked the other tools against their own documentation, and Lazy Apps and comma also against their source code, on 2026-12-23. If something is wrong or out of date, please [open an issue](https://github.com/WitteShadovv/deferred-apps/issues).

## Short answer

| What you want | Use |
|---|---|
| An app you use every week, need offline or open files with | [Normal installation](#normal-installation) |
| One command, once, in a terminal | [comma](#comma), or [`nix run` and `nix shell`](#nix-run-and-nix-shell) |
| A sandbox, or app updates that do not wait for your system | [Flatpak](#flatpak) |
| One or two on-demand apps, set up by hand | [Lazy Apps](#lazy-apps), or [a few lines of Nix](#a-few-lines-of-nix) |
| A list of large apps you rarely open, all in your menu, from your own nixpkgs | Deferred Apps |

You can mix them. Installing daily apps normally and deferring the large, rare ones is the setup we suggest.

## Overview

| | Deferred Apps | Normal installation | `nix run`, `nix shell` | comma | Flatpak | Lazy Apps |
|---|---|---|---|---|---|---|
| **App is downloaded** | at first launch | at rebuild | at first use | at first use | when you install it | at first launch |
| **Menu entry before the download** | yes, generated | no | no | no | no | yes, if you write one |
| **You list the app beforehand** | yes | yes | no | no | yes | yes |
| **Version comes from** | your package [^apps] | your package | the flake you name | `<nixpkgs>` or a flake | the Flatpak remote | your package |
| **Overlays from your configuration apply** | yes [^apps] | yes | not with `nixpkgs#name` | no, by default | no | yes |
| **Download progress** | v0.4.0: in a notification and in the terminal; v0.3.0: no | in the terminal | in the terminal | in the terminal | in the terminal or app store | no, but it reports when it is done |
| **Opens files from the file manager** | v0.4.0: [some apps, or if you list the file types](options.md#desktop-entries); v0.3.0: no | yes | no | no | yes | yes, if you list the file types |
| **Programs from one package** | one | all | any | any | the app | one |
| **Starts offline after setup** | only once downloaded; v0.4.0: at once for apps in `preload` | yes | only once downloaded | only once downloaded | yes | only once downloaded |
| **Nix garbage collection removes the app** | yes, unless `gcRoot = true` [^gcroot] | no, while it is configured | yes | yes | no, it is outside the Nix store | yes |
| **Sandbox** | no [^flatnix] | no | no | no | yes, permissions differ per app | no |

[^gcroot]: With v0.3.0 and `packages`, the link stays on the first version you opened. After an update, the new version is not protected and the old one keeps using disk space. v0.4.0 moves the link to the new version at the next launch; see [Garbage collection](options.md#garbage-collection).

[^flatnix]: v0.4.0 has an experimental option that starts deferred apps in the sandbox of [flatnix](flatnix.md).

[^apps]: With the `packages` option. The `apps` option takes names and looks them up in a flake at launch, so your overlays do not apply; see [Options](options.md#packages-or-apps).

## Normal installation

`environment.systemPackages` or `home.packages`. This is the right default for most apps.

**What it does better**

- The app starts at once and offline, straight after the rebuild.
- You get the whole package: every command, file associations, man pages, shell completions.
- A download or build that fails does so during the rebuild, and not when you need the app.
- Any user of the machine can start it. A deferred app can only be downloaded by a user who may use the Nix daemon (`nix.settings.allowed-users`, everyone by default). For others, v0.4.0 has an experimental [download service](selinux.md) on NixOS.

**What Deferred Apps does better**

- Rebuilds do not download apps you have not opened, and updates skip them too.

What the rebuild has to download, measured on 2026-12-23 with nixos-unstable on x86_64-linux:

| | Next to a GNOME-like set of packages | Empty Nix store |
|---|--:|--:|
| Blender 5.3.1, OBS Studio 33.0.3 and GIMP 3.2.8, installed | 1,069 MB | 1,442 MB |
| The same three, deferred with v0.3.0 | 67 MB | 226 MB |
| The same three, deferred with v0.4.0 (not released yet) | 32 MB | 54 MB |
| GIMP alone, installed | 107 MB | 306 MB |
| GIMP alone, deferred with v0.3.0 | 67 MB | 226 MB |
| GIMP alone, deferred with v0.4.0 (not released yet) | 32 MB | 54 MB |

The deferred rows are calculated from Nix's dry run. They are what Nix needs to build the menu entries: for v0.3.0 almost entirely the icon theme and its dependencies, for v0.4.0 mostly the source of the icon theme, and build tools. The app's own download comes on top when you open it, so for an app you use, the total is slightly higher. A full desktop shares more packages than our stand-in, so your saving can be smaller. See [Measurements](measurements.md).

Evaluation takes the same work either way, and an app you have opened takes the same disk space.

**Pick normal installation when** you use the app every week, need it offline or in a hurry, often open files with it from the file manager, or when it is small. For unfree apps such as Spotify and Discord it is usually the better choice too: they are not in the public binary cache, so a deferred one is [built on your machine at first launch](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe).

**Pick Deferred Apps when** the app is large, in the binary cache, and you can wait for it the few times you open it.

## `nix run` and `nix shell`

`nix run nixpkgs#gimp` starts an app without installing it. `nix shell nixpkgs#gimp` puts its commands in your `PATH` until you leave the shell.

**What they do better**

- Nothing to add to your configuration and nothing to rebuild.
- They come with Nix.
- You see the download progress in your terminal.
- `nix shell` gives you every command of a package, or several packages together.
- You can run another version by naming another flake.

**What Deferred Apps does better**

- The app is in your menu, with an icon, and you type `gimp`, not `nix run nixpkgs#gimp`. A shell alias also fixes the typing, but not the menu.
- It uses the package from your configuration, with your overlays. `nixpkgs#gimp` is the plain package from the `nixpkgs` flake.
- With the `packages` option you do not need the `nix-command` and `flakes` features at launch.

**Pick `nix run` or `nix shell` when** you want to try something, need it once, or are in a terminal anyway.

**Pick Deferred Apps when** you come back to the app now and then and look for it in the menu.

## comma

[comma](https://github.com/nix-community/comma) runs any command from nixpkgs: `, cowsay hello`. It looks up which package has the command, so you do not need to know the package name.

**What it does better**

- No list. Every command in its index works, including ones you did not think of beforehand.
- When several packages have the command, it lets you choose and remembers your choice.
- It can also open a man page (`, man <command>`), open a shell with the package (`--shell`) or install it (`--install`).
- You see the download progress in your terminal.
- Later runs are fast: it remembers the store path until garbage collection. Its README measures 6.6 ms for such a run. The same README notes that you may then run an older version than your nixpkgs has.

**What Deferred Apps does better**

- A menu entry and an icon. comma is a terminal tool.
- The command has its normal name, so scripts and tab completion find it.
- The version changes with your configuration, and there is no index to keep up to date.

**Pick comma when** you want commands in a terminal, especially ones you cannot name in advance. It is the better tool for that.

**Pick Deferred Apps when** you know which desktop apps you want and open them from the menu.

## Flatpak

[Flatpak](https://docs.flatpak.org/) installs desktop apps from a remote such as Flathub. It solves a different problem: isolation, and apps that do not depend on your distribution.

**What it does better**

- **A sandbox.** By default an app has hardly any access to your files, network and devices, and the packager grants what it needs. How tight that is differs per app. Apps started by Deferred Apps run with your full user rights, unless you use the experimental [flatnix option](flatnix.md) of v0.4.0.
- **Updates independent of your system.** `flatpak update` gets a new version without a rebuild or a change to `flake.lock`, and downloads only what changed.
- Apps are ready and work offline once installed, and Nix garbage collection does not touch them.
- Once Flatpak is enabled on your system, you can install apps from a graphical app store, without writing Nix.

**What Deferred Apps does better**

- The app is not downloaded until you open it. Flatpak downloads it when you install it, and updates it even if you never open it.
- The app is the package from your nixpkgs, pinned by your `flake.lock`, with your overlays.
- The menu entries follow your configuration and its rollbacks. Flatpak apps can be declared as well, with [nix-flatpak](https://github.com/gmodena/nix-flatpak) or [declarative-flatpak](https://github.com/in-a-dil-emma/declarative-flatpak), but nix-flatpak says that its installations "are not generational".

We have not compared download sizes with Flatpak.

**Pick Flatpak when** you want a sandbox, faster app updates than your system gets, or an app that nixpkgs does not have or that works badly there.

**Pick Deferred Apps when** you want the nixpkgs version and only want to postpone its download. It does not replace Flatpak.

## Lazy Apps

[Lazy Apps](https://git.sr.ht/~rycee/lazy-apps) by Robert Helgesson is the closest relative. It is older than this project and has the same core: a small script that knows a store path, fetches it with `nix-store --realise` at first launch and then starts it.

**What it does better**

- It is one short Nix file that you can read in a few minutes.
- With a desktop entry you write yourself, double-clicking a file can start an app that is not downloaded yet, with any version. Deferred Apps v0.3.0 has no file associations. v0.4.0 has them for some packages, and for others if you list the file types.
- Its notification stays visible during the download and then says how many seconds it took. That of v0.3.0 only announces the start. v0.4.0 updates it with the size and the progress and says when the app is ready. Those of Lazy Apps and v0.3.0 have low priority, and according to its source, GNOME only puts these in the notification list. The first one of v0.4.0 has normal priority.
- It does not download icons to build the wrapper. v0.3.0 needs a whole icon theme for that, v0.4.0 its source, 30 MB, unless you set `iconTheme.resolve = false`. The icon name in your entry is looked up in the themes you have installed.

**What Deferred Apps does better**

- You give it a list of packages, and it generates the menu entries and includes the icons. With Lazy Apps you supply each entry; icons are on its list of future improvements.
- If no binary cache has the package, it builds it, as long as the build recipe is still on your machine. Lazy Apps only tries the store path.
- When a download fails, it prints an explanation in the terminal. Lazy Apps prints nothing and its notification says "Canceled realization". Lazy Apps hides Nix's own error. v0.3.0 hides it when a download fails, but shows it when a build fails. v0.4.0 shows it in the terminal or keeps it in a log, and a notification names the reason.
- It also works where no notification service runs, for example on a server or a text console. The Lazy Apps script stops there before the first download.
- Two deferred apps that want the same command stop the build with an explanation.
- `gcRoot` can protect a downloaded app from garbage collection. With v0.3.0 and `packages`, this does not follow updates [^gcroot].
- v0.4.0 adds rules for downloads, such as an offline mode, a question with the size or a minimum of free space, and a [command](cli.md) that shows, fetches and cleans up apps.

Its overlay offers a wrapped version, without a menu entry, of every nixpkgs package that names its main program.

Its README calls Lazy Apps experimental, and its author [wrote in May 2025](https://discourse.nixos.org/t/63769) that they will not develop it further and that others are welcome to take it over. The last change we saw is from December 2025. Deferred Apps is young as well: first released in December 2025, one maintainer.

**Pick Lazy Apps when** you want to defer a few packages, prefer little code, or want to write the menu entries yourself.

**Pick Deferred Apps when** you have a list of desktop apps and do not want to write an entry for each.

## A few lines of Nix

The core idea does not need a project. This makes a command that downloads its package on first use:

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

It is not a new idea. Similar snippets were posted on NixOS Discourse [in January 2024](https://discourse.nixos.org/t/38861) and in [the thread about this project](https://discourse.nixos.org/t/73673).

**Pick this when** you want a few terminal commands and no new flake input.

**Pick Deferred Apps when** you also want menu entries, icons, notifications, local builds for uncached packages, or a check for clashing commands.

## Related projects

These share the idea but do a different job. We read their documentation or code and did not run them.

- **[Styx](https://github.com/dnr/styx)** goes deeper: Nix registers the package, but the data of its files is only fetched when something reads them, and updates download differences. You choose the packages with a list of name patterns, and its README says to leave out anything needed to boot or to reach the network. It needs a custom kernel and a patched Nix, and its README advises against production systems. **Pick it when** you want to experiment with that.
- **[lazy-drv](https://github.com/fricklerhandwerk/lazy-drv)** is a library that turns the packages in a Nix file into commands that call `nix-build` when run. **Pick it when** you want on-demand commands in a project's development shell. It makes no menu entries.
- **[lazy-desktop](https://discourse.nixos.org/t/39781)** was an experiment from 2024 that made a menu entry for every nixpkgs package with a desktop file, each starting `nix run`. The entries had generic icons, and it is no longer at its original place in the author's repository. **Look at it when** you want everything in your menu without a list.

## How we checked

- Lazy Apps: README and `default.nix` at commit `4ddc92c7`. On NixOS we ran its script and our v0.3.0 wrapper with a package that no cache has, both without a notification service, and its script also with a stand-in for one.
- comma: README, source and built-in help of release 2.4.2. We did not time it ourselves.
- `nix run` and `nix shell`: the manual pages for [`nix run`](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-run) and [`nix shell`](https://nix.dev/manual/nix/stable/command-ref/new-cli/nix3-env-shell).
- Flatpak: its documentation on [basic concepts](https://docs.flatpak.org/en/latest/basic-concepts.html) and [sandbox permissions](https://docs.flatpak.org/en/latest/sandbox-permissions.html), and the nix-flatpak README for version 0.8.0. We read these and installed nothing.
- Deferred Apps v0.4.0: the code and the automated tests of the development branch. We did not run it side by side with the other tools.
- Sizes: [Measurements](measurements.md).
