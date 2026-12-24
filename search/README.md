# App search (trial)

Search for an app by name or purpose, pick it, confirm, and it downloads and starts. Nothing is added to your configuration.

This is a trial. It knows about 270 apps from a hand-made list, and commands, files and texts can change at any time. You can search with English and with common German words. The other parts of Deferred Apps do not use it.

```console
$ deferred-apps search video editor
$ deferred-apps open shotcut        # asks in a window, shows progress, starts the app
$ deferred-apps run shotcut --yes   # the same without a window
```

The names are those of nixpkgs, such as `kdePackages.kdenlive`. If you type the name of the app instead, the command suggests the right one.

An app that you have accepted once and that is still on disk starts at once. When your nixpkgs changes and brings another version or package, you are asked again. Without a network, the version that you have accepted starts.

`--yes` accepts whatever your nixpkgs has for the app. `--accept PATH` accepts only this store path, and shows the plan again if it is a different one.

## Try it without installing

You need Nix with the features `nix-command` and `flakes`, and a checkout of the branch that has the `search` directory. Run these commands in the checkout:

```bash
nix shell .#deferred-apps-search
deferred-apps open localsend
```

The command is gone when you close this shell. Nix must be in your `PATH`. With flatnix on the system only searching works, see [Known limits](#known-limits).

## Search in the Noctalia launcher

You need Noctalia 5 with plugin API 24 or newer. It was tested with 5.4.1.

### Enable

1. Install the package in your profile, so that it is not garbage collected while you use it:

   ```bash
   nix profile add .#deferred-apps-search
   ```

2. Link the plugin into the local plugins of Noctalia:

   ```bash
   mkdir -p ~/.local/share/noctalia/plugins
   ln -s "$(dirname "$(dirname "$(command -v deferred-apps)")")/share/noctalia-plugin/deferred-apps-search" ~/.local/share/noctalia/plugins/deferred-apps-search
   ```

   The link points into your profile, so it stays right when you update the package.

3. Enable it:

   ```bash
   noctalia msg plugins enable deferred-apps/search
   ```

Open the launcher and type `/get video editor`. Enter opens the question for a new app and starts a ready one. In the question, Enter means Cancel: press Tab first, or click, to accept.

To see the apps in the normal search too, without `/get`, add this to your `config.toml`:

```toml
[shell.launcher.providers."deferred-apps/search:apps"]
global = true
```

Messages such as "No app found" then appear in the normal search too.

Step 3 makes Noctalia write a complete `enabled` list under `[plugins]` to `~/.local/state/noctalia/settings.toml`. That list wins over the one in your `config.toml`. If Nix manages your `config.toml`, add `"deferred-apps/search"` to `plugins.enabled` there instead and skip step 3.

### Remove

```bash
noctalia msg plugins disable deferred-apps/search
rm ~/.local/share/noctalia/plugins/deferred-apps-search
nix profile remove deferred-apps-search
```

If the list `enabled` was not in `~/.local/state/noctalia/settings.toml` before, delete that line too. Otherwise later changes to `plugins.enabled` in your `config.toml` have no effect.

To forget the accepted apps, and to let the next garbage collection remove them:

```bash
rm -rf ~/.local/state/deferred-apps/get ~/.cache/deferred-apps/get
```

## Which nixpkgs

Apps come from the `nixpkgs` entry of your flake registry. Set `DEFERRED_APPS_NIXPKGS` to a path or flake reference to use another one. The question shows the revision, and a warning if it is not pinned. Your overlays and your nixpkgs configuration are not used.

The lookup happens before the question. While it runs, code in nixpkgs cannot build anything, use the network, or read files outside of nixpkgs. An unpinned nixpkgs is downloaded first.

## Known limits

- With [flatnix](../docs/flatnix.md) on the system, every start is refused, because the app would run outside its sandbox. Searching works, and the launcher says in the first row that starting does not.
- Apps that need a NixOS option, such as Steam, only show that option.
- The disk space in the question is for everything that is downloaded, unpacked. For proprietary apps the size is unknown and the progress bar has no percentage.
- Free apps that no binary cache has are refused. They are never built.
- Insecure and broken apps are refused.
- Looking up an app asks your binary caches about it. Searching uses no network.
- If Noctalia runs as a systemd service, restarting that service also ends downloads and apps that were started from it.
- The windows come from zenity and look like GNOME. Lookup, question and progress are separate windows.
- The app list was made for x86_64-linux and one revision of nixpkgs. With another revision, an app can be missing from the cache.
- Thunderbird is not in the list, because cache.nixos.org does not have it for that revision.
