# Templates

Starting points for `nix flake init`. They pin v0.4.0, the latest release.

Each one defers Blender, OBS Studio and GIMP. Edit the list in `deferred-apps.nix` before you switch.

| You have | Template | Files |
|---|---|---|
| a flake for NixOS or Home Manager | `add` (default) | `deferred-apps.nix` |
| NixOS without a flake | `nixos` | `flake.nix`, `configuration.nix` (placeholder), `deferred-apps.nix` |
| Home Manager without a flake, or Nix on another distribution | `home-manager` | `flake.nix`, `home.nix`, `deferred-apps.nix` |

`nix flake init` does not overwrite files that already exist. If your configuration is in a Git repository, run `git add` on the files you copy or create, because Nix ignores untracked files there.

The commands need the `nix-command` and `flakes` features, which are off in a default Nix installation. This turns them on until you close the terminal:

```bash
export NIX_CONFIG="extra-experimental-features = nix-command flakes"
```

To keep them on, set `nix.settings.experimental-features = [ "nix-command" "flakes" ];` on NixOS, or add `experimental-features = nix-command flakes` to `~/.config/nix/nix.conf` elsewhere.

## Add to an existing flake

In the directory of your configuration:

```bash
nix flake init -t github:WitteShadovv/deferred-apps
```

This adds one file, `deferred-apps.nix`. Then change your `flake.nix` in three places:

```nix
# 1. In `inputs`:
deferred-apps = {
  url = "github:WitteShadovv/deferred-apps/v0.4.0";
  inputs.nixpkgs.follows = "nixpkgs";
};

# 2. In the arguments of `outputs`:
{ nixpkgs, deferred-apps, ... }:

# 3. In `modules`:
deferred-apps.nixosModules.default # with Home Manager: homeManagerModules
./deferred-apps.nix
```

If you use Home Manager as a NixOS module, you can import both lines from 3 in `home-manager.users.<name>.imports` instead.

## NixOS

```bash
mkdir ~/nixos && cd ~/nixos
nix flake init -t github:WitteShadovv/deferred-apps#nixos
cp /etc/nixos/configuration.nix /etc/nixos/hardware-configuration.nix .
```

Copy any other files your configuration imports, too. Imports in angle brackets, such as `<home-manager/nixos>`, do not work in a flake: add them as inputs instead.

**On a stable release, change the `nixpkgs` input in `flake.nix` now**, for example to `github:NixOS/nixpkgs/nixos-26.11`. The template follows nixos-unstable, so the next command would move your whole system there.

Replace `myhost` in `flake.nix`, then:

```bash
sudo nixos-rebuild switch --flake .#myhost
```

The `configuration.nix` in the template is a placeholder: until you replace it, the build stops with a message instead of giving you a system without your disks and users.

## Home Manager

```bash
mkdir ~/home && cd ~/home
nix flake init -t github:WitteShadovv/deferred-apps#home-manager
```

**On a stable release, change both inputs in `flake.nix` now**, for example to `github:NixOS/nixpkgs/nixos-26.11` and `github:nix-community/home-manager/release-26.11`. The template follows nixos-unstable and the matching Home Manager branch.

Replace `myuser` in `flake.nix` and `home.nix`, or copy your own `home.nix` here. Then:

```bash
nix run github:nix-community/home-manager -- switch --flake .#myuser
```

Outside NixOS, read the comment in `home.nix` about menu entries. We have not tested other distributions.

## A newer version

To update, change the version in the `deferred-apps` input and read the [release notes](../CHANGELOG.md). To try changes before a release, write `github:WitteShadovv/deferred-apps/development` there. That branch can change at any time; `flake.lock` keeps the revision you got.

## Undo

Remove the two lines from `modules` and switch again. Downloaded apps stay in the Nix store until garbage collection.
