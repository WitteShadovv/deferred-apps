# Limits

Special cases, and what to do when a launch fails. Deferred Apps runs on Linux on x86_64 and aarch64.

## First launch and network

- The first launch waits for the whole download. Blender is about 710 MB next to [a GNOME- or KDE-like desktop](measurements.md#apps). A [notification](options.md#notifications) shows the size and the progress.
- An app does not start offline if you have not downloaded this version yet or garbage collection removed it. You can [fetch it ahead of time](cli.md) or [keep a compressed copy](options.md#compressed-copies).
- If your caches do not have a package, Nix builds it on your machine. This can take long. A terminal shows the builds, and the notification mentions one after 30 seconds without progress.
- After 30 seconds without progress, the notification and the terminal say so. Nix gives up after 5 minutes without data by default.
- A [second click](options.md#a-second-click-and-stopping-a-download) during a download does not open the app twice. Opening a file or using the command can, because that start waits for the same download.
- Updates are downloaded when you open the app. With [`updates = "background"`](options.md#updates-in-the-background) the old version starts meanwhile, and it can have known security holes.
- A rebuild does not notice that an app can no longer be downloaded or built. On NixOS you can [build all apps at once](options.md#build-all-apps-at-once) to check.

## Disk and evaluation

- An app you opened takes its normal space until it is garbage collected. With `nix.gc.automatic` and without a GC root you download it again after each run.
- A [compressed copy](options.md#compressed-copies) takes space in addition to the unpacked app.
- Building the wrappers downloads up to 54 MB of [icons and build tools](measurements.md#a-deferred-rebuild).
- GC roots from `gcRoot = true` stay until you [remove them](cli.md#free-space). [`keepFor`](options.md#keep-apps-as-long-as-you-use-them) removes them for you. See also [Garbage collection](options.md#garbage-collection).
- Nix does not know that your system uses these apps. `nix why-depends` leaves them out and `nix copy` does not copy them. A vulnerability scanner that reads the closure does not check them.
- Evaluation takes as long as with normally installed apps.

## Desktop integration

- Each package gets one command. If the program's name was guessed wrong, you only see it at the first launch. See [Terminal commands](options.md#terminal-commands).
- File types are only known for packages that define their desktop entry in nixpkgs. For others such as Blender, OBS Studio and GIMP you can [list them](options.md#desktop-entries).
- Man pages, shell completions, translations, D-Bus services, udev rules and systemd units of the package are not installed.
- On Wayland, the window can have a generic icon or show up as a second dock item. Set [`desktopId`](options.md#desktop-entries) to the name the app uses. For OBS Studio that is `com.obsproject.Studio`.
- An app without a known category is listed under `Utility`. Set `extraApps.<name>.categories` to change it.
- Some apps have no [icon](options.md#icons) in Papirus.

## Security

- Apps run with your full user rights, like any app installed with Nix. The [flatnix integration](flatnix.md) can start them in a sandbox.
- `packages` runs exactly the store path from your last rebuild. Nix verifies downloads as usual.
- `apps` runs whatever `flakeRef` points to at launch. It uses `--impure` for unfree packages.
- Users without access to the Nix daemon cannot download apps, for example confined SELinux logins. A [service](selinux.md) on NixOS can do it for them.
- `DEFERRED_APPS_OFFLINE=1` and the questions before a download only affect the launcher. They do not limit what the app or other programs download.

## Unfree and custom packages can lose their build recipe

cache.nixos.org has no unfree packages such as Spotify, Discord, Steam or VS Code. It also has no packages that you changed with an overlay. The launcher builds these from their `.drv` file.

[`keepDrv`](options.md#packages-that-no-cache-has) protects this file. It is on for unfree packages by default. Set `keepDrv = true` for free packages that you changed, or the file can be missing if:

- garbage collection ran before the first launch
- the system was built on another machine and copied over

The launch then fails with "it is not in any binary cache". To start the app now, build the package in the directory of your configuration:

```bash
nix build --no-link .#nixosConfigurations.myhost.pkgs.spotify
```

With standalone Home Manager use `.#homeConfigurations.myuser.pkgs.spotify`. On NixOS without flakes use `nix-build --no-out-link '<nixpkgs/nixos>' -A pkgs.spotify`.

You can also run this right after a rebuild to get the slow part done. The result stays until the next garbage collection.

## ISO files and disk images need `keepDrv = false`

An ISO or disk image contains the whole system. Nix refuses to put a build recipe into it without everything that the recipe builds. The build stops with `path '/nix/store/...' is not valid`. This happens with unfree packages, or if you set `keepDrv = true`.

```nix
programs.deferredApps.keepDrv = false;
```

Set this only in the configuration of the image. `nixos-rebuild build-vm` works without it.

A NixOS container with unfree deferred apps needs the same setting if the host uses nixos-selinux or if you run `build-vm` for the host. Set it in the `config` of the container.

## When a launch fails

A terminal shows the reason and the messages of Nix. If you started the app from the desktop, a notification shows the reason. The messages are then in `~/.local/state/deferred-apps/log/<name>.log`, which holds the last download only.

| Message | What to do |
|---|---|
| no network connection to the server | Try again when you are online |
| no binary cache that could be reached has it | Try again later. The message names the caches that did not answer |
| it is not in any binary cache | See [the section above](#unfree-and-custom-packages-can-lose-their-build-recipe) |
| it could not be built | Read the messages of the build in the terminal or the log |
| the disk is full, not enough free disk space | Free some space, for example with `nix-collect-garbage` |
| the download was interrupted, or the server reported an error | Try again |
| a file that it needs is no longer on the server of its maker | Update nixpkgs and rebuild |
| a file that it needs is not the expected one | Update nixpkgs and rebuild. If the network has a login page, log in first and try again |
| something else seems to answer in place of the server | Often a Wi-Fi login page or a company proxy. Open any web page, log in and try again |
| the certificate of the server is not valid today | Check the date and time of this computer |
| the server wants a login | For a private binary cache check the `netrc-file` of Nix. For GitHub the token in `access-tokens` may have expired |
| the proxy of this network wants a login | Ask who runs the network |
| the server got too many requests from this network | Wait some minutes and try again |
| the downloaded data is damaged | Try again. If that does not help, the copy in the binary cache is damaged |
| its signature is not trusted | Add the public key of that cache to `nix.settings.trusted-public-keys` |
| the Nix daemon refused this user, or is not running | Check `nix.settings.allowed-users` and the `nix-daemon` service |
| Nix was not found in PATH | Check that `nix-store` works where you start the app |
| Nix reported an error | Read the messages of Nix in the terminal or the log |
| offline mode is on | The environment variable `DEFERRED_APPS_OFFLINE=1` forbids the download |
| there is no way to ask for confirmation | Install `zenity` or `kdialog`, or start the app from a terminal |
| lacks the configured executable | Set [`exe`](options.md#terminal-commands) to one of the programs that are listed |

`deferred-apps doctor` [looks for problems](cli.md) with Nix and the launchers. With a name it says [why an app is not in the menu or did not start](cli.md#an-app-is-missing-in-the-menu-or-does-not-start).

If this does not help, [open an issue](https://github.com/WitteShadovv/deferred-apps/issues) with the terminal output.
