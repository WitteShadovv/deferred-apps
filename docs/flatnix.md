# Deferred apps and flatnix

[flatnix](https://github.com/WitteShadovv/flatnix) runs installed GUI apps in a sandbox. For a deferred app it only sees the launcher, so you have to choose how the two work together. With both enabled and nothing else set:

| Launcher | What happens |
|---|---|
| `packages`, `apps`, `extraApps` | Does not start. The launcher is in the sandbox and cannot download anything there. |
| `cliPackages`, `cliApps`, `cliOnly = true` | Starts the app without a sandbox. |
| Any of these, started through [`launchers.<name>`](options.md#use-an-app-elsewhere-in-the-configuration), for example at login | Starts the app without a sandbox. |

The rebuild warns about these apps by name if `programs.deferredApps.enable` is on. You can:

- install the apps normally, so that flatnix wraps them
- use recipe mode
- accept it and add the names to `programs.deferredApps.flatnix.ignore`

Apps from the [app search](../search/README.md#in-the-sandbox-of-flatnix) always start in the sandbox. This needs none of the settings below.

## Recipe mode

```nix
programs.deferredApps = {
  enable = true;
  flatnix.enable = true;
  packages = [ pkgs.gnome-calculator ];
};
security.flatnix.enable = true;
```

1. At the rebuild, the system stores flatnix's build instructions for the sandbox of each app. The app is not downloaded.
2. At the first launch, the launcher downloads the app, builds the sandbox wrapper on your machine and checks it. This runs outside the app's sandbox. The app then starts inside it.
3. At later launches, the launcher asks Nix for the wrapper again and starts it. This took [less than 0.1 s](measurements.md#flatnix-recipe-mode) and needs no network.

An app started through `launchers.<name>` gets the sandbox too.

The app has the same app ID, permissions and data directory as if you installed it with flatnix. Settings in `security.flatnix.apps.<name>` apply, with the name of the real package. flatnix warns that such an entry matches no installed package and suggests `deferred-<name>`. Keep the real name.

### When an app is refused

The launcher only starts an app if flatnix's manifest says that it is sandboxed. Otherwise it prints the reason and starts nothing. The one exception is an app that you chose to run [without the sandbox](#ask-at-the-first-launch).

These stop the rebuild with an error:

- apps given by name (`apps`, `cliApps`, `extraApps` without `package`)
- FHS packages (`buildFHSEnv`, for example Steam) and packages with `propagatedUserEnvPkgs`
- packages that your flatnix configuration excludes or disables
- packages that are already flatnix wrappers
- a flatnix version with an unknown internal format

Command-line tools have no flatnix sandbox and are refused at the first launch. List them in `flatnix.ignore` to start them without a sandbox:

```nix
programs.deferredApps = {
  cliPackages = [ pkgs.ripgrep ];
  flatnix.ignore = [ "ripgrep" ];   # starts without a sandbox
};
```

### Ask at the first launch

```nix
programs.deferredApps.flatnix.ask = true;   # or only some apps: [ "gimp" ]
```

The launcher then asks how the app should run, before it downloads anything:

> **How should Gimp run?**<br>
> The sandbox limits what it can access.<br>
> [In a sandbox] [Without a sandbox]

In a terminal it asks there. Your answer is stored and applies to all later launches. An app without the sandbox has your full user rights.

If you close the question, nothing starts and the next click asks again. If two minutes pass or your desktop has no buttons in notifications, the app starts in the sandbox. The next launch asks again. With `showNotification = false` only a terminal can ask.

To change the answer later, use the [`deferred-apps` command](cli.md#run-an-app-with-or-without-the-sandbox). Leave `flatnix.ask` off if your users have to use the sandbox.

### Opening files

Opening a file from the desktop hands that file to the sandbox. A file name on the command line does not. The app then sees the file only if its permissions allow it, as with every flatnix app.

If an app has several desktop entries, the launcher uses the one for its program. To pick another one set `programs.deferredApps.flatnix.desktopIds.<name> = "other.desktop";`.

### Limits

- flatnix's report at the rebuild lists these launchers as excluded. You see the app ID, broad permissions and build errors after the first launch.
- Launchers, recipes and downloads show which apps you have.
- Downloads and builds only use the system's `nix.conf`, or the one in `$NIX_CONF_DIR` if your session sets that. Set binary caches, keys and passwords in `nix.settings`. Your own `~/.config/nix/nix.conf` and `$NIX_CONFIG` are ignored, because they can name a library that Nix loads outside the sandbox.
- The launcher does not protect your account from an app that can write to your home directory. Such an app can change `~/.bashrc` or hide this desktop entry with its own. With `flatnix.ask` it can also change your answer in `~/.local/state/deferred-apps` and start without the sandbox next time. With write access to `~/.config` or `~/.config/nix`, your next Nix command loads what the app put there. Do not give apps this access.
- The recipes add up to [about 290 MiB](measurements.md#flatnix-recipe-mode) of build tools to the system. All recipes share them.
- The Nix daemon has to build on this machine. `max-jobs = 0` and remote-only builders do not work.
- D-Bus activation, search providers and extra entries such as "New window" are missing. File types are there if you set `mimeTypes` or if nixpkgs [defines them in the package](options.md#desktop-entries).
- `confirmDownload`, `minFreeSpaceMb`, `actions`, `updates = "background"` and `openAfterDownload = "ask"` stop the rebuild with an error.
- A [second click](options.md#a-second-click-and-stopping-a-download) during a download starts a second copy. You cannot stop the download from the desktop or with `deferred-apps stop`.

With `gcRoot = true` or `keepFor`, one GC root keeps the app and its wrapper.

### Home Manager

Recipe mode works the same way with flatnix's Home Manager module in the same configuration. flatnix's NixOS module does not cover deferred apps from Home Manager.

### Tests

`tests/flatnix` is a flake of its own, so deferred-apps does not depend on flatnix. Its lock file names the tested flatnix revision. The VM test uses small apps on x86_64.

```bash
nix flake check ./tests/flatnix                 # evaluation, real apps, recipes
nix build ./tests/flatnix#vmTests.recipe -L     # first launch in a VM, needs KVM
nix build ./tests/flatnix#vmTests.search -L     # an app from the search in a VM
nix build ./tests/flatnix#vmTests.search-home-manager -L   # with Home Manager alone
```
