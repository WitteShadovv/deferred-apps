# Several machines share one configuration. Every app is in the menu everywhere. Each
# machine installs the ones it uses often and defers the others.
#
# For NixOS. List the apps to install normally when you import the file:
#
#   studio = nixpkgs.lib.nixosSystem {
#     modules = [
#       ./hosts/studio.nix
#       deferred-apps.nixosModules.default
#       (import ./several-machines.nix [ "blender" "audacity" ])
#     ];
#   };
#   office = nixpkgs.lib.nixosSystem {
#     modules = [
#       ./hosts/office.nix
#       deferred-apps.nixosModules.default
#       (import ./several-machines.nix [ "libreoffice" ])
#     ];
#   };
#
# Users must be allowed to use the Nix daemon (`nix.settings.allowed-users`). By default
# everyone is.
installed:
{ lib, pkgs, ... }:
let
  catalogue = {
    inherit (pkgs)
      audacity
      blender
      gimp
      inkscape
      libreoffice
      ;
  };
in
{
  # A name that is not in the catalogue is an error.
  environment.systemPackages = lib.attrVals installed catalogue;

  programs.deferredApps = {
    enable = true;
    packages = lib.attrValues (removeAttrs catalogue installed);
  };
}
