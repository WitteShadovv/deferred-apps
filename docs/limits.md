# Limits

What Deferred Apps does not do, and what can go wrong. This is a small project with one maintainer, for Linux on x86_64 and aarch64. CI checks evaluation and the generated files on both. Only on x86_64, it also downloads and launches small test programs in a virtual machine. No test launches a real desktop app.

This page describes v0.4.0, which is [not released yet](../README.md#v030-and-v040), and says where v0.3.0 is different.

## First launch and network

- **The first launch waits for the whole download.** Blender 5.3.1 is 994 MB on an empty store and about 710 MB next to [a GNOME- or KDE-like set of packages](measurements.md#apps). A [notification](options.md#notifications) shows the size and the progress. v0.3.0 shows no progress, nothing at all in a terminal, and on GNOME its notification should only be in the notification list, without a popup.
- **A click can start a long build.** If your caches do not have the package, for example because Hydra has not built that revision, Nix builds it on your machine. A terminal shows the names of the builds. The notification on the desktop only mentions a build once nothing has moved for 30 seconds. With `confirmDownload = "ask"`, the question does. v0.3.0 shows the build in a terminal only.
- **A download can stand still for minutes.** After 30 seconds without progress, the notification and the terminal say so. By default, Nix gives up after 5 minutes without data. Unpacking a very large package on a slow disk may look the same; we have not tested that. v0.3.0 does not say anything.
- **A second start can still give you two copies.** With v0.4.0, a second click on the menu entry during a download [only answers](options.md#a-second-click-and-stopping-a-download): the app opens once. But if you open a file or a link, or use a command, that start waits for the same download, and then both copies start, unless the app itself prevents that. v0.3.0 and [flatnix's recipe mode](flatnix.md) do this for every click.
- **You can only stop a download that a launcher started.** The Stop button and `deferred-apps stop` need v0.4.0. They do not reach `deferred-apps fetch` (press Ctrl+C there), the [fetch service](selinux.md#the-fetch-service), [folders](deferred-folders.md) or flatnix's recipe mode. Desktops may not show the button.
- **An app you have not opened yet does not start offline.** Neither does one whose package was updated or garbage collected since. If an app must work offline, install it normally, or [download it ahead of time](../README.md#faq) with `deferred-apps fetch`. On NixOS, the experimental [`keepCompressed`](options.md#compressed-copies) (v0.4.0) keeps smaller, compressed copies for this.
- **Updates are downloaded when you open the app**, not during the rebuild. The experimental [`updates = "background"`](options.md#updates-in-the-background) (v0.4.0) starts the old version meanwhile and tells you so. That version may have known security holes.
- **Problems appear later.** If a package no longer builds, or a vendor removed a file, the rebuild still succeeds and the first launch fails. On NixOS with v0.4.0, you can [build all apps at once](options.md#build-all-apps-at-once) to find out earlier.

## Disk and evaluation

- **A used app takes the same space as an installed one** until it is garbage collected. With automatic garbage collection (`nix.gc.automatic`) and the default `gcRoot = false`, you download it again after each run.
- **A compressed copy is additional space** while the app is unpacked. [`keepCompressed`](options.md#compressed-copies) (v0.4.0) only saves space for apps that you rarely open, with regular garbage collection.
- **Building the wrappers downloads icons and build tools**, up to 54 MB, also again after updates; with v0.3.0 up to 226 MB. See [A deferred rebuild](measurements.md#a-deferred-rebuild).
- **Nothing removes GC roots for you**, unless you use the experimental [`keepFor`](options.md#keep-apps-as-long-as-you-use-them) (v0.4.0). With v0.3.0 and `packages`, they do not follow updates either; see [Garbage collection](options.md#garbage-collection).
- **Nix does not see that your system uses these apps**, because the wrapper stores the path as plain text. `nix why-depends` and closure listings leave them out, `nix copy` of your system does not copy them, and a vulnerability scanner that reads the closure does not check them.
- **Evaluation is not faster.** Five deferred apps cost the same evaluation work as five installed apps.

## Desktop integration

- **One command per package.** Other programs in the package get no command, also after the download, and a wrong guess of the program's name only shows at the first launch. See [Terminal commands](options.md#terminal-commands).
- **File associations are often missing.** The wrapper only knows the file types of packages that define their desktop entry in nixpkgs. For all others, such as Blender, OBS Studio and GIMP, [list them yourself](options.md#desktop-entries). v0.3.0 has no file associations.
- **Only a generated entry is installed.** The package's own desktop files with their translations, man pages, shell completions, D-Bus services, udev rules and systemd units are missing, also after the download. Right-click actions are only there if they are known without a download or you set them.
- **The window may not match the entry.** The generated entry is named after the package unless you set [`desktopId`](options.md#desktop-entries). If the app identifies itself differently, a Wayland desktop may show its window with a generic icon or as a second dock item. OBS Studio is a candidate: the generated entry is `obs-studio.desktop`, while the app uses `com.obsproject.Studio`. We read this in the source and have not tested it. A launcher pin from a normal install of OBS Studio does not carry over.
- **Default category.** Unless the category of the app is known, its entry lands under `Utility`, with v0.3.0 under the deprecated value `Application`. Set `extraApps.<name>.categories`.
- **Not every app has an icon in Papirus**; see [Icons](options.md#icons).

## Security

- **No sandbox.** The app runs with your full user rights, like any app installed with Nix. The experimental [flatnix integration](flatnix.md) changes that for apps in `packages`.
- **Users who may not use Nix cannot download.** This includes confined SELinux logins. An experimental, opt-in service on NixOS [downloads the apps that you list for them](selinux.md).
- `packages` runs exactly the store path fixed at evaluation, and Nix verifies what it downloads as usual.
- `apps` runs whatever `flakeRef` points to at launch, with `--impure` for unfree packages.
- **`DEFERRED_APPS_OFFLINE=1` and the questions before a download only bind the wrapper.** They do not limit what the app itself or other programs download.

## Unfree and custom packages can lose their build recipe

cache.nixos.org has no builds of unfree packages such as Spotify, Discord, Steam or VS Code, and none of packages you changed with an overlay. If no other cache of yours has them, the wrapper builds them from the package's `.drv` file. Evaluating your configuration creates that file, but nothing protects it, unless you set [`keepDrv`](options.md#packages-that-no-cache-has) (v0.4.0). It is missing if:

- garbage collection ran before the first launch, or
- the system was built on another machine and copied over.

The launch then fails with "it is not in any binary cache", with v0.3.0 with "Failed to fetch". To recover on NixOS with flakes, build the package yourself in your configuration's directory:

```bash
nix build --no-link .#nixosConfigurations.myhost.pkgs.spotify
```

With standalone Home Manager, use `.#homeConfigurations.myuser.pkgs.spotify`. Without flakes on NixOS, use `nix-build --no-out-link '<nixpkgs/nixos>' -A pkgs.spotify`.

This is also a way to do the slow part right after a rebuild. The result stays until the next garbage collection.

## When a launch fails

**v0.4.0** says why. In a terminal, the reason and the messages of Nix are printed. If you started the app from the desktop, a notification shows the reason, and the messages are in `~/.local/state/deferred-apps/log/<name>.log`. The log holds the last download only. Its first line says in fixed words how that launch ended, or `started` if the app has started since.

| Message | What to do |
|---|---|
| no network connection to the server | Try again when you are online |
| no binary cache that could be reached has it | Try again later; the message names the caches that did not answer |
| it is not in any binary cache | See [the section above](#unfree-and-custom-packages-can-lose-their-build-recipe) |
| it could not be built | Read the messages of the build in the terminal or the log |
| the disk is full, not enough free disk space | Free some space, for example with `nix-collect-garbage` |
| the download was interrupted, or the server reported an error | Try again, or later if the server has a problem |
| a file that it needs is no longer on the server of its maker | Trying again rarely helps. Update nixpkgs and rebuild: a newer version usually has a file that can still be downloaded |
| a file that it needs is not the expected one | Usually the maker replaced it, so update nixpkgs and rebuild. If the network has a login page, log in first and try again |
| something else seems to answer in place of the server | Often a Wi-Fi login page or a company proxy. Open any web page, log in, and try again |
| the certificate of the server is not valid today | Check the date and time of this computer |
| the server, or the proxy of this network, wants a login | For a private binary cache, check the `netrc-file` of Nix. For GitHub, the token in `access-tokens` may have expired. For a proxy, ask who runs the network |
| the server got too many requests from this network | Wait some minutes and try again |
| the downloaded data is damaged | Try again. If that does not help, the copy in the binary cache is damaged |
| its signature is not trusted | Add the public key of that cache to `nix.settings.trusted-public-keys` |
| the Nix daemon refused this user, or is not running | Check `nix.settings.allowed-users` and the `nix-daemon` service |
| Nix was not found in PATH | Check that `nix-store` works where you start the app |
| Nix reported an error | Read the messages of Nix in the terminal or the log |
| offline mode is on | The environment variable `DEFERRED_APPS_OFFLINE=1` forbids the download |
| there is no way to ask for confirmation | Install `zenity` or `kdialog`, or start the app from a terminal |
| lacks the configured executable | Set [`exe`](options.md#terminal-commands) to one of the programs that are listed |

`deferred-apps doctor` [looks for problems](cli.md) with Nix and the installed wrappers. `deferred-apps doctor <name>` says [why an app is not in the menu or did not start](cli.md#an-app-is-missing-in-the-menu-or-does-not-start) (v0.4.0, experimental).

**v0.3.0** prints errors to the terminal only. From a launcher you see at most the "Downloading" notification and then nothing.

1. Run the app's command in a terminal, for example `blender`, and read the error.
2. "Failed to fetch": if Nix tried to build the app, its error is above this message. The wrapper hides the error of the download. To see it, run

   ```bash
   nix-store -r "$(sed -n 's/^ *OUT_PATH="\(.*\)"$/\1/p' "$(command -v blender)")"
   ```

   Ignore the printed advice to run `nix build nixpkgs#<name>`: that can build another version than the wrapper expects.
3. "No such file or directory" with a path that ends in `/bin/<name>`: the package has no program of that name. Set [`exe`](options.md#terminal-commands).

If none of this helps, please [open an issue](https://github.com/WitteShadovv/deferred-apps/issues) with the terminal output.
