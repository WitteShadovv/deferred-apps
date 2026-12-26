{
  description = "Home Manager configuration with deferred apps";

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

  outputs =
    {
      nixpkgs,
      home-manager,
      deferred-apps,
      ...
    }:
    {
      # Replace "myuser" with your user name, here and in home.nix.
      homeConfigurations.myuser = home-manager.lib.homeManagerConfiguration {
        pkgs = nixpkgs.legacyPackages.x86_64-linux; # or aarch64-linux
        modules = [
          ./home.nix
          deferred-apps.homeManagerModules.default
          ./deferred-apps.nix
        ];
      };
    };
}
