# CLI-Only Mode Tests
#
# Tests for cliOnly parameter which creates wrappers without desktop files
# or icons, perfect for CLI tools like ripgrep, fd, jq, etc.
#
{ helpers, pkgs }:

let
  inherit (helpers)
    deferredAppsLib
    mkBuildCheck
    mkCheck
    evalModule
    mkClosureCheck
    ;

in
{
  # ===========================================================================
  # Test 1: CLI-only has bin symlink (package mode)
  # ===========================================================================
  cli-mode-has-bin =
    mkBuildCheck "cli-mode-has-bin"
      (deferredAppsLib.mkDeferredApp {
        package = pkgs.ripgrep;
        cliOnly = true;
      })
      ''
        test -L "$drvPath/bin/rg" || { echo "FAIL: missing bin symlink"; exit 1; }
        echo "PASS: bin symlink exists"
      '';

  # ===========================================================================
  # Test 2: CLI-only has NO desktop file
  # ===========================================================================
  cli-mode-no-desktop =
    mkBuildCheck "cli-mode-no-desktop"
      (deferredAppsLib.mkDeferredApp {
        package = pkgs.ripgrep;
        cliOnly = true;
      })
      ''
        if [ -d "$drvPath/share/applications" ]; then
          echo "FAIL: cli-only should not have share/applications"
          exit 1
        fi
        echo "PASS: no desktop directory"
      '';

  # ===========================================================================
  # Test 3: CLI-only has NO icons
  # ===========================================================================
  cli-mode-no-icons =
    mkBuildCheck "cli-mode-no-icons"
      (deferredAppsLib.mkDeferredApp {
        package = pkgs.ripgrep;
        cliOnly = true;
      })
      ''
        if [ -d "$drvPath/share/icons" ]; then
          echo "FAIL: cli-only should not have share/icons"
          exit 1
        fi
        echo "PASS: no icons directory"
      '';

  # ===========================================================================
  # Test 4: CLI-only with pname mode
  # ===========================================================================
  cli-mode-pname =
    mkBuildCheck "cli-mode-pname"
      (deferredAppsLib.mkDeferredApp {
        pname = "fd";
        cliOnly = true;
      })
      ''
        test -L "$drvPath/bin/fd" || { echo "FAIL: missing bin symlink"; exit 1; }
        test ! -d "$drvPath/share/applications" || { echo "FAIL: has desktop dir"; exit 1; }
        echo "PASS: pname cli-only works"
      '';

  # ===========================================================================
  # Test 5: Default cliOnly is false (backward compatibility)
  # ===========================================================================
  cli-mode-default-false =
    mkBuildCheck "cli-mode-default-false" (deferredAppsLib.mkDeferredApp { package = pkgs.hello; })
      ''
        test -d "$drvPath/share/applications" || { echo "FAIL: default should have desktop"; exit 1; }
        echo "PASS: default has desktop file"
      '';

  # ===========================================================================
  # Test 6: CLI-only closure doesn't contain icon theme
  # ===========================================================================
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

  # ===========================================================================
  # Test 7: Module cliPackages option
  # ===========================================================================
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

  # ===========================================================================
  # Test 8: Module cliApps option
  # ===========================================================================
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

  # ===========================================================================
  # Test 9: CLI-only can be combined with cliPackages and packages
  # ===========================================================================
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
