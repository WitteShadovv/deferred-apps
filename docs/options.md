# Options

All options are under `programs.deferredApps`. They are the same for NixOS and Home Manager unless noted.

Some options have their own page:

- [`flatnix.*`](flatnix.md) starts apps in the flatnix sandbox, or [asks you first](flatnix.md#ask-at-the-first-launch)
- [`paths` and `pathSettings.*`](deferred-folders.md) make folders that download themselves (NixOS)
- [`systemFetch.*` and `silenceConfinedLoginWarning`](selinux.md) are for users without Nix access (NixOS)

## All options

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enable` | bool | `false` | Turn the module on |
| `packages` | list of package | `[ ]` | Packages to defer |
| `apps` | list of str | `[ ]` | Package names to defer, [looked up at every launch](#packages-or-apps) |
| `cliPackages` | list of package | `[ ]` | Like `packages` but without menu entry and icon |
| `cliApps` | list of str | `[ ]` | Like `apps` but without menu entry and icon |
| `extraApps` | attrs | `{ }` | [Settings for single apps](#per-app-settings) |
| `flakeRef` | str | `"nixpkgs"` | Flake for `apps` and `cliApps` |
| `allowUnfree` | bool | `false` | Allow unfree packages in `apps` and `cliApps` |
| `gcRoot` | bool | `false` | [Keep downloaded apps](#garbage-collection) until you remove them |
| `keepFor` | null, int or str | `null` | [Keep apps until you have not used them](#keep-apps-as-long-as-you-use-them) for this long |
| `keepCompressed` | list of str | `[ ]` | Apps to keep as [compressed copies](#compressed-copies) (NixOS) |
| `updates` | `"wait"` or `"background"` | `"wait"` | Wait for updates or [download them in the background](#updates-in-the-background) |
| `updatesMaxAge` | int or str | `7` | How long an old version may still start |
| `openAfterDownload` | `"always"` or `"ask"` | `"always"` | Open the app after a long download or [ask first](#a-question-before-the-app-opens) |
| `keepDrv` | bool or `"unfree"` | `"unfree"` | Keep the [build recipes](#packages-that-no-cache-has) of all, no or only unfree packages |
| `confirmDownload` | `"never"`, `"ask"` or `"metered"` | `"never"` | [Ask before a download](#when-an-app-may-be-downloaded) |
| `minFreeSpaceMb` | int | `0` | MiB that must [stay free](#when-an-app-may-be-downloaded) after a download. `0` turns this off |
| `showNotification` | bool | `true` | Show [notifications](#notifications) |
| `notificationDetail` | `"full"` or `"generic"` | `"full"` | `"generic"` hides the name and icon of the app |
| `iconTheme.enable` | bool | `false` | Install the whole [icon theme](#icons) |
| `iconTheme.resolve` | bool | `true` | Copy icons from the theme into the launchers |
| `iconTheme.package` | package | `pkgs.papirus-icon-theme` | Theme to copy icons from |
| `iconTheme.name` | str | `"Papirus-Dark"` | Directory of the theme in that package |
| `cli.enable` | bool | `false` | Install the [`deferred-apps` command](cli.md) |
| `search.enable` | bool | `false` | [Search for apps](../search/README.md) in GNOME, KRunner and Noctalia, and start them without a rebuild. Turns on `security.flatnix.imperativeRun.enable` if you use flatnix |
| `search.openUnknownFiles` | bool | `false` | Suggest apps for [files that no app opens](../search/README.md#files-that-no-app-opens). Needs `search.enable` |
| `launchers.<name>` | package, read-only | | The launcher of an app for [other parts of your configuration](#use-an-app-elsewhere-in-the-configuration) |

`keepFor` and `updatesMaxAge` take a number of days or a string like `"12h"`, `"60d"` or `"8w"`.

Options of `extraApps.<name>`:

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `package` | null or package | `null` | Package to defer. If `null` it comes from the list the app is in, or `<name>` is looked up as in `apps` |
| `exe` | null or str | `null` | [Program to start](#terminal-commands) from the `bin` directory of the package |
| `desktopName` | null or str | `null` | Name in the menu and in notifications |
| `description` | null or str | `null` | Description in the menu |
| `icon` | null, str or path | `null` | Icon name or image file |
| `categories` | list of str | `[ "Utility" ]` | Menu categories. If not set, those of the package are used when [known](#desktop-entries) |
| `mimeTypes` | null or list of str | `null` | File types and URL schemes the app opens |
| `keywords` | null or list of str | `null` | Search words for the menu |
| `actions` | null or attrs | `null` | Entries of the right-click menu, each with `name` and `args` |
| `startupWMClass` | null or str | `null` | Window class of the app |
| `desktopId` | null or str | `null` | Name of the `.desktop` file. Defaults to the name of the app |
| `createTerminalCommand` | bool | `true` | Create the terminal command |
| `cliOnly` | null or bool | `null` | No menu entry and icon. `null` means `true` for apps in `cliPackages` and `cliApps` |
| `flakeRef` | null or str | `null` | Overrides the global option. Ignored with `package` |
| `allowUnfree` | null or bool | `null` | Overrides the global option. Ignored with `package` |

You can also set these for a single app: `gcRoot`, `keepFor`, `updates`, `updatesMaxAge`, `openAfterDownload`, `keepDrv`, `confirmDownload`, `minFreeSpaceMb`, `showNotification` and `notificationDetail`. The default `null` uses the global option.

## `packages` or `apps`

Use `packages` if you can.

| | `packages`, `cliPackages` | `apps`, `cliApps` |
|---|---|---|
| You write | `[ pkgs.blender ]` | `[ "blender" ]` |
| Version | from your lock file | from `flakeRef` at launch |
| Your overlays | apply | do not apply |
| Start of a downloaded app | runs directly | looks the package up first |
| Unfree packages | `nixpkgs.config.allowUnfree` | `programs.deferredApps.allowUnfree`, runs Nix with `--impure` |
| `keepDrv`, `updates`, `keepCompressed` | yes | no |

The lookup [takes up to half a second](measurements.md#launch-time) and longer for unfree packages. Without a network it uses the version of the flake that Nix has cached.

```nix
programs.deferredApps = {
  enable = true;
  apps = [ "obs-studio" "python313Packages.numpy" "spotify" ];
  flakeRef = "github:NixOS/nixpkgs/nixos-26.11";  # use a commit to fix the version
  allowUnfree = true;
};
```

The default `flakeRef` comes from the flake registry. On NixOS with flakes that is usually the nixpkgs of your system.

Don't defer an app that is also installed normally. The installed one is used and the rebuild warns you. This also happens if an option like `programs.firefox.enable` installs it.

## Per-app settings

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp ];

  extraApps = {
    # Change an app from the list
    gimp.categories = [ "Graphics" ];

    # Add an app under a name of your own
    my-obs = {
      package = pkgs.obs-studio;
      desktopName = "OBS (recording)";
      createTerminalCommand = false;
    };

    # Without `package` the name is looked up as in `apps`
    krita.desktopName = "Krita (painting)";
  };
};
```

To give several apps the same settings, list their names once:

```nix
{ lib, pkgs, ... }:

{
  programs.deferredApps = {
    enable = true;
    packages = with pkgs; [ blender inkscape krita ];
    extraApps = lib.genAttrs [ "inkscape" "krita" ] (_: {
      keepFor = "60d";
      confirmDownload = "metered";
    });
  };
}
```

To change an app from `packages` or `cliPackages`, use its `pname`. It can differ from the attribute name. For `pkgs.pinta` it is `Pinta`. The rebuild warns or stops if a name looks wrong.

## Desktop entries

The launcher takes over the name, categories, file types, search words, right-click actions and window class of the app. It knows them for more than 2,200 apps in nixpkgs, from the definition of the package or from a list that comes with Deferred Apps. More than 600 of the apps in the list have file types.

For other apps you can set them yourself, and you can change what was taken over. Without `mimeTypes` the app does not appear under "Open with". Without `categories` it goes into "Utility", which many menus call "Accessories".

```nix
programs.deferredApps.extraApps = {
  gimp = {
    desktopName = "GIMP";
    categories = [ "Graphics" ];
    mimeTypes = [ "image/png" "image/jpeg" "image/x-xcf" ];
    keywords = [ "photo" ];
  };
  blender.actions.factory-startup = {
    name = "Start with default settings";
    args = [ "--factory-startup" ];
  };
};
```

Opening a file can start a download just like a click. The launcher is listed under "Open with" for the file types from the list. It only opens a file by itself if no installed app names that type. An app that only names a more general type does not count. For example, a deferred Calibre opens `.epub` files even if an installed archive manager opens `.zip` files. Text files are left out.

Log in again after the first rebuild with this version. With Home Manager this needs a shell that Home Manager manages, such as `programs.bash.enable = true`, because the shell loads the variable `XDG_DATA_DIRS`.

File types that you set in `mimeTypes` or that nixpkgs defines go into the normal menu entry. There the launcher is equal to installed apps. Set `mimeTypes = [ ]` to remove all file types of an app.

With flatnix, launchers do not get file types from the list.

Desktops find the icon of a window by the ID of the app. The launchers know it for about 1,300 apps in nixpkgs. If a window still shows a generic icon or a second dock item, set `startupWMClass` to its window class or `desktopId` to the ID of the real app.

## When an app may be downloaded

These options only matter if an app is missing. Downloaded apps always start.

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender obs-studio gimp ];

  confirmDownload = "metered";
  minFreeSpaceMb = 2048;
  extraApps.gimp.confirmDownload = "never";
};
```

`confirmDownload = "ask"` shows the size and asks before each download. It asks in the terminal, or in a dialog if you started the app from the menu. The dialog needs `zenity` or `kdialog`, which you have to install. Without them the app is not downloaded.

`minFreeSpaceMb` refuses a download that would leave less free space on the disk with the Nix store. Nix does not know how much space a build needs. For apps that are built on your machine only the free space before the build counts.

Both options contact your binary caches to find out the size before you agree.

To forbid downloads for one launch or session, set the environment variable `DEFERRED_APPS_OFFLINE=1`.

### Ask only on a metered connection

`confirmDownload = "metered"` only asks if NetworkManager reports a metered connection, for example a phone hotspot. NetworkManager often guesses this. You can tell it:

```bash
nmcli connection modify "My phone" connection.metered yes
```

Without NetworkManager it never asks. `deferred-apps fetch` does not ask either.

## Packages that no cache has

Unfree packages and packages you changed are in no public binary cache. They are built on your machine at the first launch. This needs their build recipes (`.drv` files), which [garbage collection can delete](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe).

`keepDrv` keeps the recipes. By default it does this for unfree packages. Set it yourself for a free package that you changed:

```nix
programs.deferredApps.extraApps.my-blender = {
  package = pkgs.blender.override { jackaudioSupport = true; };
  keepDrv = true;
};
```

The recipes take about 20 MiB and are part of your system. If you have a cache with your unfree packages, you can set `keepDrv = false`. You also need this to build an [ISO or disk image](limits.md#iso-files-and-disk-images-need-keepdrv--false).

The files of the vendor are still downloaded at the first launch.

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
    packages = [ pkgs-unstable.spotify ];
  };
}
```

