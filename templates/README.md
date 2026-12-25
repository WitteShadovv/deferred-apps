# Templates

Starting points for `nix flake init`. Each one defers Blender, OBS Studio and GIMP. Edit the list in `deferred-apps.nix` before you switch.

| You have | Template | Files |
|---|---|---|
| a flake for NixOS or Home Manager | `add` (default) | `deferred-apps.nix` |
| NixOS without a flake | `nixos` | `flake.nix`, `configuration.nix` (placeholder), `deferred-apps.nix` |
| Home Manager without a flake, or Nix on another distribution | `home-manager` | `flake.nix`, `home.nix`, `deferred-apps.nix` |

`nix flake init` does not overwrite existing files. In a Git repository, run `git add` on the files you copy or create. Nix ignores untracked files there.

The commands need the `nix-command` and `flakes` features. This turns them on until you close the terminal:

```bash
export NIX_CONFIG="extra-experimental-features = nix-command flakes"
```

To keep them on, set `nix.settings.experimental-features = [ "nix-command" "flakes" ];` on NixOS. On other systems add `experimental-features = nix-command flakes` to `~/.config/nix/nix.conf`.

## Add to an existing flake

In the directory of your configuration:

```bash
nix flake init -t github:WitteShadovv/deferred-apps
```

This adds `deferred-apps.nix`. Then change your `flake.nix` in three places:

```nix
# 1. In `inputs`:
deferred-apps = {
  url = "github:WitteShadovv/deferred-apps/v0.6.0";
  inputs.nixpkgs.follows = "nixpkgs";
};

# 2. In the arguments of `outputs`:
{ nixpkgs, deferred-apps, ... }:

# 3. In `modules`:
deferred-apps.nixosModules.default # with Home Manager: homeManagerModules
./deferred-apps.nix
```

If you use Home Manager as a NixOS module, you can import both lines from step 3 in `home-manager.users.<name>.imports` instead. Use `homeManagerModules` there.

## NixOS

```bash
mkdir ~/nixos && cd ~/nixos
nix flake init -t github:WitteShadovv/deferred-apps#nixos
cp /etc/nixos/configuration.nix /etc/nixos/hardware-configuration.nix .
```

Also copy other files that your configuration imports. Imports such as `<home-manager/nixos>` do not work in a flake. Add them as inputs instead.

The template follows nixos-unstable. If you are on a stable release, change the `nixpkgs` input in `flake.nix` before you switch, for example to `github:NixOS/nixpkgs/nixos-26.11`. Otherwise your whole system moves to unstable.

Replace `myhost` in `flake.nix`, then:

```bash
sudo nixos-rebuild switch --flake .#myhost
```

The build stops with a message until you replace the `configuration.nix` of the template with your own.

## Home Manager

```bash
mkdir ~/home && cd ~/home
nix flake init -t github:WitteShadovv/deferred-apps#home-manager
```

The template follows nixos-unstable and the matching Home Manager branch. If you are on a stable release, change both inputs in `flake.nix` before you switch. For example use `github:NixOS/nixpkgs/nixos-26.11` and `github:nix-community/home-manager/release-26.11`.

Replace `myuser` in `flake.nix` and `home.nix`, or copy your own `home.nix` here. Then:

```bash
nix run github:nix-community/home-manager -- switch --flake .#myuser
```

Outside NixOS, read the comment in `home.nix` about menu entries.

## Update

Change the version in the `deferred-apps` input and read the [release notes](../CHANGELOG.md). Use `github:WitteShadovv/deferred-apps/development` to try changes before a release.

## Undo

Remove the two lines from `modules` and switch again. Downloaded apps stay in the Nix store until garbage collection.
