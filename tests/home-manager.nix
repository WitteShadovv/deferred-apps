# Home Manager module integration tests
#
# Tests for the Home Manager module with content verification.
# Mirrors the NixOS module tests but targets home.packages instead.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    evalHomeModule
    forceEvalHomePackages
    homeManagerSource
    mkCheck
    ;
in
{
  # ===========================================================================
  # BASIC HOME MANAGER MODULE TESTS
  # ===========================================================================

  # Test: HM module with apps only - verify content
  hm-module-apps-only =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [
            "hello"
            "cowsay"
          ];
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "check-hm-module-apps-only";
      paths = deferredPkgs;
      postBuild = ''
        # Verify both apps are present
        test -L "$out/bin/hello" || { echo "FAIL: hello missing"; exit 1; }
        test -L "$out/bin/cowsay" || { echo "FAIL: cowsay missing"; exit 1; }

        # Verify desktop files exist
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/cowsay.desktop" || { echo "FAIL: cowsay.desktop missing"; exit 1; }

        echo "HM module apps-only test passed"
      '';
    };

  # ===========================================================================
  # EXTRA APPS TESTS
  # ===========================================================================

  # Test: HM module with extraApps - verify createTerminalCommand = false works
  hm-module-extraApps-content =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            hello = { };
            cowsay = {
              createTerminalCommand = false;
            };
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "check-hm-module-extraApps-content";
      paths = deferredPkgs;
      postBuild = ''
        # hello should have terminal command
        test -L "$out/bin/hello" || { echo "FAIL: hello should have bin"; exit 1; }

        # cowsay should NOT have terminal command
        test ! -L "$out/bin/cowsay" || { echo "FAIL: cowsay should not have bin"; exit 1; }

        # But both should have desktop files
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/cowsay.desktop" || { echo "FAIL: cowsay.desktop missing"; exit 1; }
      '';
    };

  # Test: extraApps takes precedence over apps in HM module
  hm-module-extraApps-precedence =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ]; # Listed in apps
          extraApps = {
            hello = {
              createTerminalCommand = false;
            }; # Override in extraApps
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "check-hm-module-extraApps-precedence";
      paths = deferredPkgs;
      postBuild = ''
        # hello should NOT have terminal command (extraApps overrides apps)
        test ! -L "$out/bin/hello" || { echo "FAIL: extraApps should override apps"; exit 1; }

        # Desktop file should still exist
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
      '';
    };

  # ===========================================================================
  # PER-APP OVERRIDE TESTS
  # ===========================================================================

  # Test: Per-app flakeRef override in HM module
  hm-module-per-app-flakeRef =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          flakeRef = "nixpkgs"; # Global default
          extraApps = {
            hello = {
              flakeRef = "github:NixOS/nixpkgs/nixos-25.11"; # Override
            };
            cowsay = { }; # Uses global
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "check-hm-module-per-app-flakeRef";
      paths = deferredPkgs;
      postBuild = ''
        # hello should have custom flakeRef
        grep -q 'FLAKE_REF="github:NixOS/nixpkgs/nixos-25.11"' "$out/libexec/deferred-hello" || \
          { echo "FAIL: hello should have custom flakeRef"; exit 1; }

        # cowsay should have global flakeRef
        grep -q 'FLAKE_REF="nixpkgs"' "$out/libexec/deferred-cowsay" || \
          { echo "FAIL: cowsay should have global flakeRef"; exit 1; }
      '';
    };

  # ===========================================================================
  # ICON THEME TESTS
  # ===========================================================================

  # Test: iconTheme.enable = false in HM module
  hm-module-iconTheme-disabled =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          iconTheme.enable = false;
        };
      };
      # Check that papirus is NOT in home.packages
      hasPapirus = lib.any (pkg: lib.hasInfix "papirus" (pkg.name or "")) eval.config.home.packages;
    in
    mkCheck "hm-module-iconTheme-disabled" (forceEvalHomePackages eval && !hasPapirus);

  # Test: Custom iconTheme name in HM module
  hm-module-iconTheme-custom-name =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          iconTheme = {
            enable = true;
            name = "Papirus-Light";
          };
        };
      };
    in
    mkCheck "hm-module-iconTheme-custom-name" (forceEvalHomePackages eval);

  # Test: Custom iconTheme package in HM module
  hm-module-iconTheme-custom-package =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          extraApps.hello.icon = "preferences-desktop-multitasking-symbolic";
          iconTheme = {
            enable = true;
            package = pkgs.adwaita-icon-theme;
            name = "Adwaita";
          };
        };
      };
      packageNames = map (pkg: pkg.name or "") eval.config.home.packages;
      hasAdwaita = lib.any (name: lib.hasInfix "adwaita-icon-theme" name) packageNames;
      hasPapirus = lib.any (name: lib.hasInfix "papirus" name) packageNames;
    in
    mkCheck "hm-module-iconTheme-custom-package" (
      forceEvalHomePackages eval && hasAdwaita && !hasPapirus
    );

  # Test: the icon theme is only installed on request, and no variable pretends
  # to select it (GTK does not read GTK_ICON_THEME)
  hm-module-iconTheme-default-off =
    let
      evalWith =
        extra:
        evalHomeModule {
          programs.deferredApps = {
            enable = true;
            apps = [ "hello" ];
          }
          // extra;
        };
      hasPapirus = eval: lib.any (pkg: lib.hasInfix "papirus" (pkg.name or "")) eval.config.home.packages;
      enabled = evalWith { iconTheme.enable = true; };
    in
    mkCheck "hm-module-iconTheme-default-off" (
      !hasPapirus (evalWith { })
      && hasPapirus enabled
      && !(enabled.config.home.sessionVariables ? GTK_ICON_THEME)
    );

  # ===========================================================================
  # REAL HOME MANAGER
  # ===========================================================================

  # Test: the module inside the real Home Manager, up to the finished profile.
  # Home Manager builds the profile without ignoring collisions, so this also
  # proves that a wrapper can be installed next to the real package.
  hm-real-profile =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = { config, ... }: {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
            packages = [ pkgs.hello ];
          };
          # As in docs/options.md
          xdg.autostart = {
            enable = true;
            entries =
              let
                app = config.programs.deferredApps.launchers.cowsay;
              in
              [ "${app}/share/applications/${app.deferred.desktopId}" ];
          };
          # Not needed here and slow to build
          manual.manpages.enable = false;
          programs.man.enable = false;
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
            cliApps = [ "tree" ];
            extraApps.cowsay.desktopName = "Cow";
            keepFor = "60d";
          };
        };
      };
      timer = eval.config.systemd.user.timers.deferred-apps-keep-for-home;
      service = eval.config.systemd.user.services.deferred-apps-keep-for-home;
    in
    assert timer.Install.WantedBy == [ "timers.target" ];
    # The NixOS module has units of this name, which would never run for this user
    assert !(eval.config.systemd.user.services ? deferred-apps-keep-for);
    pkgs.runCommand "check-hm-real-profile" { } ''
      grep -q -- "-name hello -mmin +86400 " ${toString service.Service.ExecStart} ||
        { echo "FAIL: no rule for hello"; exit 1; }
      # Nor may the two overwrite their lists of apps
      grep -q -- " ../keep-for-home.new ../keep-for-home ||$" ${toString service.Service.ExecStart} ||
        { echo "FAIL: writes the list of the NixOS module"; exit 1; }
      grep -q '^Exec=.*/libexec/deferred-cowsay' ${eval.config.xdg.configFile.autostart.source}/cowsay.desktop ||
        { echo "FAIL: cowsay does not start at login"; exit 1; }
      cd ${eval.config.home.path}
      fail() { echo "FAIL: $1"; exit 1; }
      grep -qx 'Name=Cow' share/applications/cowsay.desktop || fail "desktop file not linked"
      for app in hello tree cowsay; do
        test -f share/deferred-apps/apps.d/$app.json || fail "manifest of $app not linked"
      done
      test "$(readlink -f bin/hello)" = ${pkgs.hello}/bin/hello || fail "the wrapper hides the real hello"
      test "$(basename "$(readlink -f bin/tree)")" = deferred-tree || fail "tree is not deferred"
      touch $out
    '';

  # Test: the user has a notify-send of their own. Home Manager fails if two packages of
  # the same priority have the same file.
  hm-real-own-notify-send =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
            packages = [ (pkgs.writeShellScriptBin "notify-send" "echo own") ];
          };
          manual.manpages.enable = false;
          programs.man.enable = false;
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
          };
        };
      };
    in
    pkgs.runCommand "check-hm-real-own-notify-send" { } ''
      [ "$(${eval.config.home.path}/bin/notify-send)" = own ] || { echo "FAIL: not the one of the user"; exit 1; }
      touch $out
    '';

  # Test: warnings reach a real Home Manager
  hm-updates-warning =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
          };
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
            updates = "background";
            showNotification = false;
          };
        };
      };
    in
    mkCheck "hm-updates-warning" (lib.any (lib.hasInfix "off for: hello") eval.config.warnings);

  # Test: with useUserPackages, NixOS builds the profile and does not link the
  # manifests, so they have to be somewhere else
  hm-real-user-packages =
    let
      user =
        useUserPackages:
        (helpers.evalModule {
          imports = [ "${homeManagerSource}/nixos" ];
          users.users.alice.isNormalUser = true;
          home-manager = {
            inherit useUserPackages;
            useGlobalPkgs = true;
            users.alice = {
              imports = [ ../modules/home-manager.nix ];
              home.stateVersion = "25.11";
              manual.manpages.enable = false;
              programs.man.enable = false;
              programs.deferredApps = {
                enable = true;
                packages = [ pkgs.hello ];
                cliApps = [ "tree" ];
              };
            };
          };
        }).config.home-manager.users.alice;
      file = "${(user true).xdg.dataHome}/deferred-apps/apps.d";
      files =
        lib.mapAttrs' (_: file: lib.nameValuePair (toString file.target) file.source)
          (user true).home.file;
      target = lib.removePrefix "/home/alice/" file;
    in
    assert !(lib.any (lib.hasInfix "deferred-apps") (lib.attrNames (user false).home.file));
    pkgs.runCommand "check-hm-real-user-packages" { } ''
      test "$(ls ${files.${target}} | tr '\n' ' ')" = "hello.json tree.json " || \
        { echo "FAIL: manifests missing"; exit 1; }
      touch $out
    '';

  # ===========================================================================
  # MODULE ENABLE/DISABLE TESTS
  # ===========================================================================

  # Test: HM module disabled (enable = false)
  hm-module-disabled =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = false;
          apps = [ "hello" ];
        };
      };
      # home.packages should not contain deferred-hello
      hasDeferred = lib.any (
        pkg: lib.hasInfix "deferred-hello" (pkg.name or "")
      ) eval.config.home.packages;
    in
    mkCheck "hm-module-disabled" (!hasDeferred);

  # ===========================================================================
  # COLLISION AND ERROR TESTS
  # ===========================================================================

  # Test: HM module THROWS on collision
  hm-module-collision-throws =
    let
      tryEval = builtins.tryEval (
        let
          eval = evalHomeModule {
            programs.deferredApps = {
              enable = true;
              extraApps = {
                app1 = {
                  exe = "conflict";
                };
                app2 = {
                  exe = "conflict";
                };
              };
            };
          };
        in
        builtins.deepSeq eval.config.home.packages true
      );
    in
    mkCheck "hm-module-collision-throws" (!tryEval.success);

  # Test: HM module with nonexistent package should throw
  hm-module-error-nonexistent-package =
    let
      tryEval = builtins.tryEval (
        let
          eval = evalHomeModule {
            programs.deferredApps = {
              enable = true;
              apps = [ "this-package-definitely-does-not-exist-xyz123" ];
            };
          };
        in
        builtins.deepSeq eval.config.home.packages true
      );
    in
    mkCheck "hm-module-error-nonexistent-package" (!tryEval.success);

  # ===========================================================================
  # NESTED PACKAGES TEST
  # ===========================================================================

  # Test: HM module with nested packages
  hm-module-nested-apps =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [
            "hello"
            "python313Packages.numpy"
          ];
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "check-hm-module-nested-apps";
      paths = deferredPkgs;
      postBuild = ''
        # Verify both apps are present
        test -x "$out/libexec/deferred-hello" || { echo "FAIL: hello missing"; exit 1; }
        test -x "$out/libexec/deferred-python313Packages.numpy" || { echo "FAIL: numpy missing"; exit 1; }

        # Verify desktop files
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/python313Packages.numpy.desktop" || \
          { echo "FAIL: numpy.desktop missing"; exit 1; }

        echo "HM module nested apps test passed"
      '';
    };

  # ===========================================================================
  # INTEGRATION TEST - Full build verification
  # ===========================================================================

  # Test: Full HM module build with output verification
  hm-integration-full-build =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          extraApps = {
            cowsay = {
              createTerminalCommand = false;
            };
            tree = {
              exe = "my-custom-tree";
              desktopName = "Tree Viewer";
              categories = [
                "Utility"
                "FileManager"
              ];
            };
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.home.packages;
    in
    pkgs.symlinkJoin {
      name = "hm-integration-full-build";
      paths = deferredPkgs;
      postBuild = ''
        echo "Verifying full HM module build..."

        # hello should have terminal command
        test -L "$out/bin/hello" || { echo "FAIL: hello bin missing"; exit 1; }

        # cowsay should NOT have terminal command
        test ! -L "$out/bin/cowsay" || { echo "FAIL: cowsay should not have bin"; exit 1; }

        # tree should have CUSTOM terminal command (my-custom-tree, not tree)
        test -L "$out/bin/my-custom-tree" || { echo "FAIL: tree should have custom bin 'my-custom-tree'"; exit 1; }
        test ! -L "$out/bin/tree" || { echo "FAIL: tree should NOT have default bin name"; exit 1; }

        # All desktop files should exist
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/cowsay.desktop" || { echo "FAIL: cowsay.desktop missing"; exit 1; }
        test -f "$out/share/applications/tree.desktop" || { echo "FAIL: tree.desktop missing"; exit 1; }

        # tree should have custom desktop name
        grep -q 'Name=Tree Viewer' "$out/share/applications/tree.desktop" || \
          { echo "FAIL: tree custom name missing"; exit 1; }

        # tree should have custom categories
        grep -q 'Utility' "$out/share/applications/tree.desktop" || \
          { echo "FAIL: tree Utility category missing"; exit 1; }

        echo "All HM integration checks passed!"
      '';
    };
}
