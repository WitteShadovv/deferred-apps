# App search

Search for an app by name or purpose, pick it and confirm. It then downloads and starts. Nothing is added to your configuration.

The list has about 270 apps from nixpkgs. You can search with English and with common German words.

```console
$ deferred-apps search video editor
$ deferred-apps open shotcut        # asks in a window, shows progress, starts the app
$ deferred-apps run shotcut --yes   # the same without a window
```

You also find the apps in the search of [GNOME](#gnome), in [KRunner](#kde-plasma) and in the launcher of [Noctalia](#noctalia). The menu entry "Get Apps" opens a search window on every other desktop.

## Turn it on

Add this to NixOS or Home Manager:

```nix
programs.deferredApps = {
  enable = true;
  search.enable = true;
};
```

Rebuild, then log out and in again.

This adds about 3 MB to a system with GNOME or KDE Plasma and about 12 MB to one with niri and Noctalia. On a system without GTK 4 it is about 940 MB, because the windows need it.

With [flatnix](../docs/flatnix.md) in the same configuration the rebuild stops with a message. See [Limits](#limits).

## Try it without the option

You need a checkout of this repository, and Nix with the features `nix-command` and `flakes`. The commands work in a shell that you can close again:

```bash
nix shell .#deferred-apps-search
deferred-apps search video editor
deferred-apps open shotcut
```

The desktops look for the search in your profile. Install it there, then log out and in again:

```bash
nix profile add .#deferred-apps-search
```

To remove it:

```bash
nix profile remove deferred-apps-search
```

## GNOME

Press Super and type `video editor`. The apps are listed under "Get Apps". Enter opens the question for a new app and starts one that is ready.

GNOME shows five apps. Click on the icon of "Get Apps" to see all of them in a window.

You can turn it off in the GNOME settings under Search.

## KDE Plasma

Press Alt+Space and type `video editor`. The apps are listed under "Get Apps", below your installed apps. KRunner shows the size of the app that you select.

You can turn it off in the System Settings under Plasma Search.

## Noctalia

You need Noctalia 5 with plugin API 24 or newer.

1. Link the plugin. With the option in Home Manager this is done already. With the option in NixOS:

   ```bash
   mkdir -p ~/.local/share/noctalia/plugins
   ln -s /run/current-system/sw/share/noctalia-plugin/deferred-apps-search ~/.local/share/noctalia/plugins/
   ```

   After `nix profile add`:

   ```bash
   mkdir -p ~/.local/share/noctalia/plugins
   ln -s "$(dirname "$(dirname "$(command -v deferred-apps)")")/share/noctalia-plugin/deferred-apps-search" ~/.local/share/noctalia/plugins/
   ```

2. Turn the plugin on. If Nix manages your `config.toml`, add it to the list there:

   ```toml
   [plugins]
   enabled = ["deferred-apps/search"]
   ```

   Otherwise run this command:

   ```bash
   noctalia msg plugins enable deferred-apps/search
   ```

3. Open the launcher and type `/get video editor`.

The command in step 2 writes the whole list `enabled` to `~/.local/state/noctalia/settings.toml`. From then on Noctalia ignores the list in your `config.toml`.

To see the apps without typing `/get`, add this to your `config.toml`:

```toml
[shell.launcher.providers."deferred-apps/search:apps"]
global = true
```

To remove the plugin:

```bash
noctalia msg plugins disable deferred-apps/search
rm ~/.local/share/noctalia/plugins/deferred-apps-search
```

## The question

A window shows the name, the size and the source of an app before the first download. Enter means Cancel there. Press Tab and then Enter to accept, or click.

An app that you have accepted starts at once while it is on disk. You are asked again if your nixpkgs has another version, or if garbage collection removed the app. Without a network the version that you have accepted starts.

`run --yes` accepts whatever your nixpkgs has for the app. `run --accept PATH` accepts only this store path.

`DEFERRED_APPS_OFFLINE=1` turns downloads off, as for the launchers.

To forget the accepted apps, and to let the next garbage collection remove them:

```bash
rm -rf ~/.local/state/deferred-apps/get ~/.cache/deferred-apps/get
```

## Which nixpkgs

Apps come from the entry `nixpkgs` of your flake registry. Set `DEFERRED_APPS_NIXPKGS` to a path or a flake reference to use another one. The question shows the revision, and a warning if it is not pinned. Your overlays and your nixpkgs configuration are not used.

The names are those of nixpkgs, such as `kdePackages.kdenlive`. If you type the name of the app instead, the command suggests the right one.

The app is looked up before the question. This can download nixpkgs if it is not pinned. The code of nixpkgs cannot build anything or use the network during the lookup.

## Limits

- With [flatnix](../docs/flatnix.md) on the system, apps do not start, because they would run outside its sandbox. Searching works.
- Apps that need a NixOS option, such as Steam, only show that option.
- Free apps that no binary cache has are refused. So are insecure and broken apps.
- The size of proprietary apps is unknown.
- GNOME shows a generic icon in the dock for the apps that you start from the search.
- Searching uses no network. Looking up an app asks your binary caches about it.
- If Noctalia runs as a systemd service, a restart of the service ends the apps that were started from it.
- The list was made for x86_64-linux and one revision of nixpkgs. With another revision an app can be missing from the cache.
