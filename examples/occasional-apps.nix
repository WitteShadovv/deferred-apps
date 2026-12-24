# A few large apps for occasional work, in the right section of the menu.
#
# For NixOS and Home Manager.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;

    # Enough for most apps. Their entries usually land in a general section.
    packages = with pkgs; [
      gimp
      libreoffice
    ];

    # For apps with their own settings.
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
