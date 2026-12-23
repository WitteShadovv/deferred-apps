# Placeholder. Replace this file with your own configuration:
#
#   cp /etc/nixos/configuration.nix /etc/nixos/hardware-configuration.nix .
#
# Until you do, building the system stops with the message below, so that you
# cannot switch to a system without your disks, users and settings.
{ config, lib, ... }:
{
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  system.stateVersion = lib.trivial.release;

  assertions = [
    {
      assertion = config.fileSystems ? "/";
      message = ''
        configuration.nix is still the placeholder from the template. Copy your own files over it:
          cp /etc/nixos/configuration.nix /etc/nixos/hardware-configuration.nix .
      '';
    }
  ];
}
