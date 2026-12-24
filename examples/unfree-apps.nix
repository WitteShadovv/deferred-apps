# Situation: you want to defer unfree apps such as Spotify and Discord.
#
# Think twice. cache.nixos.org has no builds of them, so the first launch fetches
# the vendor's files and builds the package on your machine. That needs the build
# recipe (.drv file). Without keepDrv it only exists on the machine that evaluated the
# configuration, until garbage collection removes it, and then the launch fails.
#
# To do the slow part right after a rebuild:
#
#   nix build --no-link .#nixosConfigurations.myhost.pkgs.spotify
#
# For NixOS. In standalone Home Manager use .#homeConfigurations.myuser.pkgs.spotify.
{ lib, pkgs, ... }:
{
  # Allows only these. Discord consists of two packages. If you set this option
  # elsewhere already, add the names there.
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

    # Garbage collection keeps an app once you have opened it. To release it, delete
    # its link in ~/.local/share/deferred-apps/gcroots/.
    gcRoot = true;

    # Garbage collection also keeps the build recipes, about 20 MiB. Since v0.5.0 this
    # is the default for unfree apps.
    keepDrv = true;
  };
}
