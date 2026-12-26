# Home Manager

Here are two complete flakes, one for each way to use Home Manager. The [options](options.md) are the same as on NixOS. Only [folders](deferred-folders.md), [compressed copies](options.md#compressed-copies) and the [fetch service](selinux.md#the-fetch-service) need the NixOS module. Import it as well if you use [nixos-selinux](selinux.md#on-nixos-selinux).

There is also a [template](../templates/README.md#home-manager) for the standalone version.

## Standalone

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.7.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    homeConfigurations.myuser = home-manager.lib.homeManagerConfiguration {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      modules = [
        ./home.nix
        deferred-apps.homeManagerModules.default
        ({ pkgs, ... }: {
          programs.deferredApps = {
            enable = true;
            packages = with pkgs; [ blender obs-studio gimp ];
          };
        })
      ];
    };
  };
}
```

Replace `myuser` and run this in the directory of the flake:

```bash
home-manager switch --flake .#myuser
```

If you don't have the `home-manager` command yet:

```bash
nix run github:nix-community/home-manager -- switch --flake .#myuser
```

On other distributions the menu entries only show up if `XDG_DATA_DIRS` of your desktop session includes your Nix profile.

## As a NixOS module

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.7.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, deferred-apps, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        home-manager.nixosModules.home-manager
        {
          home-manager.users.myuser = { pkgs, ... }: {
            imports = [ deferred-apps.homeManagerModules.default ];
            home.stateVersion = "26.11";  # keep your existing value
            programs.deferredApps = {
              enable = true;
              packages = with pkgs; [ blender obs-studio gimp ];
            };
          };
        }
      ];
    };
  };
}
```

Replace `myhost` and `myuser`. The user must exist in your `configuration.nix`. Then rebuild:

```bash
sudo nixos-rebuild switch --flake .#myhost
```
