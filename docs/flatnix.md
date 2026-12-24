# Deferred apps and flatnix

[flatnix](https://github.com/WitteShadovv/flatnix) runs the GUI apps you
install in a sandbox. It decides by looking at the installed package. For a
deferred app that package is only a launcher, so the two projects do not work
together by themselves. With both enabled and nothing else set:

| Launcher | What happens |
|---|---|
| `packages`, `apps`, `extraApps` | **Does not start.** flatnix puts the launcher into a sandbox, where it cannot download anything. |
| `cliPackages`, `cliApps`, `cliOnly = true` | **Starts the app without a sandbox**, even an app that flatnix would sandbox when installed normally. |
| Any of these, started through [`launchers.<name>`](options.md#use-an-app-elsewhere-in-the-configuration), for example at login | **Starts the app without a sandbox.** flatnix only changes installed packages, and this is the launcher before that change. |

deferred-apps prints a warning with the names when you rebuild, but not while
`programs.deferredApps.enable` is `false`, where `launchers` works too. You can:

- install these apps normally, so that flatnix wraps them. This is the tested
  way to run an app in flatnix's sandbox.
- try recipe mode, described below.
- accept it, and add the names to `programs.deferredApps.flatnix.ignore`.

## Recipe mode (experimental)

```nix
programs.deferredApps = {
  enable = true;
  flatnix.enable = true;          # off by default
  packages = [ pkgs.gnome-calculator ];
};
security.flatnix.enable = true;
```

What happens:

1. **Rebuild.** For each app the system stores a *recipe*: flatnix's build
   instructions for the sandbox of the real app, and the tools they need. The
   app itself is not downloaded.
2. **First launch.** The launcher downloads the app, builds the sandbox
   wrapper on your machine, checks it and starts the app through it. The
   download and the build run outside the app's sandbox, the app does not.
3. **Later launches.** The launcher asks Nix for the wrapper again and starts
   it. Asking Nix took less than 0.1 s [in our test](measurements.md#flatnix-recipe-mode), and it needs no
   network.

This also applies to an app that is started through `launchers.<name>`.

The app gets the app ID, the permissions and the data directory that flatnix
gives the installed app. Settings in `security.flatnix.apps.<name>` apply, with
the name of the real package. Changing them builds a new wrapper on the next
launch, without a new download. flatnix warns at rebuild that such an entry
matches no installed package and has no effect, and suggests
`deferred-<name>`. For deferred apps that is wrong: keep the real name.

### When an app is refused

The launcher starts an app only if flatnix's own manifest says that it is
sandboxed. The rules are those of `flatnix run`, with one difference: the program
may be in another output of the wrapper than the manifest. In every other case it
prints the reason and starts nothing. It never falls back to a start without a
sandbox.

At evaluation, these stop the rebuild with an error:

- apps given by name (`apps`, `cliApps`, `extraApps` without `package`). Use
  `packages` or `extraApps.<name>.package`.
- FHS packages (`buildFHSEnv`, for example Steam) and packages with
  `propagatedUserEnvPkgs`
- packages that your flatnix configuration excludes or disables
- packages that are already flatnix wrappers. Pass the original package.
- a flatnix version with an unknown internal format

On first launch, after the download:

- packages without a sandbox, such as command line tools. Only the downloaded
  files show this. List such tools in `flatnix.ignore`:

  ```nix
  programs.deferredApps = {
    cliPackages = [ pkgs.ripgrep ];
    flatnix.ignore = [ "ripgrep" ];   # starts without a sandbox
  };
  ```

### Opening files

Opening a file from the desktop (double click, "Open with") hands that file to
the sandbox. A file name on the command line does not, as with every flatnix app:
the app sees the file only if its permissions allow it.

If an app has several desktop entries, the launcher uses the one for its
program. Set another one with
`programs.deferredApps.flatnix.desktopIds.<name> = "other.desktop";`.

### What you give up

- **You see permissions later.** flatnix's report at rebuild lists these
  launchers as excluded. The app ID, broad permissions and build errors are only
  known after the first launch.
- **The sandbox is flatnix's, no more and no less.** Its limits apply, see its
  documentation. Recipe mode does not hide which apps you have: launchers,
  recipes and downloads show their names.
- **Your own Nix settings do not apply.** Downloads and builds use only the
  system's `nix.conf`. Binary caches, keys and passwords from
  `~/.config/nix/nix.conf` or `$NIX_CONFIG` are ignored: set them in
  `nix.settings`. The reason is that this file can name a library that Nix loads,
  outside any sandbox.
- **Your account is trusted.** The launcher takes no paths, programs or Nix
  settings from your home directory. That protects the launcher, not your
  account. An app that can write to your whole home directory has other ways out,
  such as `~/.bashrc` or a desktop entry that hides this one. Write access to
  `~/.config/nix` or all of `~/.config` is enough, too: the next Nix command that
  you run yourself loads what the app put there. Do not give apps such access.
  `preDownloadCheck` runs with your `PATH`, so use absolute paths in it.
- **More on the disk.** The recipe brings flatnix's build tools into the
  system: [about 290 MiB](measurements.md#flatnix-recipe-mode) in total, half of it Python. Most desktop systems have
  a good part of it already, and all recipes share it.
- **Local builds must work.** The Nix daemon has to accept your user and build
  on this machine. Remote-only builders and `max-jobs = 0` are not supported.
- **Desktop integration of the app is missing**: D-Bus activation and search
  providers, as with every deferred app. File types are there only if you set
  `mimeTypes` or if they are [known without a download](options.md#desktop-entries).
  Extra entries in the menu of the launcher icon ("New window") are left out.
- **Some launcher options are not supported.** `confirmDownload`,
  `minFreeSpaceMb`, `actions`, `updates = "background"` and
  `openAfterDownload = "ask"` are errors in recipe mode.

Apps in [`preload`](../README.md#apps-that-must-work-offline) also start without a
network the first time: only the sandbox wrapper is still built then.

With `gcRoot = true` or `keepFor` one GC root keeps the app and its wrapper.

### Home Manager

Works the same way with flatnix's Home Manager module in the same
configuration. flatnix's NixOS module alone does not cover deferred apps from
Home Manager.

### What was tested

`tests/flatnix` is a flake of its own, so deferred-apps itself does not depend on
flatnix. Its lock file names the flatnix revision that was tested.

```bash
nix flake check ./tests/flatnix                 # evaluation, real apps, recipes
nix build ./tests/flatnix#vmTests.recipe -L     # first launch in a VM, needs KVM
```

The VM test uses small stand-in apps. Not tested: real GUI apps on a desktop,
Electron apps and browsers beyond the evaluation, starting an app that was
installed by Home Manager, nixos-selinux in enforcing mode, NAILS sessions, and
aarch64.
