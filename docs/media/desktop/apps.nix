{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;
    cli.enable = true;
    packages = with pkgs; [
      audacity
      blender
      inkscape
      krita
      libreoffice
      obs-studio
      pinta
      vlc
    ];
  };
}
