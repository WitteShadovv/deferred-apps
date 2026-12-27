# CLI-Only Mode Tests
#
# Launchers with cliOnly have no desktop entry and no icon.
#
{ helpers, pkgs }:

let
  inherit (helpers)
    deferredAppsLib
    mkLauncherCheck
    mkClosureCheck
    ;

in
{
  # No desktop entry and no icon, see mkLauncherCheck
  cli-mode-files = mkLauncherCheck "cli-mode-files" [
    {
      args = {
        package = pkgs.ripgrep;
        cliOnly = true;
      };
      commands = [ "rg" ];
    }
    {
      args = {
        pname = "fd";
        cliOnly = true;
      };
      commands = [ "fd" ];
    }
  ];

  # CLI-only closure doesn't contain icon theme
  cli-mode-no-icon-theme-closure =
    mkClosureCheck "cli-mode-no-icon-theme-closure"
      (deferredAppsLib.mkDeferredApp {
        package = pkgs.ripgrep;
        cliOnly = true;
      })
      {
        forbiddenPatterns = [ "papirus" ];
        maxPaths = 3; # Just wrapper, symlink, and bash
      };
}
