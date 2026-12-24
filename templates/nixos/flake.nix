{
  description = "NixOS configuration with deferred apps";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    deferred-apps = {
      url = "github:WitteShadovv/deferred-apps/v0.4.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { nixpkgs, deferred-apps, ... }:
    {
      # Replace "myhost" with your host name.
      nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
        modules = [
          ./configuration.nix
          deferred-apps.nixosModules.default
          ./deferred-apps.nix
        ];
      };
    };
}