Pass `inputs` to your modules, for example with `specialArgs = { inherit inputs; };`.

## Icons

Each launcher contains a copy of its icon from Papirus, so it works with any desktop theme. If the theme has no icon for an app, the build prints a warning. You can use your own image:

```nix
programs.deferredApps.extraApps.gimp.icon = ./gimp.svg;
```

Use `iconTheme.name = "Papirus-Light"` to take the icons from another variant.

`iconTheme.enable` also installs the whole theme for the rest of your desktop. This adds [about 1 GB](measurements.md#icon-theme). You still have to select the theme in your desktop settings.

Building the launchers downloads the source of Papirus, about 30 MB. With `iconTheme.resolve = false` no theme is needed. The icon then has to be in the theme of your desktop.

## Notifications

A notification shows the size and progress of a download and tells you when the app is ready. If a launch fails, it shows the reason and the path of the log file.

- `showNotification = false` turns all notifications off, including those about failures.
- `notificationDetail = "generic"` hides the name and icon of the app, for example if others can see your screen. Logs still contain the name.

### A second click, and stopping a download

If you click the menu entry again during a download, no second copy starts. You get this notification:

> **Still downloading: Obs Studio**<br>
> 42% done. It opens by itself when it is ready.<br>
> [Stop]

"Stop" ends the download. If your desktop shows no button, use [`deferred-apps stop NAME`](cli.md#stop-a-download). The next click starts the download again.

This only works for a click without a file. If you open a file or use a command during the download, it waits and then opens its own window.

## Garbage collection

By default garbage collection removes downloaded apps. The next launch downloads them again.

With `gcRoot = true` the first launch creates a link in `~/.local/share/deferred-apps/gcroots/` that protects the app. After an update the next launch replaces the link.

The link stays when you remove the app from your configuration. To remove old links, run [`deferred-apps clean --stale`](cli.md#free-space). To remove all of them:

```bash
rm -rf ~/.local/share/deferred-apps/gcroots/
nix-collect-garbage
```

## Keep apps as long as you use them

`keepFor` protects an app until you have not started it for the given time:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ blender gimp krita ];
  keepFor = "60d";
  extraApps.gimp.gcRoot = true;     # keep this one forever
  extraApps.krita.gcRoot = false;   # do not protect this one
};
```

Every launch renews the date of the link described above. A systemd user timer removes old links once a day. The space is free after the next garbage collection, so turn on `nix.gc.automatic` or run it yourself.

- Set either `gcRoot = true` or `keepFor`, not both. An app that sets one of them ignores both global options.
- The time counts from the last start. If an app stays open for longer than that, garbage collection can remove files it still needs.
- It has no effect for users who download with [`systemFetch`](selinux.md).

## Compressed copies

NixOS only. `keepCompressed` is for apps that you rarely open but may need offline:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ gimp blender ];
  keepCompressed = [ "gimp" ];
};
```

After a rebuild a service downloads the compressed archives of the app in the background. The first launch unpacks them without a network. GIMP takes 99 MB compressed and 438 MB installed ([more numbers](measurements.md#compressed-copies)).

An unpacked app takes its normal space in addition to the copy. You only save space if garbage collection runs regularly. `gcRoot` and `keepFor` keep the app unpacked.

It does not work for:

- apps from `apps` and `cliApps`
- packages that are in no binary cache or have no trusted signature, such as most unfree ones
- binary caches with addresses other than `https://`, `http://` and `file://`
- apps in [flatnix's recipe mode](flatnix.md)
- users who download with [`systemFetch`](selinux.md)

`systemctl status deferred-apps-compressed` shows the progress and `deferred-apps status` shows which copies are ready. The service also downloads on metered connections. It respects `minFreeSpaceMb` but not `confirmDownload`. Updates of these apps are downloaded after every rebuild, even if you never open them. The copies are checked weekly and damaged ones are downloaded again.

The copies are in `/var/lib/deferred-apps-compressed`. This needs Linux 5.14 or later. Before you remove the module or set `enable = false`, set `keepCompressed = [ ]` and rebuild once. This deletes the copies.

## Updates in the background

After an update of your system, an app normally waits until its new version is downloaded. With `updates = "background"` the version you used last starts right away and the new one downloads in the meantime:

```nix
programs.deferredApps = {
  enable = true;
  packages = with pkgs; [ libreoffice blender firefox ];
  updates = "background";
  keepFor = "60d";                      # keeps the old version from being collected
  extraApps.firefox.updates = "wait";
};
```

A notification tells you each time an old version starts:

> **Old version opened: Libreoffice 26.8.2**<br>
> The update to 26.8.3 is downloading. It opens next time.

Leave browsers and mail programs on `"wait"`, because updates often close security holes.

The app still waits for the download if:

- the old version is gone or you have not started the app since you turned the option on
- the update has been missing for longer than `updatesMaxAge`, counted from the first launch after the update
- you went back to an older system generation
- no notification can be shown and the app was not started in a terminal
- `confirmDownload` is `"ask"`

After `updatesMaxAge` the app does not start without a network. Set it higher if you are offline for longer.

On a metered connection with `confirmDownload = "metered"`, or with `DEFERRED_APPS_OFFLINE=1`, the old version starts and nothing is downloaded.

Closing the app does not stop the download. Use [`deferred-apps stop NAME`](cli.md#stop-a-download) for that.

This has no effect on `apps` and `cliApps`. It does not work in [flatnix's recipe mode](flatnix.md).

## A question before the app opens

A large app can take minutes to download. When it opens, its window can take the keyboard while you type somewhere else. With `openAfterDownload = "ask"` you get a notification with an Open button instead:

> **Libreoffice is ready**<br>
> Open it when it suits you.<br>
> [Open]

If you close the notification or wait 30 minutes, the app does not start. It is downloaded, so your next click opens it at once.

The app still opens by itself if:

- the download took no more than 45 seconds
- you started it in a terminal or it is a command-line app
- your desktop has no buttons in notifications or `showNotification` is off

This does not work in [flatnix's recipe mode](flatnix.md).

## Terminal commands

Each package gets one command. It is the name of the program in lower case, so `obs-studio` gives `obs`. Names with capital letters like `Telegram` also work as they are.

The name comes from `meta.mainProgram` of the package, or from the package name if that is not set. If it is wrong, the first launch fails and lists the programs in the package. Set `exe` to the right one:

```nix
programs.deferredApps.extraApps = {
  adb = { package = pkgs.android-tools; exe = "adb"; cliOnly = true; };
  fastboot = { package = pkgs.android-tools; exe = "fastboot"; cliOnly = true; };
  dig = { package = pkgs.bind.dnsutils; exe = "dig"; cliOnly = true; };  # another output
};
```

If two apps would create the same command, the rebuild stops with an error. Set `createTerminalCommand = false` for one of them.

## Use an app elsewhere in the configuration

`${pkgs.blender}` in your configuration would install Blender with the rebuild. Use its launcher to keep it deferred:

- `lib.getExe config.programs.deferredApps.launchers.blender` is the program to start.
- `config.programs.deferredApps.launchers.blender.deferred.desktopId` is the name of the desktop file.

The name is the one in `apps`, `cliApps` or `extraApps`. For packages it is the `pname`. Launchers also exist if `enable` is `false`.

With [flatnix](flatnix.md) these launchers start the app without a sandbox unless you use the recipe mode.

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

The app also downloads at login, the first time and after each update. If there is no network yet, the launch fails. Install the app normally if you need it at every login.

You can also write a user service. On NixOS:

```nix
systemd.user.services.signal = {
  description = "Signal";
  wantedBy = [ "graphical-session.target" ];
  partOf = [ "graphical-session.target" ];
  after = [ "graphical-session.target" ];
  path = [ "/run/current-system/sw" ];  # the launcher needs Nix and notify-send
  serviceConfig = {
    ExecStart = "${lib.getExe signal} --start-in-tray";
    # Closing the app does not stop the download of an update
    ExitType = "cgroup";
  };
};
```

This needs a desktop that starts `graphical-session.target`.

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

Set `mimeTypes` too unless the [package defines them](#desktop-entries). Some programs ignore a default app that does not list the type.

## Build all apps at once

A rebuild does not check if your apps can be downloaded or built. On NixOS you can do that with `system.build.deferredApps`:

```bash
# Show what would be downloaded and what would be built
nix build --dry-run .#nixosConfigurations.myhost.config.system.build.deferredApps

# Do it. --keep-going continues after a failure
nix build --keep-going .#nixosConfigurations.myhost.config.system.build.deferredApps
```

Without flakes: `nix-build '<nixpkgs/nixos>' -A config.system.build.deferredApps`

The dry run lists packages that no cache has under "will be built". `deferred-apps-packages` is always there because it is only a directory of links.

The build contains all [folders](deferred-folders.md) and all apps except those from `apps` and `cliApps`. It needs the disk space of all of them. Delete the `result` link to free it again.

You can run this on a CI or home server and copy the result to your own binary cache. Other computers only accept locally built apps with a signature, so create a key and sign them:

```bash
# Once. Keep the first file secret
nix-store --generate-binary-cache-key homeserver-1 cache-key.secret cache-key.public

apps=.#nixosConfigurations.myhost.config.system.build.deferredApps
nix build "$apps"
nix store sign --recursive --key-file cache-key.secret "$apps"
nix copy --to ssh://homeserver "$apps"
```

Add the content of `cache-key.public` to `nix.settings.trusted-public-keys` on your computers and on the server.

Don't put unfree apps in a public cache. Most of their licenses forbid it.

### With Home Manager

Home Manager has no `system.build`. Add an output to your flake instead. This one is for the [standalone](home-manager.md#standalone) version:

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

Add `self` to the arguments of `outputs` and run `nix build .#my-deferred-apps`. With Home Manager as a NixOS module, use `self.nixosConfigurations.myhost.config.home-manager.users.myuser.programs.deferredApps`.

## What the modules change

| | NixOS | Home Manager |
|---|---|---|
| Launchers and `libnotify` | `environment.systemPackages` | `home.packages` |
| Links | `environment.pathsToLink` | `xdg.dataFile` with `home-manager.useUserPackages` |
| With `keepDrv` | `system.extraDependencies` | `home.extraDependencies`, or the one of NixOS if its module is imported |
| With `keepFor` | user timer `deferred-apps-keep-for` | user timer `deferred-apps-keep-for-home` |
| With `keepCompressed` | service, timer, socket and system user `deferred-apps-compressed`, the mount `/run/deferred-apps-compressed` and `nix.settings.trusted-substituters` | |
