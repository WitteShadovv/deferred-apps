# CLI-Only Mode Tests
#
# Tests for cliOnly parameter which creates wrappers without desktop files
# or icons, perfect for CLI tools like ripgrep, fd, jq, etc.
#
{ helpers, pkgs }:

let
  inherit (helpers)
    deferredAppsLib
    mkCheck
    mkLauncherCheck
    evalModule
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

  # Module cliPackages option
  cli-mode-module-packages =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          cliPackages = [
            pkgs.ripgrep
            pkgs.fd
          ];
        };
      };
      # Should have at least 2 CLI apps + libnotify
    in
    mkCheck "cli-mode-module-packages" (builtins.length eval.config.environment.systemPackages >= 3);

  # Module cliApps option
  cli-mode-module-apps =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          cliApps = [
            "hello"
            "cowsay"
          ];
        };
      };
      # Should have at least 2 CLI apps + libnotify
    in
    mkCheck "cli-mode-module-apps" (builtins.length eval.config.environment.systemPackages >= 3);

  # CLI-only can be combined with cliPackages and packages
  cli-mode-mixed =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          cliPackages = [ pkgs.ripgrep ]; # CLI-only
          packages = [ pkgs.hello ]; # GUI app (default)
        };
      };
      # Should have: ripgrep (cli), hello (gui), libnotify
    in
    mkCheck "cli-mode-mixed" (builtins.length eval.config.environment.systemPackages >= 3);
}
