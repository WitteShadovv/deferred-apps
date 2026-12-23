# Situation: you want to defer unfree apps such as Spotify and Discord.
#
# Think twice. cache.nixos.org has no builds of them, so the first launch fetches
# the vendor's files and builds the package on your machine. That needs the build
# recipe (.drv file), which exists on the machine that evaluated the configuration
# until garbage collection removes it. If the recipe is gone, the launch fails.
#
# To do the slow part right after a rebuild, while the recipe is there:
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
    iconTheme.enable = false;
    packages = with pkgs; [
      discord
      spotify
    ];

    # Garbage collection keeps an app once you have opened it. In v0.3.0 this
    # keeps the version you opened first, also after updates; v0.4.0 (not released
    # yet) moves on to the new version. To release it, delete its link in
    # ~/.local/share/deferred-apps/gcroots/.
    gcRoot = true;

    # Needs v0.4.0: garbage collection also keeps the build recipes, about 20 MiB.
    # keepDrv = true;
  };
}
