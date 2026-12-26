# FAQ and trust

What Deferred Apps runs, what it downloads, what is verified and how to remove it. This page is about the `packages` option unless it says otherwise.

- [What runs on your machine](#what-runs-on-your-machine)
- [What is downloaded, from where and when](#what-is-downloaded-from-where-and-when)
- [What is verified](#what-is-verified)
- [What can go wrong](#what-can-go-wrong)
- [How to remove it](#how-to-remove-it)
- [Common questions](#common-questions)

## What runs on your machine

During a rebuild, Nix evaluates your packages and builds a small launcher for each one. The module also installs `libnotify` for the notifications.

When you open an app, a bash script runs as your user:

1. It checks if the app is in `/nix/store`.
2. If not, it applies [your rules for downloads](options.md#when-an-app-may-be-downloaded), sends a notification and asks Nix to download or build the app.
3. It replaces itself with the app.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/first-launch-dark.svg">
  <img src="images/first-launch-light.svg" width="720" alt="Diagram. You open the app. If it is in the Nix store it starts without a download. If not, Nix downloads it and shows the size and the progress. If no cache has the app, Nix builds it on your machine. That can take long and fails if the build recipe is gone. The option keepDrv keeps the recipe. The app then stays in the Nix store. After garbage collection or an update of the app, the next launch downloads it again.">
</picture>

The app runs with your full user rights, like any app installed with Nix. There is no sandbox unless you use the [flatnix option](flatnix.md).

With `apps`, the script looks the app up with `nix build` at every launch.

### Background services

By default there are none. These options add some:

| Option | What runs |
|---|---|
| [`systemFetch`](selinux.md#the-fetch-service) | A download service for users without access to Nix. It has its own system user. |
| [`updates = "background"`](options.md#updates-in-the-background) | A launch leaves a download running behind the app. It ends by itself. |
| [`keepFor`](options.md#keep-apps-as-long-as-you-use-them) | A user timer that removes the protection of apps you no longer open. |
| [`keepCompressed`](options.md#compressed-copies) | A service that downloads compressed copies after a rebuild and at boot, and checks them weekly. It has its own system user. |
| [`paths`](deferred-folders.md) | A download service with its own user. Two small services run as root. One unmounts outdated folders, the other stops downloads before sleep. |

Deferred Apps collects no data.

### Files in your home folder

| Path | Content | When |
|---|---|---|
| `~/.local/state/deferred-apps/log` | messages of the last download of each app | after a start without a terminal |
| `~/.local/state/deferred-apps/updates` | versions you used before | `updates = "background"` |
| `~/.local/state/deferred-apps/sandbox` | your answers to the question about the sandbox | [`flatnix.ask`](flatnix.md#ask-at-the-first-launch) |
| `~/.local/share/deferred-apps/gcroots` | links that keep apps | `gcRoot = true` or `keepFor` |
| `~/.local/share/deferred-apps/keep-for` or `keep-for-home` | names of the apps with a timer | `keepFor` |
| `~/.local/share/deferred-apps/locks` | empty lock files | the session has no `XDG_RUNTIME_DIR` |
| `~/.local/share/deferred-apps/apps.d` | link to the list of your apps | `home-manager.useUserPackages` |

### Read the script

You can read the script before you open the app for the first time. For GIMP:

```bash
less "$(readlink -f "$(command -v gimp)")"
```

Comments are left out there. A line at the top links to [the same code with comments](../wrappers).

To look at a script before you change your configuration, build one for the package `hello`. This needs the `nix-command` and `flakes` features.

```bash
nix build --impure -o hello-wrapper --expr '
  let
    f = builtins.getFlake "github:WitteShadovv/deferred-apps/v0.7.0";
    s = builtins.currentSystem;
  in f.lib.${s}.mkDeferredApp {
    package = f.inputs.nixpkgs.legacyPackages.${s}.hello;
    cliOnly = true;
  }'
less hello-wrapper/bin/hello   # the script
hello-wrapper/bin/hello        # downloads hello if missing, prints "Hello, world!"
```

## What is downloaded, from where and when

| When | What | From |
|---|---|---|
| You add or update the flake input | this repository | GitHub |
| Rebuild | build tools, `libnotify` and the source of the icon theme | your binary caches |
| After a rebuild and at boot, with `keepCompressed` | compressed archives of the listed apps | your binary caches |
| First launch | the app and the dependencies you don't have yet | your binary caches, or the compressed copy |
| First launch, if no cache has the app | what is needed to build it, such as source or vendor files | your binary caches and the addresses named in the package |
| Later launches | nothing | |
| Next launch after an update or garbage collection | the parts that are missing | as at first launch |

"Your binary caches" are the `substituters` in your Nix configuration. By default that is only cache.nixos.org. Deferred Apps has no cache of its own and adds none.

With `apps`, Nix also resolves the flake reference at launch and can contact the flake registry and GitHub. It downloads the app again when the reference moves to a newer version.

[Measurements](measurements.md#a-deferred-rebuild) has the sizes. If you open every app, the total is slightly higher than with a normal install.

A binary cache sees your IP address and the packages you request, as with any Nix download. With deferred apps it sees when you first open an app. Every user of the machine can read the names of your apps in the Nix store.

## What is verified

| | Checked by | How |
|---|---|---|
| The code of Deferred Apps | Nix | the hash in your `flake.lock`, or the `sha256` you give to `fetchTarball` |
| Which app version starts | the launcher | it holds one exact store path from your last rebuild |
| Downloads from a binary cache | Nix | a signature from a key you trust, and the hash of the content |
| Vendor or source files for a local build | Nix | the hash written in the package |

These are Nix's normal checks and Deferred Apps does not turn any of them off. If you turned off `require-sigs`, that applies here too.

These things are not verified:

- A signature only says which cache a package came from. It does not say that the app is harmless.
- A rebuild does not check that an app can be downloaded or built.
- The release tags are not signed. Your lock file protects you from later changes to a release.
- With `apps`, the launcher starts whatever the flake reference points to at that moment. Unfree packages are evaluated with `--impure`, so environment variables can influence them.
- Vulnerability scanners that only read the closure of your system do not see deferred apps.

Please report security problems as described in [SECURITY.md](../SECURITY.md).

## What can go wrong

| What you see | Likely reason | What to do |
|---|---|---|
| You click and nothing seems to happen | The download is running and you missed the notification | Wait, or run the command in a terminal to see the progress |
| The app does not start without a network | It is not downloaded yet, was updated or was garbage collected | [Fetch it ahead of time](cli.md), or install it normally |
| The first launch takes very long | No cache has the package, so your machine builds it | Wait, or install it normally |
| An unfree or changed package fails to start | It has to be built and its build recipe is gone | [Build it yourself](limits.md#unfree-and-custom-packages-can-lose-their-build-recipe) and set [`keepDrv = true`](options.md#packages-that-no-cache-has) |
| The message says that the app "lacks the configured executable" | The package does not name its main program | Set [`exe`](options.md#terminal-commands) |
| It fails for one user only | That user may not use the Nix daemon | Install the app normally, or see [restricted users](selinux.md) |
| Menu launchers don't start with [flatnix](https://github.com/WitteShadovv/flatnix) enabled | flatnix puts the launcher in its sandbox | See [flatnix](flatnix.md) |

If the disk fills up during a download, the app does not start. The packages that did arrive stay, so the disk can remain nearly full. Run `nix-collect-garbage` to free space. It also removes other apps that no GC root protects. `minFreeSpaceMb` refuses downloads that would leave too little space.

[When a launch fails](limits.md#when-a-launch-fails) explains the error messages. [Limits](limits.md) has the full list.

## How to remove it

For one app, take it off the list and add it to `environment.systemPackages` or `home.packages`. Nix does not download it again if you already have that version.

To remove everything:

1. Delete the `programs.deferredApps` settings, the module import and the flake input. Then rebuild.
2. Each user deletes the links and logs:

   ```bash
   rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/deferred-apps" \
     "${XDG_STATE_HOME:-$HOME/.local/state}/deferred-apps"
   ```

3. If you used one of these options, delete its directory as root:

   | Option | Directory |
   |---|---|
   | `systemFetch` | `/var/lib/deferred-apps-fetch` |
   | `search` with flatnix | `/var/lib/deferred-apps-search` |
   | `keepCompressed` | `/var/lib/deferred-apps-compressed` |
   | `paths` | `/var/lib/deferred-apps-paths` and the empty directories in `/deferred` |

4. Run `nix-collect-garbage` to free the disk space.

Older generations of your system still contain the launchers. `sudo nix-collect-garbage -d` deletes those generations, and you can no longer roll back to them. For Home Manager run it without `sudo`.

Settings and files that the apps wrote to your home folder stay.

## Common questions

### Why not comma or `nix run`?

In a terminal they are a good choice. Deferred Apps is for apps you look for in the menu. See [Comparison](comparison.md).

### Does garbage collection delete my apps?

Yes, by default, and the next launch downloads them again. `gcRoot = true` keeps them until you remove the links. `keepFor = "60d"` keeps the ones you use. After an update the next launch moves the link to the new version.

### Does it work with Spotify and Discord?

Yes. No public cache has them, so your machine builds them at first launch. The system keeps their build recipes by default, which takes 12 to 20 MiB. The vendor's files are downloaded at first launch, so install an app normally if it must always be there.

### Does a rebuild still prove that my system works?

Your configuration still decides the exact version. The rebuild does not show if an app can be downloaded and built. To check that before a switch or in CI, [build all apps at once](options.md#build-all-apps-at-once).

### When is it worth it?

It pays off for a few large apps that you open a few times a year. The rebuild downloads 32 MB of icons and build tools for one app or many. Next to a GNOME-like desktop, a normal install of GIMP is 107 MB and Blender is 709 MB.
