# Home Manager

Two complete flakes, one for each way to use Home Manager. They pin v0.4.0, the latest release. The [options](options.md) are the same as in the NixOS module, except those for [restricted users](selinux.md), [folders](deferred-folders.md) and [compressed copies](options.md#compressed-copies), which only NixOS has.

If you start from nothing, a [template](../templates/README.md#home-manager) creates the files for the standalone version.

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
      url = "github:WitteShadovv/deferred-apps/v0.4.0";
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
            iconTheme.enable = false;
          };
        })
      ];
    };
  };
}
```

Replace `myuser`, then run this in the directory of the flake:

```bash
home-manager switch --flake .#myuser
```

If the `home-manager` command is not installed yet, use `nix run github:nix-community/home-manager -- switch --flake .#myuser`.

On distributions other than NixOS, your desktop only shows the entries if its session includes your Nix profile in `XDG_DATA_DIRS`. This is not tested.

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
      url = "github:WitteShadovv/deferred-apps/v0.4.0";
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
              iconTheme.enable = false;
            };
          };
        }
      ];
    };
  };
}
```

Replace `myhost` and `myuser`, a user that your `configuration.nix` defines. Then run `sudo nixos-rebuild switch --flake .#myhost`.
