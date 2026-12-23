# Situation: the system follows a stable release, but one large app should come
# from nixos-unstable. A second nixpkgs often brings its own copy of shared
# libraries. Deferred, that download waits until you open the app.
#
# For NixOS. Add the second nixpkgs to your flake and pass the inputs on:
#
#   inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
#   inputs.nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
#
#   outputs = inputs: {
#     nixosConfigurations.myhost = inputs.nixpkgs.lib.nixosSystem {
#       specialArgs = { inherit inputs; };
#       modules = [
#         ./configuration.nix
#         inputs.deferred-apps.nixosModules.default
#         ./stable-system-newer-app.nix
#       ];
#     };
#   };
#
# With Home Manager, use `extraSpecialArgs` instead of `specialArgs`.
{ inputs, pkgs, ... }:
let
  unstable = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
in
{
  programs.deferredApps = {
    enable = true;
    iconTheme.enable = false;
    packages = [
      unstable.blender # exactly the version in your flake.lock
      pkgs.gimp # from the stable release
    ];
  };
}
