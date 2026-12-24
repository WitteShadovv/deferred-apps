# Unfree apps such as Spotify and Discord.
#
# cache.nixos.org does not have them. The first launch fetches the vendor's files and
# builds the package on your machine. The system keeps the build recipes for that, which
# takes about 20 MiB. To build a package right after a rebuild:
#
#   nix build --no-link .#nixosConfigurations.myhost.pkgs.spotify
#
# For NixOS. In standalone Home Manager use .#homeConfigurations.myuser.pkgs.spotify.
{ lib, pkgs, ... }:
{
  # Allows only these. Discord consists of two packages. If you already set this option
  # elsewhere, add the names there.
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "discord"
      "discord-unwrapped"
      "spotify"
    ];

  programs.deferredApps = {
    enable = true;
    packages = with pkgs; [
      discord
      spotify
    ];

    # Garbage collection keeps the apps you have opened. To release one, delete its link
    # in ~/.local/share/deferred-apps/gcroots/.
    gcRoot = true;
  };
}
