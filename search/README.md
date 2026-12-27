# App search

Search for an app by name or purpose, pick it and confirm. It then downloads and starts. Nothing is added to your configuration.

The list has about 270 apps from nixpkgs. You can search with English and with common German words.

```console
$ deferred-apps search video editor
$ deferred-apps open shotcut        # asks in a window, shows progress, starts the app
$ deferred-apps run shotcut --yes   # the same without a window
```

You also find the apps in the search of [GNOME](#gnome), in [KRunner](#kde-plasma) and in the launcher of [Noctalia](#noctalia). The menu entry "Get Apps" opens the same window with a list on every other desktop.

## Turn it on

Add this to NixOS or Home Manager:

```nix
programs.deferredApps = {
  enable = true;
  search.enable = true;
};
```

Rebuild, then log out and in again.

This adds about 5 MB to a system with GNOME or KDE Plasma and about 6 MB to one with niri and Noctalia. On a system without GTK 4 it is about 940 MB, because the window needs it.

With [flatnix](https://github.com/WitteShadovv/flatnix) in the same configuration the apps start [in its sandbox](#in-the-sandbox-of-flatnix).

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

Press Super and type `video editor`. The apps are listed under "Get Apps". Enter opens the window for a new app and starts one that is ready.

GNOME shows five apps. Click on the icon of "Get Apps" to see all of them in the window.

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

## The window

"Get Apps" in the menu shows all apps. Type a name or a purpose to search. Enter opens the first result, and the arrow keys lead to the others. Apps that you have used before are at the top.

A click on an app shows what it is before anything is downloaded: the size, the space on disk, the licence, the package and where it comes from. "Download and Start" gets it and starts it. The window closes when the app opens.

Enter does not accept a download by itself. Press Tab and then Enter, or click.

"Cancel" stops a download and goes back to the question. Closing the window stops it as well. After an error you can try again or read the messages of Nix under "Details". Escape goes back, but does not end a download.

An app that you have accepted starts at once while it is on disk, without the window. You are asked again if your nixpkgs has another version, or if garbage collection removed the app. The version that you have accepted starts if a new one cannot be downloaded now, because there is no network, the disk is full or the Nix daemon does not run. With flatnix this needs the daemon.

`run --yes` accepts whatever your nixpkgs has for the app. `run --accept PATH` accepts only this store path.

`DEFERRED_APPS_OFFLINE=1` turns downloads off, as for the launchers.

To forget the accepted apps, and to let the next garbage collection remove them:

```bash
rm -rf ~/.local/state/deferred-apps/get ~/.cache/deferred-apps/get
```

With flatnix delete these, too:

```bash
rm -rf "/var/lib/deferred-apps-search/$UID" "/run/user/$UID/deferred-apps-search"
```

## Files that no app opens

With this option the window also suggests apps for files. Add it next to `search.enable`:

```nix
programs.deferredApps.search.openUnknownFiles = true;
```

Rebuild, then log out and in again. Open an `.ods` file without an office suite, and the window lists LibreOffice and others. Pick one, and it opens the file after the download. If no app in the list fits, type a name or a purpose. The app you pick then gets the file.

Apps that you have used before come first. After them come viewers and players, sorted by how often people installed them on Flathub last month. Browsers are last.

Installed apps and [launchers](../docs/options.md#desktop-entries) keep their files. The window only opens for a type that none of them knows. There is one exception. Many documents are archives inside, such as ZIP, RAR or gzip files. An archive manager could open them, but the window comes first there. You find the archive manager under "Open with".

The window does not open by itself for a few types that it could take from an installed app. Raw photos in the formats CR3, RAF and ORF are among them. Use `deferred-apps open --file` for these.

The type comes from the MIME database of your desktop. Text files, folders and links are left out.

In the sandbox of flatnix the app can read the file you opened, also if it has no access to your other files.

You can do the same in a terminal:

```bash
deferred-apps open --file budget.ods
deferred-apps run gnumeric --yes --file budget.ods
```

## Which nixpkgs

Apps come from the entry `nixpkgs` of your flake registry. Set `DEFERRED_APPS_NIXPKGS` to a path or a flake reference to use another one. The window shows the revision, and a warning if it is not pinned. Your overlays and your nixpkgs configuration are not used.

The names are those of nixpkgs, such as `kdePackages.kdenlive`. If you type the name of the app instead, the command suggests the right one.

The app is looked up before the question. This can download nixpkgs if it is not pinned. The code of nixpkgs cannot build anything or use the network during the lookup.

## In the sandbox of flatnix

If flatnix sandboxes the apps of your computer, it does the same with the apps from the search. No app starts without the sandbox. The option of the search turns on `security.flatnix.imperativeRun.enable`, which this needs. If you set it to `false`, the search works and no app starts.

With Home Manager inside NixOS, set it in the NixOS configuration:

```nix
security.flatnix.imperativeRun.enable = true;
```

The question tells you what the app may do:

- About 240 of the 270 apps get the permissions that they have on Flathub. For about 120 of them that includes write access to your whole home directory. Such an app can get out of the sandbox, for example through `~/.bashrc`.
- The others have no internet, no sound and no access to your files. The results say "Limited in the sandbox" for them. For some of them that is too little, for example for terminals, file managers and mail programs. Install these through your configuration, where `security.flatnix.apps.<name>.permissions` gives them more.

The question comes again if an update of deferred-apps gives an app other permissions.

The first start takes longer, because flatnix builds the sandbox. Later starts check it again, which takes about 0.1 s. A change of your nixpkgs or of the settings of flatnix leads to a new one.

The search remembers the sandboxes in `/var/lib/deferred-apps-search`, where no app can write. Only the NixOS module makes this directory. Without it, the first start of an app after each login builds the sandbox again. That needs a network if your nixpkgs is not pinned.

If your root file system is empty after each boot (impermanence), keep `/var/lib/deferred-apps-search`. Otherwise the first start of each app after a reboot builds the sandbox again. If you do not keep `~/.local/state/deferred-apps` either, the question comes again, too.

Some apps, such as Heroic and Zoom, need about 20 MB of build tools for that the first time. The question says so.

Your home directory cannot change what starts, because an app could write to it. So the search ignores your `nix.conf` and `registry.json` in `~/.config/nix`. It also ignores `$NIX_CONFIG` and the programs in your `PATH`.

- Set binary caches in the `nix.settings` of NixOS, or in `/etc/nix/nix.conf`.
- Set nixpkgs in `nix.registry`, in the same place as `search.enable`. In Home Manager that entry wins over the one of NixOS.

If `DEFERRED_APPS_NIXPKGS` names a directory in your home, an app with access to it can change which package you get. The package still runs in the sandbox.

`nix profile add` is not enough if flatnix comes from Home Manager alone. No app starts then. The search only knows about flatnix from `~/.local/share/flatnix/report.txt`, and without this file apps start without a sandbox. Use the option there.

## Limits

- Apps that need a NixOS option, such as Steam, only show that option.
- Free apps that no binary cache has are refused. So are insecure and broken apps.
- The size of proprietary apps is unknown.
- GNOME shows a generic icon in the dock for the apps that you start from the search.
- Searching uses no network. Looking up an app asks your binary caches about it.
- If Noctalia runs as a systemd service, a restart of the service ends the apps that were started from it.
- The list was made for x86_64-linux and one revision of nixpkgs. With another revision an app can be missing from the cache.
