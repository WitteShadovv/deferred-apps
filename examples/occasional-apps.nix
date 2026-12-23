# Situation: a few large apps for occasional work. You want them in the menu, in
# the right section, but not in every update.
#
# For NixOS and Home Manager.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;
    iconTheme.enable = false;

    # Enough for most apps. Their entries usually land in a general section of the menu.
    packages = with pkgs; [
      gimp
      libreoffice
    ];

    # For apps with their own settings. With v0.3.0, do not repeat them in `packages`.
    extraApps = {
      blender = {
        package = pkgs.blender;
        categories = [
          "Graphics"
          "3DGraphics"
        ];
      };
      kicad = {
        package = pkgs.kicad;
        desktopName = "KiCad";
        categories = [
          "Development"
          "Electronics"
        ];
      };
    };
  };
}
