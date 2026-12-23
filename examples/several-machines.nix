# Situation: several machines share one configuration, but each is used for
# different things. Every app is in the menu everywhere. Each machine installs
# the ones it uses often, and the others are downloaded only if someone opens them.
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
# Tell the people who use these machines: the first launch waits for the whole
# download. v0.3.0 shows at most one notification meanwhile, v0.4.0 (not released
# yet) also the size and the progress. They must also be allowed to use the Nix
# daemon (`nix.settings.allowed-users`, by default everyone).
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
  # A name that is not in the catalogue is an error, so typos do not go unnoticed.
  environment.systemPackages = lib.attrVals installed catalogue;

  programs.deferredApps = {
    enable = true;
    iconTheme.enable = false;
    packages = lib.attrValues (removeAttrs catalogue installed);
  };
}
