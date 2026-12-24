# FAQ and trust

What Deferred Apps runs on your machine, what it downloads, what is checked, what can go wrong and how to get rid of it.

This page describes v0.3.0, the latest release, and v0.4.0, which is [not released yet](../README.md#v030-and-v040). It is about the `packages` option, unless it says otherwise. The `apps` option takes names and works differently; the differences are marked. Sizes and tests are from 2026-12-23.

- [What runs on your machine](#what-runs-on-your-machine)
- [What is downloaded, from where and when](#what-is-downloaded-from-where-and-when)
- [What is verified](#what-is-verified)
- [What can go wrong](#what-can-go-wrong)
- [How to remove it](#how-to-remove-it)
- [Project status](#project-status)
- [Nine objections](#nine-objections)

## What runs on your machine

**During a rebuild:** Nix evaluates your packages as usual and builds one small wrapper for each. The module also installs `libnotify` for the notifications. v0.3.0 installs the Papirus icon theme too, unless you set `iconTheme.enable = false`; v0.4.0 only does so if you set it to `true`.

**When you open an app:** a bash script runs as your user. It

1. checks whether the app is in `/nix/store`,
2. if not, sends a notification and asks Nix to download or build the app,
3. replaces itself with the app.

With v0.4.0, step 2 first applies [your rules for downloads](options.md#when-an-app-may-be-downloaded), if you set any: offline mode, a check of your own, enough free space, or a question.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/first-launch-dark.svg">
  <img src="images/first-launch-light.svg" width="720" alt="Diagram: you open the app. If it is already in the Nix store, it starts without a download. If not, Nix downloads it: you wait for the whole download, and it needs a network. v0.4.0, which is not released yet, shows the size and the progress; v0.3.0 only shows one notification. If no cache has the app, Nix builds it on your machine, which can take long and fails if the build recipe is gone. v0.4.0 can keep the recipe. Then the app starts and stays in the Nix store. After garbage collection, or an update that changes the app, the next launch downloads it again.">
</picture>

The first launch waits for the whole download and needs a network. v0.3.0 shows neither size nor progress. v0.4.0 shows both, in the notification and in a terminal.

There is no background service, no timer, no root helper and no automatic update of its own. The exceptions are experimental and off by default:

- v0.4.0: the [download service](selinux.md#the-fetch-service) for users who may not use Nix. It runs as a system user of its own, not as root.
- v0.4.0: with [`updates = "background"`](options.md#updates-in-the-background), a launch leaves a download running behind the app. It ends by itself.
- v0.4.0: with [`keepFor`](options.md#keep-apps-as-long-as-you-use-them), a user timer removes the protection of apps you no longer open.
- v0.4.0: [folders that download themselves](deferred-folders.md) have a service that downloads as its own user, and two that run as root: one unmounts outdated folders at a switch, one stops downloads before sleep.

The project collects no data: the only network traffic comes from the Nix commands in the script, and from commands that you put into `preDownloadCheck` (v0.4.0).

**What it writes in your home folder:** with `gcRoot = true` or `keepFor` (v0.4.0), links in `~/.local/share/deferred-apps`. v0.4.0 also writes:

- the messages of the last download of each app that you started without a terminal, in `~/.local/state/deferred-apps`
- empty lock files in `~/.local/share/deferred-apps/locks`, but only if the session has no `XDG_RUNTIME_DIR`
- only with `updates = "background"` (v0.4.0), the versions an app was started in before, and since when an update is missing, in `~/.local/state/deferred-apps/updates`
- only with `keepFor` (v0.4.0), the names of the apps that its timer looks after, in `~/.local/share/deferred-apps/keep-for` or, with Home Manager, `keep-for-home`
- with `home-manager.useUserPackages`, a link to the list of your deferred apps, `~/.local/share/deferred-apps/apps.d`. Home Manager makes it and removes it again.

The app runs with your full user rights, like any app installed with Nix. **Deferring adds no sandbox.** An experimental option of v0.4.0 starts the apps in the sandbox of [flatnix](flatnix.md).

You can read the script before you open the app for the first time. For GIMP:

```bash
less "$(readlink -f "$(command -v gimp)")"
```

To look at a script before you change your configuration, build one for the small package `hello`. This needs the `nix-command` and `flakes` features. It uses the development branch, because `cliOnly` needs v0.4.0:

```bash
nix build --impure -o hello-wrapper --expr '
  let
    f = builtins.getFlake "github:WitteShadovv/deferred-apps/development";
    s = builtins.currentSystem;
  in f.lib.${s}.mkDeferredApp {
    package = f.inputs.nixpkgs.legacyPackages.${s}.hello;
    cliOnly = true;
  }'
less hello-wrapper/bin/hello   # the script
hello-wrapper/bin/hello        # downloads hello if missing, prints "Hello, world!"
```

With `apps`, the script looks the app up with `nix build` at every launch; v0.3.0 also runs `nix shell`.

## What is downloaded, from where and when

| When | What | From |
|---|---|---|
| You add the flake input or update it | this repository | GitHub |
| Rebuild | build tools, `libnotify`, and for the icons: with v0.3.0 the icon theme with its dependencies, with v0.4.0 the source of the theme | your binary caches |
| Rebuild, for apps in `preload` (v0.4.0) | the app and its dependencies | as at first launch |
| After a rebuild and at boot, for apps in `keepCompressed` (v0.4.0, NixOS) | compressed archives of the app and of the dependencies that your system does not contain | your binary caches, by a service that runs as root like the Nix daemon |
| First launch | the app and the dependencies you do not have yet | your binary caches; with a compressed copy, nothing is downloaded |
| First launch, if no cache has the app | what is needed to build it, including the source or vendor files | your binary caches and the addresses named in the package |
| Later launches | nothing | |
| Next launch after an update that changes the app, or after garbage collection | the app again, or the parts that are missing | as at first launch |

"Your binary caches" are the `substituters` in your Nix configuration, by default only cache.nixos.org. The project has no cache or server of its own and adds none to your configuration.

**How much:** for Blender 5.3.1, OBS Studio 33.0.3 and GIMP 3.2.8 together:

| | Next to a GNOME-like set of packages | Empty store |
|---|--:|--:|
| Installed normally | 1,069 MB | 1,442 MB |
| v0.3.0: rebuild, then opening all three | 67 + 1,046 MB | 226 + 1,269 MB |
| v0.4.0: rebuild, then opening all three | 32 + 1,069 MB | 54 + 1,421 MB |

With v0.3.0, almost all of the rebuild download is for the icons, and `iconTheme.enable = false` does not avoid it. With v0.4.0 it is mostly the source of the icon theme, and `iconTheme.resolve = false` avoids that part. If garbage collection removes the build downloads in between, opening the apps can download as much as a normal install. If you open everything, the total is slightly higher than with a normal install.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/rebuild-download-dark.svg">
  <img src="images/rebuild-download-light.svg" width="520" alt="Bar chart: download size of Blender, OBS Studio and GIMP together. With four packages standing in for a GNOME-like desktop: 1,069 MB at rebuild when installed normally. Deferred with v0.3.0, 67 MB at rebuild and 1,046 MB later, if you open all three. Deferred with v0.4.0, which is not released yet, 32 MB and 1,069 MB. On an empty Nix store: 1,442 MB installed normally, 226 and 1,269 MB with v0.3.0, 54 and 1,421 MB with v0.4.0. A full desktop shares more, so you may save less. Sizes from cache.nixos.org on 2026-12-23.">
</picture>

Four packages stand in for the GNOME-like desktop. A full one shares more, so you may save less. The sizes are added up from the metadata of cache.nixos.org, not observed downloads. [Method](measurements.md#a-deferred-rebuild).

**With `apps`,** Nix also resolves the flake reference at launch. Depending on your configuration, it contacts the flake registry and GitHub for that. After the first launch it can download again when the reference moves to a newer version.

**Who can see it:** a binary cache sees your IP address and which packages you request, as with any Nix download. The difference is the moment: it happens when you first open the app, not during a rebuild. The names of all apps on your list are in the Nix store, which every user of the machine can read.

## What is verified

| | Checked by | How |
|---|---|---|
| This project's code | Nix | the hash in your `flake.lock`, or the `sha256` you give to `fetchTarball` |
| Which app version starts (`packages`) | the wrapper | it holds one exact store path, fixed when you rebuild |
| Downloads from a binary cache | Nix | a signature from a key you trust, and the hash of the content |
| Vendor or source files for a local build | Nix | the hash written in the package |

These are Nix's normal checks. Deferred Apps does not turn any of them off. If you turned off `require-sigs`, that applies here too.

We tried the third row with a small test package and Nix 2.35.6, using the command the wrapper runs. Nix refused an unsigned package, a package signed with an unknown key, and one that was changed after signing.

**What is not verified:**

- **That the app is harmless.** A signature says which cache a package came from, nothing more.
- **That the app works.** A rebuild no longer proves that the app can be downloaded or built.
- **That a release comes from the maintainer.** The release tags so far are not signed. Your lock file protects you from later changes to a version, not from a bad version you choose to install.
- **The version, with `apps`.** The wrapper starts whatever the flake reference points to at that moment. Unfree packages are evaluated with `--impure`, so environment variables can influence them.

Vulnerability scanners that only read your system's closure do not see deferred apps, except those in `preload`.

Please report security problems privately, as described in [SECURITY.md](../SECURITY.md).

## What can go wrong

| What you see | Likely reason | What to do |
|---|---|---|
| You click and nothing seems to happen | The download is running, and you missed the notification. With v0.3.0, GNOME should only put it in the notification list, and a failed launch looks the same | Wait, or run the command in a terminal. v0.4.0 shows the progress there and sends a notification if the launch fails |
| The app does not start without a network | It is not downloaded yet, was updated, or was garbage collected | [Download it ahead of time](../README.md#faq), add it to `preload` (v0.4.0), or install it normally |
| The first launch takes very long | No cache has the package, so your machine is building it | Wait, or install it normally so that the build happens during the rebuild |
| Spotify, Discord or a package you changed yourself fails to start | It has to be built, and its build recipe is gone | [Build it yourself](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe). `keepDrv` (v0.4.0) [keeps the recipe](options.md#packages-that-no-cache-has) |
| The download is done, but the app does not start. v0.4.0 says that it "lacks the configured executable", v0.3.0 "No such file or directory" | The package does not name its main program | Set [`exe`](options.md#terminal-commands) |
| It fails for one user only | That user may not use the Nix daemon (`allowed-users`, or a confined SELinux login) | Install the app normally for them, or see [restricted users](selinux.md) (v0.4.0) |
| It works in a terminal but not from the menu | You use a development version from after 2026-04-20 without the fix of 2026-12-23 (`071e17a`). Its scripts have spaces before `#!`, so systemd refuses to start them, and some desktops start apps through systemd | Use v0.3.0, or a version with the fix |

v0.3.0 shows errors only in a terminal. v0.4.0 also sends a notification with the reason and keeps the messages in a log. [What the messages mean](limits.md#when-a-launch-fails).

**With [flatnix](https://github.com/WitteShadovv/flatnix), extra settings are needed.** In our tests with both enabled and nothing else set, menu launchers did not start. Launchers without a menu entry (v0.4.0) start their app without a sandbox. v0.4.0 warns about both during the rebuild and has an [experimental option](flatnix.md) that starts deferred apps in flatnix's sandbox. It is tested with small stand-in apps, not with real apps on a desktop.

**If the disk fills up during a download,** the app does not start. The rebuild that installed the launcher is already finished, so it is not undone. But the packages that did arrive stay, so the disk can remain nearly full, and the next rebuild and other programs may fail. With v0.4.0, `minFreeSpaceMb` refuses downloads that would leave too little space. Free space with `nix-collect-garbage`. It also removes other deferred apps that `gcRoot` does not protect.

The full list is in [Limits](limits.md).

## How to remove it

**To stop using it for one app,** take it off the list and add it to `environment.systemPackages` or `home.packages`. If you have already downloaded that version, Nix does not download it again.

**To remove everything:**

1. Delete the `programs.deferredApps` settings, the module import and the flake input. Then rebuild. The menu entries and commands are gone.
2. Each user who opened an app deletes this directory, if it exists. With `gcRoot = true` or `keepFor` it holds the links that keep the apps on the disk:

   ```bash
   rm -r "${XDG_DATA_HOME:-$HOME/.local/share}/deferred-apps"
   ```

   v0.4.0 also keeps logs, in `~/.local/state/deferred-apps`. If you used its [download service](selinux.md#the-fetch-service), delete `/var/lib/deferred-apps-fetch` as root. If you used [folders](deferred-folders.md#updates-and-changes), delete `/var/lib/deferred-apps-paths` and the empty directories in `/deferred` as root.

3. Free the disk space:

   ```bash
   nix-collect-garbage
   ```

   Older generations of your system still contain the wrappers and, if you had it on, the icon theme. They go when you delete those generations, for example with `sudo nix-collect-garbage -d`, and with the same command without `sudo` for Home Manager. **After that you can no longer roll back.**

What stays is not ours: settings and files the apps wrote to your home folder, icons you pinned to a dock, and Nix's own cache in `~/.cache/nix`.

## Project status

- **One maintainer.** The first release was on 2025-12-25, the latest, v0.3.0, on 2025-12-28. The version number is below 1.0, and options can still change.
- **AI help.** Much of the v0.4.0 code, tests and documentation was written with AI agents. I decide what goes in.
- **We do not know how many people use it.** It collects no data.
- **Tested automatically:** the CI of v0.3.0 covers evaluation and the generated files on x86_64. The CI of the development branch, which becomes v0.4.0, covers them on x86_64 and aarch64, each with nixos-unstable and with the stable NixOS release. On x86_64 it also boots virtual machines in which wrappers download and start small test programs. A separate workflow tests the flatnix option. The [Actions tab](https://github.com/WitteShadovv/deferred-apps/actions) shows the current results.
- **Recorded for real with one app:** the first launch of Pinta 3.1.2 from cache.nixos.org, with [the code that becomes v0.4.0](media/README.md#about-the-current-recording), in a virtual machine with Xfce. On a connection limited to 50 Mbit/s, three recordings took 10.0 to 11.6 seconds for 40 MB. Seven earlier ones without a limit took 12 to 44 seconds.
- **Not tested by us:** GNOME and KDE Plasma, distributions other than NixOS, a launch on aarch64, and the first launch of an app as large as Blender, including how long it takes.
- **A serious bug stayed unnoticed for eight months.** From 2026-04-20 on, the default branch produced scripts that systemd refuses to start, so menus that use systemd could not open the apps. The tests checked that the script was executable, but never executed it directly. The fix of 2026-12-23 (`071e17a`) comes with a test for exactly this. No release has the bug: v0.3.0 is older, and v0.4.0 will contain the fix.

Security reports are handled as described in [SECURITY.md](../SECURITY.md). Apart from that, there is no promised reply time, no release schedule, no fixes for old releases and no list of supported packages.

**If the project stops,** the wrappers you have do not depend on any service of ours. They are scripts that call standard Nix commands. A new machine still needs the source of your pinned version from GitHub or from a copy, and [removing them](#how-to-remove-it) takes a few lines.

## Nine objections

### 1. "Why not comma or `nix run`?"

In a terminal, use them. [comma](https://github.com/nix-community/comma) runs any command in its index without a list, and `nix run` comes with Nix. Deferred Apps is for apps you look for in the menu. You list them once and get an entry, an icon and a command, for the package from your own configuration with your overlays.

### 2. "Lazy Apps already does this. So do ten lines of Nix."

Correct, for the core. [Lazy Apps](https://git.sr.ht/~rycee/lazy-apps) is older and smaller, and it can open files from the file manager if you write the desktop entry (Deferred Apps needs v0.4.0 for that). What you get here is the part around it: a module that takes a list, generated menu entries with icons, an error when two apps want the same command, a local build when no cache has the package, and optional protection from garbage collection. If you do not need that, keep your ten lines.

### 3. "It does not work offline."

It does not, until you have downloaded the app. After an update or a garbage collection you need the network again. Install the apps you depend on normally. Before a trip, you can [download an app ahead of time](../README.md#faq). With v0.4.0, apps in [`preload`](../README.md#apps-that-must-work-offline) are downloaded with every rebuild.

### 4. "Garbage collection deletes my apps."

By default, yes, and the next launch downloads them again. With automatic garbage collection that can happen often. `gcRoot = true` keeps them, but then they take up space until you delete the links. In v0.3.0 the link also stays on the old version after an update, so the new version is not protected. v0.4.0 moves it at the next launch, and `deferred-apps clean --stale` removes links that have no use any more.

### 5. "It is bad at Spotify and Discord."

Yes. The public cache does not have unfree apps, so they are built on your machine at first launch. That needs a build recipe which garbage collection can delete, and which is missing if your system was built on another machine. v0.4.0 can [keep the recipe](options.md#packages-that-no-cache-has) (12 to 19 MiB for one app, about 20 MiB for several), but the vendor's files are still downloaded at first launch and can disappear. Installing these apps normally is the safer choice.

### 6. "A rebuild should prove that my system works."

With `packages`, your configuration still decides the exact version. But you give up the proof that it can be downloaded and built: that now shows at first launch, perhaps at a bad moment. Copying your system to another machine does not copy the apps either. If an app must work, do not defer it, or put it in `preload` (v0.4.0).

### 7. "Collect garbage or buy a bigger disk."

Often the better advice. An app you open takes its normal space, old generations do not shrink, and nothing already installed gets smaller. What you save is the download and space for apps you do *not* open, at every update that changes them. Evaluation takes the same work as before, so do not expect a faster rebuild beyond the smaller download.

### 8. "Hardly any graphical app is used that rarely."

For many people that is true, and then this is not worth it. Building the menu entries needs the same icon download for one app as for three: next to a GNOME-like set of packages, GIMP alone is 107 MB installed, against 67 MB to defer it with v0.3.0 and 32 MB with v0.4.0. It pays off for a few large apps, such as Blender at 709 MB in the same setting, that you open a few times a year.

### 9. "Use Flatpak for desktop apps."

If you want a sandbox or app updates independent of your system, do. Deferred Apps does not offer app updates of its own, and a sandbox only through the experimental [flatnix option](flatnix.md) of v0.4.0. It is for people who want the app from their own nixpkgs, just not downloaded until they need it.
