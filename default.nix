# Compatibility shim for non-flake usage
#
# This allows importing deferred-apps in traditional Nix setups:
#
#   let
#     deferred-apps = import (fetchTarball {
#       url = "https://github.com/WitteShadovv/deferred-apps/releases/download/<tag>/deferred-apps-<tag>.tar.gz";
#       sha256 = "...";  # README.md has both for the latest release
#     });
#   in
#   # Use as NixOS module:
#   imports = [ deferred-apps.nixosModules.default ];
#
#   # Or as Home Manager module:
#   imports = [ deferred-apps.homeManagerModules.default ];
#
#   # Or use the library directly:
#   deferred-apps.lib.x86_64-linux.mkDeferredApp { pname = "spotify"; }
#
(import (
  let
    lock = builtins.fromJSON (builtins.readFile ./flake.lock);
    nodeName = lock.nodes.root.inputs.nixpkgs;
    nixpkgsLock = lock.nodes.${nodeName}.locked;
    urlBase =
      if nixpkgsLock.type == "github" then
        "https://github.com/${nixpkgsLock.owner}/${nixpkgsLock.repo}"
      else
        throw "Unsupported nixpkgs input type: ${nixpkgsLock.type}";
  in
  fetchTarball {
    url = "${urlBase}/archive/${nixpkgsLock.rev}.tar.gz";
    sha256 = nixpkgsLock.narHash;
  }
) { }).callPackage
  (
    { pkgs, lib }:
    let
      # Import the library
      deferredAppsLib = import ./package.nix { inherit pkgs lib; };

      # Define overlays without recursion
      overlayImpl = final: _prev: {
        deferredApps = import ./package.nix {
          pkgs = final;
          inherit (final) lib;
        };
        deferred-apps = final.callPackage ./cli { };
      };
    in
    {
      # The modules, overlays and library of the flake, and the deferred-apps command
      nixosModules = {
        deferredApps = ./modules/nixos.nix;
        default = ./modules/nixos.nix;
      };

      homeManagerModules = {
        deferredApps = ./modules/home-manager.nix;
        default = ./modules/home-manager.nix;
      };

      overlays = {
        deferredApps = overlayImpl;
        default = overlayImpl;
      };

      # The command to see and manage deferred apps
      packages = {
        ${pkgs.stdenv.hostPlatform.system}.deferred-apps = pkgs.callPackage ./cli { };
      };

      # Library functions for direct use
      lib = {
        ${pkgs.stdenv.hostPlatform.system} = deferredAppsLib;
      };

      # Re-export the raw library for convenience
      inherit (deferredAppsLib) mkDeferredApp mkDeferredApps mkDeferredAppsFrom;
    }
  )
  { }
