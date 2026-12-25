# Tests of recipe mode with the real flatnix. A flake of its own, so that
# flatnix and Home Manager stay out of the lock files of deferred-apps users.
#
#   nix flake check ./tests/flatnix             evaluation and small builds
#   nix build ./tests/flatnix#vmTests.recipe -L first launch in a VM (needs KVM)
#   nix build ./tests/flatnix#vmTests.search -L an app from the search in a VM
#   nix build ./tests/flatnix#vmTests.search-home-manager -L the same without the
#     NixOS modules of flatnix and deferred-apps
#
# recipe mode uses an internal attribute of flatnix, so the lock pins the
# revision it was tested with. Update it with `nix flake update` here.
{
  description = "deferred-apps with the real flatnix (tests only)";

  inputs = {
    deferred-apps = {
      url = "path:../..";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flatnix.url = "github:WitteShadovv/flatnix/development";
    nixpkgs.follows = "flatnix/nixpkgs";
  };

  outputs =
    {
      nixpkgs,
      flatnix,
      deferred-apps,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
      args = system: {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit flatnix deferred-apps;
      };
    in
    {
      checks = forAllSystems (system: import ./eval.nix (args system));
      legacyPackages = forAllSystems (system: {
        vmTests = {
          recipe = import ./vm.nix (args system);
          search = import ./search.nix (args system);
          search-home-manager = import ./search.nix (args system // { homeManager = true; });
        };
      });
    };
}
