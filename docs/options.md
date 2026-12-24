# Options

The options live under `programs.deferredApps` and are the same in the NixOS and the Home Manager module. The experimental ones are on their own pages: [`flatnix.*`](flatnix.md), and [`systemFetch.*` and `silenceConfinedLoginWarning`](selinux.md), which only the NixOS module has. So has only NixOS [`paths` and `pathSettings.*`](deferred-folders.md), which need v0.5.0.

The latest release is v0.3.0. Options marked **v0.4.0** need the next release, which is not out yet; until then they are in the [development branch](../README.md#v030-and-v040).

- [All options](#all-options)
- [`packages` or `apps`](#packages-or-apps)
- [Per-app settings](#per-app-settings)
- [Desktop entries](#desktop-entries)
- [When an app may be downloaded](#when-an-app-may-be-downloaded)
- [Packages that no cache has](#packages-that-no-cache-has)
- [Another nixpkgs, or overlays](#another-nixpkgs-or-overlays)
- [Icons](#icons)
- [Notifications](#notifications)
- [Garbage collection](#garbage-collection)
- [Terminal commands](#terminal-commands)
- [What the modules change](#what-the-modules-change)

## All options

| Option | Type | Default | Needs | Description |
|--------|------|---------|-------|-------------|
| `enable` | bool | `false` | | Turn the module on |
| `packages` | list of package | `[ ]` | | Packages to defer (recommended) |
| `apps` | list of str | `[ ]` | | Package names to defer; [looked up in a flake](#packages-or-apps) at every launch |
| `cliPackages` | list of package | `[ ]` | v0.4.0 | Like `packages`, but no desktop file or icon |
| `cliApps` | list of str | `[ ]` | v0.4.0 | Like `apps`, but no desktop file or icon |
| `extraApps` | attrs | `{ }` | | Apps with [their own settings](#per-app-settings) |
| `preload` | list of str | `[ ]` | v0.4.0 | Names of apps to download with the rebuild; not for apps given by name only |
| `flakeRef` | str | `"nixpkgs"` | | Flake that `apps` and `cliApps` are taken from at launch |
| `allowUnfree` | bool | `false` | | Allow unfree packages in `apps` and `cliApps`; they then run with `--impure` |
| `gcRoot` | bool | `false` | | Protect downloaded packages from [garbage collection](#garbage-collection) |
| `keepDrv` | bool | `false` | v0.4.0 | Keep what is needed to [build packages that no cache has](#packages-that-no-cache-has) |
| `offline` | bool | `false` | v0.4.0 | [Never download](#when-an-app-may-be-downloaded) on launch |
| `confirmDownload` | `"never"` or `"ask"` | `"never"` | v0.4.0 | [Ask](#when-an-app-may-be-downloaded) before each download |
| `preDownloadCheck` | null or str | `null` | v0.4.0 | Shell command that [decides about a download](#when-an-app-may-be-downloaded) |
| `minFreeSpaceMb` | int, 0 or more | `0` | v0.4.0 | MiB that must [stay free](#when-an-app-may-be-downloaded) after a download; `0` turns this off |
| `showNotification` | bool | `true` | v0.4.0 | Show [notifications](#notifications) about downloads and failures |
| `notificationTitle` | null or str | `null` | v0.4.0 | Title of the download notification, may contain `{app}` |
| `notificationBody` | null or str | `null` | v0.4.0 | Text of the download notification, may contain `{app}` |
| `notificationDetail` | `"full"` or `"generic"` | `"full"` | v0.4.0 | `"generic"` leaves the app's name and icon out of notifications and dialogs |
| `iconTheme.enable` | bool | `false`; v0.3.0: `true` | | Install the whole [icon theme](#icons) when there are desktop apps |
| `iconTheme.resolve` | bool | `true` | v0.4.0 | Copy [icons](#icons) from the theme into the wrappers |
| `iconTheme.package` | package | `pkgs.papirus-icon-theme` | | Theme to copy icons from |
| `iconTheme.name` | str | `"Papirus-Dark"` | | Theme directory inside that package |
| `cli.enable` | bool | `false` | v0.4.0 | Install the [`deferred-apps` command](cli.md) |

For each `extraApps.<name>`:

| Option | Type | Default | Needs | Description |
|--------|------|---------|-------|-------------|
| `package` | null or package | `null` | | Package to defer; if `null`, the one from the list the app is in, or else `<name>` is looked up as in `apps` |
| `exe` | null or str | `null` | | File name of the program in the package's `bin` directory; if `null`, the package's `meta.mainProgram`, or else [the package name](#terminal-commands) |
| `desktopName` | null or str | `null` | | Name in the launcher; by default from the package's [desktop entry](#desktop-entries), or made from the package name, such as "Obs Studio" or "Gimp" |
| `description` | null or str | `null` | | Description in the launcher |
| `icon` | null, str or path | `null` | | Icon name, or path of an image; v0.3.0 takes absolute paths as strings only |
| `categories` | list of str | `[ "Utility" ]`; v0.3.0: `[ "Application" ]` | | Menu categories; if not set, those of the package's [desktop entry](#desktop-entries) if known |
| `mimeTypes` | null or list of str | `null` | v0.4.0 | File types and URL schemes the app opens |
| `keywords` | null or list of str | `null` | v0.4.0 | Extra search words for the launcher |
| `actions` | null or attrs | `null` | v0.4.0 | Entries of the right-click menu, each with a `name` and `args` |
| `startupWMClass` | null or str | `null` | v0.4.0 | Window class, to group windows with their launcher icon |
| `desktopId` | null or str | `null` | v0.4.0 | Name of the `.desktop` file; `null` means the name of the app |
| `createTerminalCommand` | bool | `true` | | Create the terminal command |
| `cliOnly` | null or bool | `null` | v0.4.0 | No desktop file or icon; `null` means `true` for apps in `cliPackages` and `cliApps`, otherwise `false` |
| `flakeRef` | null or str | `null` | | Overrides the global `flakeRef`; ignored with `package` |
| `allowUnfree` | null or bool | `null` | | Overrides the global `allowUnfree`; ignored with `package` |
| `gcRoot` | null or bool | `null` | | Overrides the global `gcRoot` |

These override the global option of the same name for one app, and `null` (default) means no override. All need v0.4.0: `keepDrv`, `offline`, `confirmDownload`, `preDownloadCheck` (`""` for no check), `minFreeSpaceMb`, `showNotification`, `notificationTitle`, `notificationBody`, `notificationDetail`.

## `packages` or `apps`

Use `packages` unless you have a reason not to.

| | `packages`, `cliPackages` | `apps`, `cliApps` |
|---|---|---|
| You write | `[ pkgs.blender ]` | `[ "blender" ]` |
| Version | fixed at evaluation, from your lock file | whatever `flakeRef` points to when you launch |
| Overlays | apply | do not apply |
| Runs at launch | `nix-store -r`, only if the package is missing | `nix build`, to look the package up every time and to download it |
| Time added when already downloaded | roughly 10 to 20 ms | 0.1 to 0.5 s, first run 1.7 and 3.9 s ([measured](measurements.md#launch-time) with `hello`) |
| Unfree packages | `nixpkgs.config.allowUnfree`, checked at evaluation | `programs.deferredApps.allowUnfree`, uses `--impure` |
| Needs `nix-command` and `flakes` enabled at launch | no | with v0.3.0 |
| Download notification | only when it downloads | only when it downloads or the lookup is slow; v0.3.0: every launch, unless `gcRoot` is on and the root exists |
| Works with `keepDrv`, `preload` | yes | no |

Basic use of `apps`:

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" "blender" "gimp" ];
};
```

Names may be nested, such as `"python313Packages.numpy"`. The default `flakeRef = "nixpkgs"` is resolved through the flake registry. On NixOS with flakes that is usually your system's nixpkgs; elsewhere it can move by itself. To choose the source:

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" "blender" ];
  flakeRef = "github:NixOS/nixpkgs/nixos-26.11";  # a branch; use a commit to fix the version
};
```

For unfree packages:

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "spotify" "discord" "obs-studio" ];
  allowUnfree = true;  # unfree packages run with --impure
};
```

Without a network, v0.4.0 uses the version of the flake that Nix has cached. The automated tests only check this with a simulated Nix; we have not tried it on a real system.

## Per-app settings

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp ];

  extraApps = {
    gimp.categories = [ "Graphics" ];  # needs v0.4.0, see below

    my-obs = {
      package = pkgs.obs-studio;
      desktopName = "OBS (recording)";
      categories = [ "AudioVideo" "Recorder" ];
      createTerminalCommand = false;  # launcher entry only
    };

    # Without `package`, the name is looked up as in `apps`.
    krita = {
      desktopName = "Krita (painting)";
      icon = "krita";
    };
  };
};
```

If an app is also in `apps`, `packages`, `cliApps` or `cliPackages`, the `extraApps` entry of the same name changes only what it sets. For packages, that is the package's `pname`. With v0.3.0 this works for `apps` only: there, list a package either in `packages` or in `extraApps`, otherwise both create the same command and evaluation stops.

`exe` is always looked up in the `bin` directory of the package. With v0.4.0 that is the output called `bin` if the package has one, with v0.3.0 the default output. An absolute path does not work. For a program in another output, pass that output as the package: `dig = { package = pkgs.bind.dnsutils; exe = "dig"; };`.

## Desktop entries

Needs v0.4.0. The desktop entry of an app is inside the package that is not downloaded yet. But some packages define it in nixpkgs itself, and then the wrapper takes over its name, categories, file types, search words, right-click actions and window class. On 2026-12-23 that worked for Firefox, Thunderbird, VS Code, VSCodium, Signal, Element and Obsidian, for example, but not for Blender, OBS Studio, GIMP, LibreOffice, Krita, VLC, Chromium, Spotify, Discord or Steam.

For the others, set what you need. An app without `mimeTypes` does not appear under "Open with", and one without `categories` gets the category "Utility", which many menus call "Accessories":

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp ];

  extraApps.gimp = {
    desktopName = "GIMP";
    categories = [ "Graphics" ];
    mimeTypes = [ "image/png" "image/jpeg" "image/x-xcf" ];
    keywords = [ "photo" ];
  };

  extraApps.blender = {
    categories = [ "Graphics" ];
    mimeTypes = [ "application/x-blender" ];
    actions.factory-startup = {
      name = "Start with default settings";
      args = [ "--factory-startup" ];
    };
  };
};
```

Opening a file starts the app like a click does, so it can start a download. `mimeTypes = [ ];` turns file types off that were taken over.

If a desktop shows the app's window with a generic icon or as a second item in the dock, set `desktopId` to the ID of the real app, such as `"com.obsproject.Studio"` for OBS Studio, or `startupWMClass` to its window class. We have not tried this on a real desktop.

## When an app may be downloaded

Needs v0.4.0. These options only matter when an app is missing; apps that are there always start. All can also be set for one app in `extraApps.<name>`.

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender obs-studio gimp ];

  confirmDownload = "ask";
  minFreeSpaceMb = 2048;
  # Not over a metered connection, as far as NetworkManager can tell
  preDownloadCheck = "! ${pkgs.networkmanager}/bin/nmcli -t -f GENERAL.METERED device show | grep -q yes";

  extraApps.blender.offline = true;  # never download this one on launch
};
```

- **`offline = true`** never downloads. For a single launch or session, set the environment variable `DEFERRED_APPS_OFFLINE=1`.
- **`confirmDownload = "ask"`** asks first and names the size: in the terminal, or in a dialog if you started the app from the desktop. The dialog needs `zenity` or `kdialog`, which you have to install yourself. Without them the app is not downloaded.
- **`preDownloadCheck`** is a command for `/bin/sh`. If it fails, the app is not downloaded. It gets the variables `DEFERRED_APP_NAME` and, for `packages`, `DEFERRED_APP_PATH`. Packages it refers to become part of your system.
- **`minFreeSpaceMb`** refuses a download that would leave less free space, in MiB, where the Nix store is. How much a build needs is not known, so for apps that are built on your machine, such as Spotify and Discord, only the space that is free before the build counts.

To find out the size, `confirmDownload` and `minFreeSpaceMb` contact your binary caches before you agree. `preDownloadCheck` runs before that.

## Packages that no cache has

Packages that are in no binary cache, such as Spotify and Discord or packages you changed, are built at first launch. That needs their build recipe, the `.drv` files, and [garbage collection may delete those](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe). `keepDrv` keeps them. It needs v0.4.0:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ spotify blender ];
  extraApps.spotify.keepDrv = true;
};
```

It adds 12 to 19 MiB for one app and about 20 MiB for several, in thousands of small files, so turn it on only where it helps. The vendor's files are still downloaded at first launch and can disappear from the vendor's server.

## Another nixpkgs, or overlays

`packages` accepts packages from anywhere:

```nix
{ inputs, pkgs, ... }:

let
  pkgs-unstable = import inputs.nixpkgs-unstable {
    inherit (pkgs.stdenv.hostPlatform) system;
    config.allowUnfree = true;
    overlays = [ ];  # your overlays
  };
in
{
  programs.deferredApps = {
    enable = true;
    packages = [
      pkgs-unstable.spotify
      # inputs.some-flake.packages.${pkgs.stdenv.hostPlatform.system}.custom-app
    ];
  };
}
```

`inputs` must be passed to your modules, for example with `specialArgs = { inherit inputs; };`.

A package that no binary cache has is built on your machine at first launch. The [limits for unfree packages](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe) apply to these too.

## Icons

Each wrapper gets its own copy of the icon, so it does not depend on the theme and works with any desktop theme. If the theme has no icon under the package name or the program name, the build log prints a warning and the desktop entry only contains the name. You can also use an image of your own, for example `extraApps.gimp.icon = ./gimp.svg;`. The path form needs v0.4.0.

`iconTheme.enable` decides whether the *whole* theme is installed as well. The wrappers have their icons either way, so you only need this if you want to use the theme for the rest of your desktop. It adds Papirus and its dependencies to your system: about 1 GB unpacked and 223 MB of downloads on an empty store, less if you have a desktop ([measured](measurements.md#icon-theme)). You still have to select the theme in your desktop.

**With v0.3.0 it is on by default**, so set `iconTheme.enable = false` there. That version also sets the `GTK_ICON_THEME` variable, which the GTK 3 and GTK 4 libraries do not appear to read.

Building the wrappers needs the icons once, also again after a nixpkgs update or garbage collection. v0.4.0 downloads only the source of Papirus for that, 30 MB. v0.3.0 needs the whole theme with its dependencies, 223 MB on an empty store. For another theme, or a Papirus package you changed, v0.4.0 also uses the whole package. With `iconTheme.resolve = false` (v0.4.0) no theme is needed: the desktop entry only names the icon, and your desktop's own theme must have it.

To copy the icons from another variant:

```nix
programs.deferredApps.iconTheme.name = "Papirus-Light";
```

Wrappers from `cliPackages` and `cliApps` do not need the theme.

## Notifications

When a download starts, a notification says "Starting {app}..." and "Downloading application (first run only)...". `{app}` becomes the app's name. With v0.4.0:

- The same notification then shows the size and the progress, and says when the app is ready.
- If a launch fails, a notification names the reason and the log file.
- `notificationTitle` and `notificationBody` change the text, and `showNotification = false` turns all notifications off, also those about failures.
- `notificationDetail = "generic"` leaves out the name and icon of the app, for example because others can see your screen. Logs, the Nix store and network traffic still show it.

With v0.3.0 there is only the first notification. With `apps` it appears on every launch, so its text is not accurate there.

The modules always add `libnotify`, which provides `notify-send`. If the command is missing, the wrapper skips the notification.

Download notifications have low urgency, and no option changes that. GNOME Shell shows no popup for these, only an entry in the notification list. KDE Plasma shows a popup unless you turned that off for low-priority notifications. Notifications about failures have normal urgency. We read this in the source of GNOME Shell 51.1 and Plasma and have not tested it on either desktop.

## Garbage collection

By default nothing protects a downloaded app from `nix-collect-garbage`. The next launch downloads it again.

With `gcRoot = true`, the first launch creates a link in `~/.local/share/deferred-apps/gcroots/` (or below `$XDG_DATA_HOME` if you set it) that protects the package. Two things to know:

- **Nothing removes the links for you** when you remove an app from your configuration.
- **With v0.3.0, `packages` do not update the link.** After an update it still points to the old version: the old version keeps using disk space, and the new one is not protected. The download notification for the new version is skipped too. v0.4.0 replaces the link at the next launch of the app.

With v0.4.0, `deferred-apps clean --stale` removes the links that have no use any more; see [the command](cli.md#free-space). To clear all of them with any version:

```bash
rm -rf ~/.local/share/deferred-apps/gcroots/
nix-collect-garbage
```

The next launch creates a new link.

## Terminal commands

The command is the program's name in lower case: `obs-studio` gives `obs`. With v0.4.0, a name with capital letters also works as it is, such as `Telegram`. If two apps would create the same command, evaluation stops with an error that names them; set `createTerminalCommand = false` for one of them. If a package is also installed in the normal way, v0.4.0 lets that one win over its wrapper.

Each package gets one command. The name comes from the package's `meta.mainProgram`; if that is not set, the package name is used, which can be wrong. Nothing warns you during the rebuild, and the launch fails after the download. v0.4.0 then lists the programs that the package has; v0.3.0 only says "No such file or directory". `android-tools` is such a package: it contains `adb` and `fastboot`, but no program called `android-tools`. Name the programs you want instead of listing the package in `packages`:

```nix
programs.deferredApps.extraApps = {
  adb = { package = pkgs.android-tools; exe = "adb"; };
  fastboot = { package = pkgs.android-tools; exe = "fastboot"; };
};
```

These also get launcher entries. With v0.4.0, `cliOnly = true` leaves those out.

## What the modules change

| | NixOS | Home Manager |
|---|---|---|
| Wrappers, `libnotify`, `preload` apps, the optional theme and command go to | `environment.systemPackages` | `home.packages` |
| Also sets | `environment.pathsToLink` for applications, icons and `/share/deferred-apps` | links to the [manifests](cli.md#how-it-finds-apps) below `xdg.dataFile`, only with `home-manager.useUserPackages` |
| `GTK_ICON_THEME` (v0.3.0 only, with `iconTheme.enable`) | in `environment.variables` | in `home.sessionVariables` |
