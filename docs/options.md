# Options

The options live under `programs.deferredApps` and are the same in the NixOS and the Home Manager module. Some experimental ones are on their own pages: [`flatnix.*`](flatnix.md), and, only for NixOS, [`systemFetch.*` and `silenceConfinedLoginWarning`](selinux.md), [`paths` and `pathSettings.*`](deferred-folders.md) (v0.4.0) and [`keepCompressed`](#compressed-copies) (v0.4.0).

The latest release is v0.4.0. Options marked **v0.4.0** do not exist in [v0.3.0](../README.md#v030-and-v040). Those described as **experimental** can still change.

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
- [Keep apps as long as you use them](#keep-apps-as-long-as-you-use-them)
- [Compressed copies](#compressed-copies)
- [Updates in the background](#updates-in-the-background)
- [A question before the app opens](#a-question-before-the-app-opens)
- [Terminal commands](#terminal-commands)
- [Use an app elsewhere in the configuration](#use-an-app-elsewhere-in-the-configuration)
- [Build all apps at once](#build-all-apps-at-once)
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
| `flakeRef` | str | `"nixpkgs"` | | Flake that `apps` and `cliApps` are taken from at launch |
| `allowUnfree` | bool | `false` | | Allow unfree packages in `apps` and `cliApps`; they then run with `--impure` |
| `gcRoot` | bool | `false` | | Protect downloaded packages from [garbage collection](#garbage-collection) |
| `keepFor` | null, int or str | `null` | v0.4.0 | Experimental: [protect apps until you have not used them](#keep-apps-as-long-as-you-use-them) for this long: a number of days, or `"12h"`, `"60d"`, `"8w"` |
| `keepCompressed` | list of str | `[ ]` | v0.4.0, NixOS | Experimental: names of apps to keep on disk as [compressed copies](#compressed-copies), so that they start without a network; not for apps given by name only |
| `updates` | `"wait"` or `"background"` | `"wait"` | v0.4.0 | Experimental: wait for an update, or [start the old version and download it behind](#updates-in-the-background) |
| `updatesMaxAge` | int or str | `7` | v0.4.0 | Experimental: how long an old version may still start, written like `keepFor` |
| `openAfterDownload` | `"always"` or `"ask"` | `"always"` | v0.4.0 | Experimental: after a long download, open the app or [ask first](#a-question-before-the-app-opens) |
| `keepDrv` | `"unfree"` or bool | `"unfree"`; v0.4.0: `false` | v0.4.0 | Keep what is needed to [build packages that no cache has](#packages-that-no-cache-has): for unfree packages, for all (`true`) or none (`false`) |
| `confirmDownload` | `"never"`, `"ask"` or `"metered"` | `"never"` | v0.4.0 | [Ask](#when-an-app-may-be-downloaded) before each download, or (experimental) only on a metered connection |
| `minFreeSpaceMb` | int, 0 or more | `0` | v0.4.0 | MiB that must [stay free](#when-an-app-may-be-downloaded) after a download; `0` turns this off |
| `showNotification` | bool | `true` | v0.4.0 | Show [notifications](#notifications) about downloads and failures |
| `notificationDetail` | `"full"` or `"generic"` | `"full"` | v0.4.0 | `"generic"` leaves the app's name and icon out of notifications and dialogs |
| `iconTheme.enable` | bool | `false`; v0.3.0: `true` | | Install the whole [icon theme](#icons) when there are desktop apps |
| `iconTheme.resolve` | bool | `true` | v0.4.0 | Copy [icons](#icons) from the theme into the wrappers |
| `iconTheme.package` | package | `pkgs.papirus-icon-theme` | | Theme to copy icons from |
| `iconTheme.name` | str | `"Papirus-Dark"` | | Theme directory inside that package |
| `cli.enable` | bool | `false` | v0.4.0 | Install the [`deferred-apps` command](cli.md) |
| `launchers.<name>` | package, read-only | the launcher of each app | v0.4.0 | For [other parts of your configuration](#use-an-app-elsewhere-in-the-configuration); you cannot set it |

For each `extraApps.<name>`:

| Option | Type | Default | Needs | Description |
|--------|------|---------|-------|-------------|
| `package` | null or package | `null` | | Package to defer; if `null`, the one from the list the app is in, or else `<name>` is looked up as in `apps` |
| `exe` | null or str | `null` | | File name of the program in the package's `bin` directory; if `null`, the package's `meta.mainProgram`, or else [the package name](#terminal-commands) |
| `desktopName` | null or str | `null` | | Name in the launcher and, with v0.4.0, in notifications; by default from the package's [desktop entry](#desktop-entries), or made from the package name, such as "Obs Studio" or "Gimp" |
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

These override the global option of the same name for one app, and `null` (default) means no override. All need v0.4.0: `keepDrv`, `confirmDownload`, `minFreeSpaceMb`, `showNotification`, `notificationDetail`. Also v0.4.0, and experimental: `keepFor`, `updates`, `updatesMaxAge`, `openAfterDownload`.

## `packages` or `apps`

Use `packages` unless you have a reason not to.

| | `packages`, `cliPackages` | `apps`, `cliApps` |
|---|---|---|
| You write | `[ pkgs.blender ]` | `[ "blender" ]` |
| Version | fixed at evaluation, from your lock file | whatever `flakeRef` points to when you launch |
| Overlays | apply | do not apply |
| Runs at launch | `nix-store -r`, only if the package is missing | `nix build`, to look the package up every time and to download it |
| Time added when already downloaded | roughly 5 ms; v0.4.0: 10 to 20 ms | 0.1 to 0.5 s, first run 1.7 and 3.9 s ([measured](measurements.md#launch-time) with `hello`); unfree packages about 1 s at every start, so better use `packages` for them |
| Unfree packages | `nixpkgs.config.allowUnfree`, checked at evaluation | `programs.deferredApps.allowUnfree`, uses `--impure` |
| Needs `nix-command` and `flakes` enabled at launch | no | with v0.3.0 |
| Download notification | only when it downloads | only when it downloads or the lookup is slow; v0.3.0: every launch, unless `gcRoot` is on and the root exists |
| Works with `keepDrv`, `updates` | yes | no |

Either defer an app or install it normally, not both: the installed one is used. The rebuild warns about that, also if an option such as `programs.firefox.enable` installs it. The Home Manager module only looks at `home.packages`, not at what NixOS installs. Left out are `extraApps` entries that are a second app on purpose: with `flakeRef`, with `createTerminalCommand = false`, or with a `package` under another name.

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

Without a network, it uses the version of the flake that Nix has cached. The automated tests only check this with a simulated Nix; we have not tried it on a real system.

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

If an app is also in `apps`, `packages`, `cliApps` or `cliPackages`, the `extraApps` entry of the same name changes only what it sets. For packages, that is the package's `pname`, which can differ from the attribute: for `pkgs.pinta` it is `Pinta`. If an entry only looks like a listed app, the rebuild warns, or stops if it does not work. With v0.3.0 this works for `apps` only: there, list a package either in `packages` or in `extraApps`. Otherwise it gets two launchers, and evaluation stops if both create the same command.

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

  confirmDownload = "metered";
  minFreeSpaceMb = 2048;
  extraApps.gimp.confirmDownload = "never";  # download this one without a question
};
```

- **`confirmDownload = "ask"`** asks first and names the size: in the terminal, or in a dialog if you started the app from the desktop. The dialog needs `zenity` or `kdialog`, which you have to install yourself. Without them the app is not downloaded.
- **`confirmDownload = "metered"`** (experimental) asks the same question only if the connection is metered, such as a phone hotspot, and otherwise downloads without a question. See [below](#ask-only-on-a-metered-connection).
- **`minFreeSpaceMb`** refuses a download that would leave less free space, in MiB, where the Nix store is. How much a build needs is not known, so for apps that are built on your machine, such as Spotify and Discord, only the space that is free before the build counts.

To find out the size, `confirmDownload` and `minFreeSpaceMb` contact your binary caches before you agree. An app given by name is looked up before the question, too, which can download its flake.

To forbid downloads for a single launch or session, set the environment variable `DEFERRED_APPS_OFFLINE=1`. If an app must work offline, install it normally, or download it ahead of time with [`deferred-apps fetch`](cli.md).

### Ask only on a metered connection

Needs v0.4.0, experimental. With `confirmDownload = "metered"`, the launcher asks NetworkManager, through `busctl` from systemd, if the connection is metered. "Yes" and "yes, guessed" count.

- **It often guesses, and can be wrong.** If it does not notice your hotspot, the app is downloaded without a question. You can tell it, for example with `nmcli connection modify "My phone" connection.metered yes`.
- Without NetworkManager, without `busctl`, or if there is no answer within 2 seconds, the connection counts as not metered.
- The launcher looks once, before the download. It does not notice if you change to a hotspot meanwhile.
- With [`updates = "background"`](#updates-in-the-background), an update is not downloaded over a metered connection. The old version starts, and its notification says why. When the update has been missing for longer than `updatesMaxAge`, the launch asks you.
- `deferred-apps fetch` does not ask.

We have tested this with a stand-in for `busctl`, not on a real hotspot.

## Packages that no cache has

Packages that are in no binary cache, such as Spotify and Discord or packages you changed, are built at first launch. That needs their build recipe, the `.drv` files, and [garbage collection may delete those](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe). `keepDrv` keeps them.

The version after v0.4.0, which is not released yet, does so for unfree packages without any setting. Set it yourself for a free package that you changed, and with v0.4.0 also for unfree ones:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ spotify my-blender ];
  extraApps.my-blender.keepDrv = true;
  # extraApps.spotify.keepDrv = true;   # only needed with v0.4.0
};
```

It adds 12 to 19 MiB for one app and about 20 MiB for several, in thousands of small files. They are part of every system generation, and are copied when you deploy to another computer. If a cache of yours has your unfree packages, `keepDrv = false` saves that. With `keep-outputs = true` in your Nix settings, garbage collection also keeps what was built from these recipes. The vendor's files are still downloaded at first launch and can disappear from the vendor's server.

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

When a download starts, a notification says "Starting {app}..." and "Downloading application (first run only)...". `{app}` becomes the app's name. That is the name in the menu, such as `Obs Studio`, which you can change with [`desktopName`](#desktop-entries); terminal, logs and commands keep `obs-studio`. Then:

- The same notification then shows the size and the progress, and says when the app is ready. After 30 seconds without progress it says that, too, or that Nix is building the app on your computer.
- If a launch fails, a notification names the reason and the log file.
- `showNotification = false` turns all notifications off, also those about failures.
- `notificationDetail = "generic"` leaves out the name and icon of the app, for example because others can see your screen. Logs, the Nix store and network traffic still show it.

v0.3.0 only has the first notification, and for `apps` it appears on every launch.

### A second click, and stopping a download

Needs v0.4.0. If you click the entry in the menu again while the app is downloading, no second copy starts. You get a notification instead:

> **Still downloading: Obs Studio**<br>
> 42% done. It opens by itself when it is ready.<br>
> [Stop]

With [`openAfterDownload = "ask"`](#a-question-before-the-app-opens), it says that the app opens or a notification asks you. If the launcher still waits for your answer to `confirmDownload`, it says that. If only [an update in the background](#updates-in-the-background) is downloading and the old version is gone, your click waits and opens the app. It does the same if the download was started with arguments that may not open a window, such as `blender --version`.

**Stop** ends the download. No window opens, and starts that were waiting for this download end too. What Nix had finished stays until the next garbage collection. The next click starts the download again. Without the button, for example because your desktop does not show it, use [`deferred-apps stop NAME`](cli.md#stop-a-download).

This is only for a click without a file or a link. If you open a file, use a command, or start the app in a terminal, the start waits for the download, and then opens a window of its own. The same is true if the download is for another version, from before a rebuild. [flatnix's recipe mode](flatnix.md) does not have any of this.

We have tested this with the real `notify-send` and a simulated desktop, not on a real one.

### Details

The modules always add `libnotify`, which provides `notify-send`. If the command is missing, the wrapper skips the notification.

GNOME Shell shows no popup for notifications with low urgency, only an entry in the notification list. KDE Plasma shows a popup unless you turned that off for low-priority notifications. So the first notification of a download has normal urgency, like those about failures. The updates with the size and the progress have low urgency, and so has everything about a download that you start in a terminal. We read this in the source of GNOME Shell 51.1 and Plasma and have not tested it on either desktop, also not if the popup stays on the screen when its text changes.

## Garbage collection

By default nothing protects a downloaded app from `nix-collect-garbage`. The next launch downloads it again.

With `gcRoot = true`, the first launch creates a link in `~/.local/share/deferred-apps/gcroots/` (or below `$XDG_DATA_HOME` if you set it) that protects the package. Two things to know:

- **Nothing removes the links for you** when you remove an app from your configuration.
- **With v0.3.0, `packages` do not update the link.** After an update it still points to the old version: the old version keeps using disk space, and the new one is not protected. The download notification for the new version is skipped too. Since v0.4.0, the next launch of the app replaces the link.

`deferred-apps clean --stale` removes the links that have no use any more; see [the command](cli.md#free-space). To clear all of them with any version:

```bash
rm -rf ~/.local/share/deferred-apps/gcroots/
nix-collect-garbage
```

The next launch creates a new link.

## Keep apps as long as you use them

Needs v0.4.0, experimental. `gcRoot` keeps an app forever, and without it every garbage collection removes the app. `keepFor` is in between: it protects a downloaded app until you have not started it for the given time.

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp krita ];
  keepFor = "60d";                  # hours, days or weeks: "12h", "60d", "8w"; or a number of days
  extraApps.gimp.gcRoot = true;     # keep this one forever
  extraApps.krita.gcRoot = false;   # do not protect this one
};
```

- It uses the same link as [`gcRoot`](#garbage-collection). Every launch sets the date of that link to now. There is no other record of when you use an app. `deferred-apps fetch` renews it too, except with `--updates`, and `deferred-apps status` shows how long an app is still protected.
- A systemd user timer, `deferred-apps-keep-for` (with Home Manager `deferred-apps-keep-for-home`), looks once a day, and a few minutes after you log in. It removes links that are older than the limit. It only touches links into the Nix store with the names of your apps with `keepFor`, in that one directory.
- When you turn `keepFor` on, the time starts at the first run of the timer, not at the date of an older link.
- That does not free space by itself. The next garbage collection does, for example the one from `nix.gc.automatic`.
- The time counts from the last *start*. An app that has been open for longer than that keeps running, but Nix may remove parts of it that it has not loaded yet.
- `gcRoot = true` and `keepFor` contradict each other, so setting both globally, or both for the same app, stops the evaluation. If an app sets one of them, that wins over both global settings.
- When you remove an app from your configuration, the timer no longer looks after its link. `deferred-apps clean --stale` removes it.
- It has no effect for users who download with [`systemFetch`](selinux.md): their apps are only protected with `gcRoot = true`. The rebuild warns about it.
- On NixOS, the timer looks below `$XDG_DATA_HOME` only if the systemd user session knows that variable, and otherwise in `~/.local/share`. If it looks in the wrong place, apps stay protected.

## Compressed copies

Needs v0.4.0 and NixOS. Experimental: automated tests run it in a virtual machine with small test programs, and nobody has used it on a real desktop yet. **Only useful for an app that you rarely open but may need without a network.** Otherwise, defer it as usual or install it normally: once you open the app, you have both copies until the next garbage collection.

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ gimp blender ];
  keepCompressed = [ "gimp" ];
};
```

After the rebuild, a service downloads the archives of the app, as your binary cache has them, and does not unpack them. The first launch unpacks them, without a network. After a garbage collection, the next launch unpacks them again.

On a system that already had a desktop and many apps, this took:

| | Compressed copy | Installed normally | First launch: unpacking |
|---|--:|--:|--:|
| GIMP 3.2.8 | 99 MB | 438 MB | 3 s |
| LibreOffice 26.8.3.1 | 350 MB | 1,804 MB | 16 to 22 s |

See [how we measured](measurements.md#compressed-copies).

**When it does not save space:**

- **While the app is unpacked**, you have the normal size and the copy. So this only helps if you collect garbage regularly, for example with `nix.gc.automatic`, and rarely open the app. With `gcRoot = true` or `keepFor`, the app stays unpacked and the copy is mostly wasted.
- **On a file system that compresses**, such as btrfs or ZFS, a normal installation is smaller too. We estimate 174 MB instead of 438 MB for GIMP with zstd on btrfs.
- An app that you open often should be installed normally.

**What it does not work for:**

- apps by name only (`apps`, `cliApps`): the rebuild stops with an error
- packages that no binary cache has, such as most unfree ones and those you changed, and packages without a signature that your system trusts. The service says so, and the app is downloaded or built at the first launch as usual.
- binary caches with other addresses than `https://`, `http://` and `file://`, for example `s3://`
- Home Manager. The service needs its own system user, so the option only exists in the NixOS module and for the apps listed there.
- [flatnix's recipe mode](flatnix.md): the rebuild stops with an error
- users who download with [`systemFetch`](selinux.md): that service does not use the copies

**Good to know:**

- The rebuild does not wait for the download. `systemctl status deferred-apps-compressed` shows how far it is, and `deferred-apps status` which copies are ready. Without a network, the service tries again after 15 seconds and then less often, at least every 15 minutes. It continues interrupted downloads. If a file arrives damaged three times, it gives up on that app. It tries again after the next rebuild or start of the computer, at the weekly check, and after a launch that could not unpack a copy. Until it is done, a launch downloads as usual.
- It downloads as soon as there is a network, also over a metered connection. `confirmDownload` and `DEFERRED_APPS_OFFLINE` are about downloads by launches, so they stop neither the service nor the unpacking. `minFreeSpaceMb` counts for both.
- Paths that your system contains anyway are not stored again. A GC root keeps them until the service has adapted the copies to a new system, so an old library can stay a little longer after an update.
- An update of the app is downloaded after the rebuild, also if you never open it. The copy of the old version is deleted when the new one is complete, or when the service gives up on the new one, because no binary cache has it undamaged and with a trusted signature. After a rollback, the copy of the older version is downloaded again.
- The service runs as the system user `deferred-apps-compressed`, not as root. This user is added to those that may connect to the Nix daemon. It also gets a copy of the netrc file with the passwords for private binary caches (`nix.settings.netrc-file`, by default `/etc/nix/netrc`), if there is one.
- The service reads all copies about once a week, and soon after a launch could not unpack one, but at most every ten minutes. Damaged ones are downloaded again. For this, every user can write to the FIFO `/run/deferred-apps-compressed-check`. It stores nothing, and what is written is not used.
- The copies are in `/var/lib/deferred-apps-compressed`. Only root and that system user can change them, and Nix checks the signatures when it unpacks. Launchers and the Nix daemon use a read-only view of them, `/run/deferred-apps-compressed`, so that the daemon, which runs as root, cannot be made to write there or to follow links. This needs Linux 5.14 or later. `nix.settings.trusted-substituters` gets this view, so that every user may unpack from it. Nix does not use it by itself.
- Removing a name deletes its copy at the next switch. Remove all names before you remove the module or set `enable = false`. Otherwise delete `/var/lib/deferred-apps-compressed` yourself.

If you only need an app for one trip, `deferred-apps fetch gimp` is simpler. It takes the normal space, and only until the next garbage collection unless you set `gcRoot = true` or `keepFor`.

## Updates in the background

Needs v0.4.0, experimental, and only for `packages`, `cliPackages` and `extraApps.<name>.package`; for apps given by name it has no effect. After an update of your system, the next launch of an app normally waits until the new version is downloaded. With `updates = "background"` the version that you used last starts at once, and the new one is downloaded behind it:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ libreoffice blender firefox ];
  updates = "background";
  keepFor = "60d";                      # or the old version is gone after a garbage collection
  extraApps.firefox.updates = "wait";   # see below
};
```

**A notification says so** before the old version starts, and names both versions:

> **Old version opened: Libreoffice 26.8.2**<br>
> The update to 26.8.3 is downloading. It opens next time.

The size and the progress are added to this text. At the end comes a new notification, one of these:

> **Libreoffice 26.8.3 is ready**<br>
> Close and open it again to use it.

> **The update of Libreoffice could not be downloaded**<br>
> You are still using 26.8.2. Could not download Libreoffice: no network connection to the server.

After a failure, the next launch says "The update to 26.8.3 is downloading again. The last attempt failed:" and the reason. In a terminal, the first message is also printed before the app starts. If only something else in the package changed, it says "An update with the same version number is downloading". If the download of another version is still running, the wanted one follows at a later start, and the notification says that. With `notificationDetail = "generic"` the name and the versions are left out.

These notifications have normal urgency, so that GNOME shows them as a popup; only the progress is quiet. If there is no terminal and a notification cannot be sent, because `notify-send` is missing, nobody answers it or `showNotification` is off, the old version does **not** start and the launch waits. This includes a desktop that was started from a text console without a notification service.

**The launcher cannot know whether you see the notification.** "Do not disturb" hides it, and then nothing on the screen says that the version is old. If you work like that, leave `updates` on `"wait"`, or look at `deferred-apps status`.

**Leave browsers and mail programs on `"wait"`.** They open content from strangers, and the update may close a security hole.

When the launch waits for the download as with `"wait"`:

- The old version is gone, for example after a garbage collection, or you have not started the app since you turned the option on.
- The update has been missing for longer than `updatesMaxAge`, 7 days by default, counted from the first launch after the update. A newer update does not start this time again. **From then on, the app does not start without a network**, although the old version is still there: the notification says "Updating Libreoffice before it opens" and since when the update has been missing. For a longer time offline, set `updatesMaxAge` higher, for example `"8w"`.
- You went back to an older system generation. The newer version does not start in its place. (One case is not recognised: the older build has the same version number, and you have never started it.)
- `confirmDownload = "ask"`: you are asked first, then it waits. `"metered"` does not do that, see the next paragraph.

With `DEFERRED_APPS_OFFLINE=1`, or if `confirmDownload` is `"metered"` and the connection is, nothing is downloaded, and the old version starts with a message that says so. If `minFreeSpaceMb` forbids the download, a notification follows.

Closing the app or the terminal does not stop the download; [`deferred-apps stop NAME`](cli.md#stop-a-download) does, and logging out can. Then the next launch starts it again. `deferred-apps status` shows which version is in use, for how long the update has been missing, and if the last download failed. For all this, the launcher keeps the last versions and the time of the first launch after an update in `~/.local/state/deferred-apps/updates/`. With `keepFor` or `gcRoot`, both versions are protected until the new one has started, so they take up space together.

Not supported in [flatnix's recipe mode](flatnix.md), which stops with an error. We have tested this with small programs in a virtual machine, not yet on a real desktop.

## A question before the app opens

Needs v0.4.0, experimental. A large app can take minutes to download, and you do something else meanwhile. Then its window opens and can take your keyboard in the middle of a sentence. With `openAfterDownload = "ask"`, a notification tells you instead:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ libreoffice blender ];
  openAfterDownload = "ask";
  extraApps.blender.openAfterDownload = "always";   # open this one right away
};
```

> **Libreoffice is ready**<br>
> Open it when it suits you.<br>
> [Open]

**Open**, or a click on the text, starts the app with the files you opened it with. If the desktop supports it, the window comes to the front.

If you close the notification, or do nothing for 30 minutes, the app does not start. After the 30 minutes, a notification without a button takes the place of the question. The app is downloaded, so your next click opens it at once. A new click while the notification is there does the same and removes the notification. Then only what you clicked last is opened.

The app still opens by itself:

- if no more than 45 seconds have passed since your click, or since you agreed to the download (`confirmDownload`)
- if it was started in a terminal, and always if it is in `cliPackages` or `cliApps`
- if the desktop has no buttons in notifications, or `showNotification` is off

The launcher only asks after a download that it had to wait for. While the question is open, garbage collection does not remove the app, also without `gcRoot`.

The notification has normal urgency. In GNOME it moves to the notification list after some seconds, and the button still works there. "Do not disturb" hides it. We read this in the source of GNOME Shell and Plasma, and tested the launcher with the real `notify-send` and a simulated desktop, not on a real one. [flatnix's recipe mode](flatnix.md) does not support this option and stops with an error.

## Terminal commands

The command is the program's name in lower case: `obs-studio` gives `obs`. A name with capital letters also works as it is, such as `Telegram`. If two apps would create the same command, evaluation stops with an error that names them; set `createTerminalCommand = false` for one of them. If a package is also installed in the normal way, that one wins over its wrapper.

Each package gets one command. The name comes from the package's `meta.mainProgram`; if that is not set, the package name is used, which can be wrong. Nothing warns you during the rebuild, and the launch fails after the download. The error then lists the programs that the package has. `android-tools` is such a package: it contains `adb` and `fastboot`, but no program called `android-tools`. Name the programs you want instead of listing the package in `packages`:

```nix
programs.deferredApps.extraApps = {
  adb = { package = pkgs.android-tools; exe = "adb"; };
  fastboot = { package = pkgs.android-tools; exe = "fastboot"; };
};
```

These also get launcher entries. `cliOnly = true` leaves those out.

## Use an app elsewhere in the configuration

Needs v0.4.0. If you write `${pkgs.blender}` somewhere in your configuration, Blender becomes part of your system and is downloaded with the rebuild. `config.programs.deferredApps.launchers.<name>` is the launcher instead, and the app stays deferred:

- `lib.getExe launchers.blender` is the program to start. This also works for apps with `createTerminalCommand = false`.
- `launchers.blender.deferred.desktopId` is the name of the desktop file, here `"blender.desktop"`.

`<name>` is the name in `apps`, `cliApps` or `extraApps`, and for a package its `pname`: `launchers.Pinta` for `pkgs.pinta`. With a wrong name, evaluation stops with "attribute missing", and Nix suggests similar names. You can read `launchers`, but not set it. It also works while `enable` is `false`, but then only what uses a launcher gets it: there is no menu entry and no command.

**With [flatnix](flatnix.md), an app that is started through `launchers` runs without a sandbox**, unless you use flatnix's recipe mode. That is so even if the launcher in the menu does not start at all.

We have tested the generated files of the examples, and a systemd user service in a virtual machine, but no login to a real desktop.

### Start an app at login

On NixOS, for all users:

```nix
{ config, lib, pkgs, ... }:

let
  signal = config.programs.deferredApps.launchers.signal-desktop;
in
{
  programs.deferredApps = {
    enable = true;
    packages = [ pkgs.signal-desktop ];
  };

  environment.etc."xdg/autostart/signal-desktop.desktop".source =
    "${signal}/share/applications/${signal.deferred.desktopId}";
}
```

With Home Manager, replace the last part:

```nix
xdg.autostart = {
  enable = true;
  entries = [ "${signal}/share/applications/${signal.deferred.desktopId}" ];
};
```

**An app that starts at login also downloads at login**, the first time and after each update. If the network is not up yet, the launch fails and a notification says so. If the app must be there at every login, install it normally. The experimental [`updates = "background"`](#updates-in-the-background) helps after an update: the old version starts at once. It does not help with the first download.

If you need arguments, or want systemd to look after the app, write a user service. On NixOS:

```nix
systemd.user.services.signal = {
  description = "Signal";
  wantedBy = [ "graphical-session.target" ];
  partOf = [ "graphical-session.target" ];
  after = [ "graphical-session.target" ];
  path = [ "/run/current-system/sw" ];
  serviceConfig = {
    ExecStart = "${lib.getExe signal} --start-in-tray";
    # Closing the app does not stop the download of an update
    ExitType = "cgroup";
  };
};
```

Do not leave out `path`: NixOS gives services a short `PATH` without Nix, and the launcher needs `nix-store` and `notify-send`. Not every desktop starts `graphical-session.target`; if yours does not, use the desktop file.

### Default app for a file type

```nix
{ config, pkgs, ... }:

{
  programs.deferredApps = {
    enable = true;
    packages = [ pkgs.blender ];
    extraApps.blender.mimeTypes = [ "application/x-blender" ];
  };

  # With Home Manager: xdg.mimeApps = { enable = true; defaultApplications = ...; };
  xdg.mime.defaultApplications."application/x-blender" =
    config.programs.deferredApps.launchers.blender.deferred.desktopId;
}
```

The value is the name of the launcher's desktop file, which can differ from the one of the real app. Set `mimeTypes` as well, unless [the types are taken over from the package](#desktop-entries): some programs ignore a default app that does not list the type. Opening such a file can start the download.

## Build all apps at once

Needs v0.4.0. A rebuild does not notice if an app cannot be downloaded or built. On NixOS, `system.build.deferredApps` downloads or builds the real apps behind all launchers, when you ask for it:

```bash
# Show what would be downloaded and what would be built on this machine
nix build --dry-run .#nixosConfigurations.myhost.config.system.build.deferredApps

# Do it. --keep-going also tries the rest after a failure
nix build --keep-going .#nixosConfigurations.myhost.config.system.build.deferredApps
```

Without flakes: `nix-build '<nixpkgs/nixos>' -A config.system.build.deferredApps`.

- **The dry run before a switch** shows which apps no cache has, under "will be built". `deferred-apps-packages` is always in that list: it is only a directory of links. What is in your store already is not listed. The dry run does not find a file that a vendor has removed; the real build does, unless the file is still in your store.
- **It contains** the apps in `packages`, `cliPackages` and `extraApps.<name>.package`, each with the output that its launcher runs, and the [folders](deferred-folders.md) in `paths`. Apps that are configured by name only are missing, because their version is not known before the launch. A warning lists them.
- **It needs the disk space of all apps.** The link `result` protects them from garbage collection until you delete it.

Your system does not refer to this build, so a rebuild never downloads it, and nothing changes on the machine that uses the system. The target only exists with `programs.deferredApps.enable = true`. On a host without that, the build stops with "attribute 'deferredApps' not found".

**With CI or a home server**, build it there and put the result in a binary cache of your own. Your computers then download the apps that they would have to build otherwise. They must use that cache and have the same configuration and `flake.lock`.

Apps that were built locally have no signature, and other computers refuse them. So create a key once, and sign the apps before you copy them:

```bash
# Once. Keep the first file secret
nix-store --generate-binary-cache-key homeserver-1 cache-key.secret cache-key.public

apps=.#nixosConfigurations.myhost.config.system.build.deferredApps
nix build "$apps"
nix store sign --recursive --key-file cache-key.secret "$apps"
nix copy --to ssh://homeserver "$apps"
```

Add the content of `cache-key.public` to `nix.settings.trusted-public-keys` on your computers and on the server. You do not need `nix store sign` if the cache server signs what it serves, as nix-serve and harmonia can. We have tested the signature with a cache in a local folder, not over SSH.

**Do not put unfree apps in a public cache.** Most of their licenses do not allow you to pass them on. The build contains the unfree apps of your configuration, so use a private cache, or leave them out of the configuration that CI builds.

### With Home Manager

Home Manager has no `system.build`, and on NixOS the build above does not contain the apps of your Home Manager users. Build them with an output of your flake. This is for the [standalone](home-manager.md#standalone) version:

```nix
packages.x86_64-linux.my-deferred-apps =
  let
    pkgs = nixpkgs.legacyPackages.x86_64-linux;
    inherit (nixpkgs) lib;
    inherit (self.homeConfigurations.myuser.config.programs.deferredApps) launchers;
    # Apps that are configured by name only have no package
    withPackage = lib.filterAttrs (_: app: app.deferred.package != null) launchers;
  in
  pkgs.linkFarm "my-deferred-apps" (
    lib.mapAttrs (_: app: lib.getBin app.deferred.package) withPackage
  );
```

Add `self` to the arguments of `outputs`, then run `nix build .#my-deferred-apps`, also with `--dry-run`. With Home Manager as a NixOS module, use `self.nixosConfigurations.myhost.config.home-manager.users.myuser.programs.deferredApps`. In [flatnix's recipe mode](flatnix.md), this leaves out further outputs that the sandbox of an app may need.

## What the modules change

| | NixOS | Home Manager |
|---|---|---|
| Wrappers, `libnotify`, the optional theme and command go to | `environment.systemPackages` | `home.packages` |
| Also sets | `environment.pathsToLink` for applications, icons and `/share/deferred-apps` | links to the [manifests](cli.md#how-it-finds-apps) below `xdg.dataFile`, only with `home-manager.useUserPackages` |
| Can be built, but is not part of the system (v0.4.0) | [`system.build.deferredApps`](#build-all-apps-at-once) | |
| With `keepFor` (v0.4.0) | the systemd user timer and service `deferred-apps-keep-for`, for all users | `deferred-apps-keep-for-home`, for you |
| With `keepCompressed` (v0.4.0) | the systemd service, timer and socket `deferred-apps-compressed`, the mount `/run/deferred-apps-compressed`, a system user and group with the same name, which `extra-allowed-users` lets use the Nix daemon, and `nix.settings.trusted-substituters` | not available |
| `GTK_ICON_THEME` (v0.3.0 only, with `iconTheme.enable`) | in `environment.variables` | in `home.sessionVariables` |
