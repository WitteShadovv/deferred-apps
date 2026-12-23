# FAQ and trust

What Deferred Apps runs on your machine, what it downloads, what is checked, what can go wrong and how to get rid of it.

This page describes release v0.3.0 and the `packages` option, unless it says otherwise. The `apps` option takes names and works differently; the differences are marked. Sizes and tests are from 2026-12-23.

- [What runs on your machine](#what-runs-on-your-machine)
- [What is downloaded, from where and when](#what-is-downloaded-from-where-and-when)
- [What is verified](#what-is-verified)
- [What can go wrong](#what-can-go-wrong)
- [How to remove it](#how-to-remove-it)
- [Project status](#project-status)
- [Nine objections](#nine-objections)

## What runs on your machine

**During a rebuild:** Nix evaluates your packages as usual and builds one small wrapper for each. The module also installs `libnotify` for the notification and, unless you set `iconTheme.enable = false`, the Papirus icon theme.

**When you open an app:** a bash script runs as your user. It

1. checks whether the app's folder exists in `/nix/store`,
2. if not, sends one notification and asks Nix to download or build the app,
3. replaces itself with the app.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/first-launch-dark.svg">
  <img src="images/first-launch-light.svg" width="720" alt="Diagram: you open the app. If it is already in the Nix store, it starts without a download. If not, Nix downloads it: you wait for the whole download with one notification and no progress bar, and it needs a network. If no cache has the app, Nix builds it on your machine, which can take long and fails if the build recipe is gone. Then the app starts and stays in the Nix store. After garbage collection, or an update that changes the app, the next launch downloads it again.">
</picture>

The first launch waits for the whole download, needs a network and shows no progress bar.

There is no background service, no timer, no root helper and no automatic update of its own. The project collects no data: the only network traffic comes from the Nix commands in the script.

The app runs with your full user rights, like any app installed with Nix. **Deferring adds no sandbox.**

You can read the script before you open the app for the first time. For GIMP:

```bash
less "$(readlink -f "$(command -v gimp)")"
```

With `apps`, the script runs `nix build` and `nix shell` at every launch.

## What is downloaded, from where and when

| When | What | From |
|---|---|---|
| You add the flake input or update it | this repository | GitHub |
| Rebuild | build tools, `libnotify`, and the icon theme with its dependencies | your binary caches |
| First launch | the app and the dependencies you do not have yet | your binary caches |
| First launch, if no cache has the app | what is needed to build it, including the source or vendor files | your binary caches and the addresses named in the package |
| Later launches | nothing | |
| Next launch after an update that changes the app, or after garbage collection | the app again, or the parts that are missing | as at first launch |

"Your binary caches" are the `substituters` in your Nix configuration, by default only cache.nixos.org. The project has no cache or server of its own and adds none to your configuration.

**How much:** for Blender 5.3.1, OBS Studio 33.0.3 and GIMP 3.2.8 together, the rebuild downloads 67 MB next to a GNOME-like set of packages, or 226 MB on an empty store. Almost all of that is for the icons, and `iconTheme.enable = false` does not avoid it. Opening all three later downloads another 1,046 or 1,269 MB, or up to 1,069 or 1,442 MB if garbage collection has removed the build downloads in between. If you open everything, the total is slightly higher than with a normal install.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/rebuild-download-dark.svg">
  <img src="images/rebuild-download-light.svg" width="480" alt="Bar chart: download size of Blender, OBS Studio and GIMP together. With four packages standing in for a GNOME-like desktop: 1,069 MB at rebuild when installed normally, 67 MB when deferred, and 1,113 MB in total once all three have been opened. On an empty Nix store: 1,442 MB, 226 MB and 1,496 MB. A full desktop shares more, so you may save less. Sizes from cache.nixos.org on 2026-12-23.">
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
- **That a release comes from the maintainer.** Release tags are not signed. Your lock file protects you from later changes to a version, not from a bad version you choose to install.
- **The version, with `apps`.** The wrapper starts whatever the flake reference points to at that moment. Unfree packages are evaluated with `--impure`, so environment variables can influence them.

Vulnerability scanners that only read your system's closure do not see deferred apps.

Please report security problems privately, as described in [SECURITY.md](../SECURITY.md).

## What can go wrong

| What you see | Likely reason | What to do |
|---|---|---|
| You click and nothing seems to happen | The download is running. There is one low-priority notification and no progress display | Wait, or run the command in a terminal to see whether it ends with an error |
| The app does not start without a network | It is not downloaded yet, was updated, or was garbage collected | [Download it ahead of time](../README.md#faq), or install it normally |
| The first launch takes very long | No cache has the package, so your machine is building it | Wait, or install it normally so that the build happens during the rebuild |
| Spotify, Discord or a package you changed yourself fails to start | It has to be built, and its build recipe is gone | [Rebuild the recipe](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe) |
| The download is done, but the terminal says "No such file or directory" | The package does not name its main program | Set [`exe`](options.md#terminal-commands) |
| It fails for one user only | That user may not use the Nix daemon (`allowed-users`, or a confined SELinux login) | Install the app normally for them |
| It works in a terminal but not from the menu | You use a version of the default branch from after 2026-04-20 without the fix of 2026-12-23 (`071e17a`). Its scripts have spaces before `#!`, so systemd refuses to start them, and some desktops start apps through systemd | Use v0.3.0, or a version with the fix |

In v0.3.0 a failed launch shows its error only in a terminal.

**Do not combine it with [flatnix](https://github.com/WitteShadovv/flatnix) yet.** In our tests, menu launchers did not start. Launchers without a menu entry, a feature newer than v0.3.0, get no sandbox from flatnix, also when they start a graphical app.

**If the disk fills up during a download,** the app does not start. The rebuild that installed the launcher is already finished, so it is not undone. But the packages that did arrive stay, so the disk can remain nearly full, and the next rebuild and other programs may fail. Free space with `nix-collect-garbage`. It also removes other deferred apps that `gcRoot` does not protect.

The full list is in [Limits](limits.md).

## How to remove it

**To stop using it for one app,** take it off the list and add it to `environment.systemPackages` or `home.packages`. If you have already downloaded that version, Nix does not download it again.

**To remove everything:**

1. Delete the `programs.deferredApps` settings, the module import and the flake input. Then rebuild. The menu entries and commands are gone.
2. If you ever used `gcRoot = true`, each user who opened an app deletes these links. Otherwise the apps stay on the disk:

   ```bash
   rm -r "${XDG_DATA_HOME:-$HOME/.local/share}/deferred-apps"
   ```

3. Free the disk space:

   ```bash
   nix-collect-garbage
   ```

   Older generations of your system still contain the wrappers and, if you had it on, the icon theme. They go when you delete those generations, for example with `sudo nix-collect-garbage -d`, and with the same command without `sudo` for Home Manager. **After that you can no longer roll back.**

What stays is not ours: settings and files the apps wrote to your home folder, icons you pinned to a dock, and Nix's own cache in `~/.cache/nix`.

## Project status

- **One maintainer.** The first release was on 2025-12-25, the latest, v0.3.0, on 2025-12-28. The version number is below 1.0, and options can still change.
- **We do not know how many people use it.** It collects no data.
- **Tested automatically:** the CI of v0.3.0 covers evaluation and the generated files on x86_64. On the `development` branch, CI also checks aarch64, and boots a virtual machine in which a wrapper downloads and starts a small test program. In the [run of 2026-12-23](https://github.com/WitteShadovv/deferred-apps/actions/runs/51407723196) (commit `e63d11b`), the virtual machine test and the aarch64 checks with nixos-unstable passed. The aarch64 checks with the stable NixOS release failed, so the run as a whole is red.
- **Recorded for real with one app:** the first launch of Pinta 3.1.2 from cache.nixos.org, with code from the default branch, in a virtual machine with Xfce. The fastest of our recordings took 13 seconds for 34 MB; the slowest, on an overloaded machine, took 80.
- **Not tested by us:** GNOME and KDE Plasma, distributions other than NixOS, a launch on aarch64, and the first launch of an app as large as Blender, including how long it takes.
- **A serious bug stayed unnoticed for eight months.** From 2026-04-20 on, the default branch produced scripts that systemd refuses to start, so menus that use systemd cannot open the apps. The tests checked that the script was executable, but never executed it directly. The fix of 2026-12-23 (`071e17a`) comes with a test for exactly this. v0.3.0 never had the bug.

**What you can expect:** security reports are handled as described in [SECURITY.md](../SECURITY.md).

**What is not promised:** a reply time for ordinary issues, a release schedule, fixes for old releases, or support for every package.

**If the project stops,** your pinned version does not depend on any service of ours. The wrappers are short scripts that call standard Nix commands, and [removing them](#how-to-remove-it) takes a few lines.

## Nine objections

### 1. "Why not comma or `nix run`?"

In a terminal, use them. [comma](https://github.com/nix-community/comma) runs any command in its index without a list, and `nix run` comes with Nix. Deferred Apps is for apps you look for in the menu. You list them once and get an entry, an icon and a command, for the package from your own configuration with your overlays.

### 2. "Lazy Apps already does this. So do ten lines of Nix."

Correct, for the core. [Lazy Apps](https://git.sr.ht/~rycee/lazy-apps) is older and smaller, and it can open files from the file manager if you write the desktop entry. What you get here is the part around it: a module that takes a list, generated menu entries with icons, an error when two apps want the same command, a local build when no cache has the package, and optional protection from garbage collection. If you do not need that, keep your ten lines.

### 3. "It does not work offline."

It does not, until you have downloaded the app. After an update or a garbage collection you need the network again. Install the apps you depend on normally. Before a trip, you can [download an app ahead of time](../README.md#faq).

### 4. "Garbage collection deletes my apps."

By default, yes, and the next launch downloads them again. With automatic garbage collection that can happen often. `gcRoot = true` keeps them, but then they take up space until you delete the links. In v0.3.0 the link also stays on the old version after an update, so the new version is not protected.

### 5. "It is bad at Spotify and Discord."

Yes. The public cache does not have unfree apps, so they are built on your machine at first launch. That needs a build recipe which garbage collection can delete, and which is missing if your system was built on another machine. Install these apps normally.

### 6. "A rebuild should prove that my system works."

With `packages`, your configuration still decides the exact version. But you give up the proof that it can be downloaded and built: that now shows at first launch, perhaps at a bad moment. Copying your system to another machine does not copy the apps either. If an app must work, do not defer it.

### 7. "Collect garbage or buy a bigger disk."

Often the better advice. An app you open takes its normal space, old generations do not shrink, and nothing already installed gets smaller. What you save is the download and space for apps you do *not* open, at every update that changes them. Evaluation takes the same work as before, so do not expect a faster rebuild beyond the smaller download.

### 8. "Hardly any graphical app is used that rarely."

For many people that is true, and then this is not worth it. Building the menu entries needs the same icon download for one app as for three: next to a GNOME-like set of packages, GIMP alone is 107 MB installed, against 67 MB to defer it. It pays off for a few large apps, such as Blender at 709 MB in the same setting, that you open a few times a year.

### 9. "Use Flatpak for desktop apps."

If you want a sandbox or app updates independent of your system, do. Deferred Apps offers neither. It is for people who want the app from their own nixpkgs, just not downloaded until they need it.
