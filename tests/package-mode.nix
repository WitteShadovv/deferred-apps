# Package Mode Tests
#
# Tests for mkDeferredApp with a package instead of a name. The launcher has the store
# paths as plain strings. It must neither build the package nor refer to it.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    deferredAppsLib
    mkBuildCheck
    mkCheck
    mkChecks
    mkLauncherCheck
    mkClosureCheck
    evalModule
    evalHomeModule
    forceEvalPackages
    forceEvalHomePackages
    testShouldFail
    testListShouldFail
    ;
  plain = builtins.unsafeDiscardStringContext;
in
{
  # ===========================================================================
  # CLOSURE SIZE TESTS
  # ===========================================================================
  #
  # These tests verify that wrapper closures remain minimal.
  # Critical regressions we're protecting against:
  # 1. Icon theme (~1GB Papirus) being pulled into closure
  # 2. Transitive .drv files being pulled via appendContext
  #

  # Test: Package mode closure should be minimal (no icon theme, no .drv files)
  pkg-closure-minimal =
    mkClosureCheck "pkg-closure-minimal" (deferredAppsLib.mkDeferredApp { package = pkgs.hello; })
      {
        # Wrapper + its runtime deps should be very few paths
        # Currently it's just 1 (the wrapper itself)
        maxPaths = 5;
        forbiddenPatterns = [
          "papirus" # Icon theme should NOT be in closure
          "\\.drv$" # No .drv files should be in closure
        ];
      };

  # Test: Package with icon (vlc has icon in Papirus) should still have minimal closure
  # This specifically tests the icon-copying fix
  pkg-closure-with-icon =
    mkClosureCheck "pkg-closure-with-icon" (deferredAppsLib.mkDeferredApp { package = pkgs.vlc; })
      {
        maxPaths = 5;
        forbiddenPatterns = [
          "papirus" # Icon should be COPIED, not referenced
          "\\.drv$"
        ];
      };

  # Test: Pname mode should also have minimal closure
  pkg-closure-pname-mode =
    mkClosureCheck "pkg-closure-pname-mode" (deferredAppsLib.mkDeferredApp { pname = "hello"; })
      {
        maxPaths = 5;
        forbiddenPatterns = [
          "papirus"
          "\\.drv$"
        ];
      };

  # ===========================================================================
  # BASIC PACKAGE MODE FUNCTIONALITY
  # ===========================================================================

  pkg-basic = mkLauncherCheck "pkg-basic" [
    {
      args.package = pkgs.hello;
      commands = [ "hello" ];
      script = [
        ''EXE="hello"''
        ''GC_ROOT="0"''
        ''DRV_PATH="${plain pkgs.hello.drvPath}"''
        ''OUT_PATH="${plain pkgs.hello.outPath}"''
      ];
      entry = [
        "Name=Hello"
        "Comment=${pkgs.hello.meta.description}"
        "Categories=Utility"
      ];
    }
    {
      args.package = pkgs.obs-studio;
      commands = [ "obs" ];
      script = [ ''EXE="obs"'' ];
    }
    {
      args.package = pkgs.git-crypt;
      commands = [ "git-crypt" ];
      entry = [ "Name=Git Crypt" ];
    }
  ];

  pkg-options = mkLauncherCheck "pkg-options" [
    {
      args = {
        package = pkgs.hello;
        exe = "custom-hello";
        desktopName = "My Custom Hello";
        description = "My custom package description";
        categories = [
          "Development"
          "IDE"
        ];
        gcRoot = true;
      };
      commands = [ "custom-hello" ];
      script = [
        ''EXE="custom-hello"''
        ''GC_ROOT="1"''
      ];
      entry = [
        "Name=My Custom Hello"
        "Comment=My custom package description"
        "Categories=Development;IDE"
      ];
    }
    {
      args = {
        package = pkgs.hello;
        createTerminalCommand = false;
      };
      commands = [ ];
    }
    {
      args = {
        package = pkgs.hello;
        pnameOverride = "my-hello";
      };
      commands = [ "hello" ];
      entry = [ "Name=My Hello" ];
    }
  ];

  # A launcher knows either the store paths or the flake
  pkg-mode-variables =
    let
      has =
        args: name:
        lib.hasInfix "\n_deferred_${name}=" (deferredAppsLib.mkDeferredApp args).wrapperScript.text;
      byPackage = has { package = pkgs.hello; };
      byName = has { pname = "hello"; };
    in
    mkChecks "pkg-mode-variables" {
      "package" = byPackage "DRV_PATH" && byPackage "OUT_PATH" && !byPackage "FLAKE_REF";
      "name" = byName "FLAKE_REF" && !byName "DRV_PATH" && !byName "OUT_PATH";
    };

  # The package cannot be built, so the launcher does not need it
  pkg-outputs-not-built =
    let
      broken = pkgs.runCommand "broken-1.0" { } "exit 1";
    in
    mkBuildCheck "pkg-outputs-not-built" (deferredAppsLib.mkDeferredApp { package = broken; }) ''
      for line in 'DRV_PATH="${plain broken.drvPath}"' 'OUT_PATH="${plain broken.outPath}"'; do
        grep -qx "_deferred_$line" "$drvPath/libexec/deferred-broken" || { echo "FAIL: no $line"; exit 1; }
      done
    '';

  # ===========================================================================
  # MK_DEFERRED_PACKAGES BATCH FUNCTION
  # ===========================================================================

  # Test: mkDeferredPackages creates multiple package-mode apps
  pkg-batch-mkDeferredPackages = pkgs.symlinkJoin {
    name = "check-mkDeferredPackages";
    paths = deferredAppsLib.mkDeferredPackages [
      pkgs.hello
      pkgs.cowsay
      pkgs.tree
    ];
    postBuild = ''
      # Verify all apps are present
      test -L "$out/bin/hello" || { echo "FAIL: hello missing"; exit 1; }
      test -L "$out/bin/cowsay" || { echo "FAIL: cowsay missing"; exit 1; }
      test -L "$out/bin/tree" || { echo "FAIL: tree missing"; exit 1; }

      # Verify they use package mode (nix-store --realise)
      grep -q 'nix-store --realise' "$out/libexec/deferred-hello" || \
        { echo "FAIL: hello should use package mode"; exit 1; }
      grep -q 'nix-store --realise' "$out/libexec/deferred-cowsay" || \
        { echo "FAIL: cowsay should use package mode"; exit 1; }

      echo "All package-mode apps present"
    '';
  };

  # Test: mkDeferredAppsAdvanced works with package argument
  pkg-batch-advanced = pkgs.symlinkJoin {
    name = "check-mkDeferredAppsAdvanced-package";
    paths = deferredAppsLib.mkDeferredAppsAdvanced [
      { package = pkgs.hello; }
      {
        package = pkgs.cowsay;
        createTerminalCommand = false;
      }
      {
        package = pkgs.tree;
        exe = "custom-tree";
      }
    ];
    postBuild = ''
      # hello should have terminal command
      test -L "$out/bin/hello" || { echo "FAIL: hello should have terminal"; exit 1; }

      # cowsay should NOT have terminal command
      test ! -L "$out/bin/cowsay" || { echo "FAIL: cowsay should not have terminal"; exit 1; }

      # tree should have custom terminal command
      test -L "$out/bin/custom-tree" || { echo "FAIL: tree should have custom terminal 'custom-tree'"; exit 1; }

      # All should use package mode
      grep -q 'nix-store --realise' "$out/libexec/deferred-hello" || \
        { echo "FAIL: should use package mode"; exit 1; }
    '';
  };

  # ===========================================================================
  # COLLISION DETECTION WITH PACKAGES
  # ===========================================================================

  # Test: Collision detection works with package mode
  pkg-collision-detection = testListShouldFail "pkg-collision-detection" (
    deferredAppsLib.mkDeferredPackages [
      pkgs.hello
      pkgs.hello # Duplicate!
    ]
  );

  # Test: Mixed pname and package collision is detected
  pkg-collision-mixed = testListShouldFail "pkg-collision-mixed" (
    deferredAppsLib.mkDeferredAppsAdvanced [
      { pname = "hello"; }
      { package = pkgs.hello; } # Same terminal command!
    ]
  );

  # ===========================================================================
  # VALIDATION TESTS
  # ===========================================================================

  # Test: Cannot provide both pname and package
  pkg-validation-both-fail = testShouldFail "pkg-validation-both-fail" (
    deferredAppsLib.mkDeferredApp {
      pname = "hello";
      package = pkgs.hello;
    }
  );

  # Test: An app by name cannot have another name, because the launcher looks it up
  pkg-validation-override-needs-package = testShouldFail "pkg-validation-override-needs-package" (
    deferredAppsLib.mkDeferredApp {
      pname = "hello";
      pnameOverride = "cowsay";
    }
  );

  # Test: Nix only knows the store path of a content-addressed package after the build.
  # Before, it has a placeholder like this one
  pkg-validation-content-addressed =
    let
      out = pkgs.hello // {
        outPath = "/1flkvin5jk3wlymgxdq1g3dv2vygywaza3kz397acjrph065fxj8";
      };
    in
    testShouldFail "pkg-validation-content-addressed" (
      deferredAppsLib.mkDeferredApp {
        package = out // {
          inherit out;
        };
      }
    );

  # Test: Must provide at least one of pname or package
  pkg-validation-neither-fail = testShouldFail "pkg-validation-neither-fail" (
    deferredAppsLib.mkDeferredApp { }
  );

  # ===========================================================================
  # MODULE INTEGRATION TESTS - NixOS
  # ===========================================================================

  # Test: NixOS module packages option works
  pkg-module-nixos-packages =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          packages = [
            pkgs.hello
            pkgs.cowsay
          ];
        };
      };
    in
    mkCheck "pkg-module-nixos-packages" (forceEvalPackages eval);

  # Test: NixOS module extraApps with package option works
  pkg-module-nixos-extraApps-package =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            my-hello = {
              package = pkgs.hello;
              createTerminalCommand = false;
            };
          };
        };
      };
    in
    mkCheck "pkg-module-nixos-extraApps-package" (forceEvalPackages eval);

  # Test: NixOS module mixed apps and packages works
  pkg-module-nixos-mixed =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "tree" ]; # pname mode
          packages = [ pkgs.cowsay ]; # package mode
          extraApps = {
            my-hello = {
              package = pkgs.hello;
            };
          };
        };
      };
    in
    mkCheck "pkg-module-nixos-mixed" (forceEvalPackages eval);

  # Test: extraApps key name is used for desktop file (not package pname)
  # This ensures extraApps.my-spotify.package creates my-spotify.desktop, not spotify.desktop
  pkg-module-extraApps-key-name =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            my-custom-hello = {
              package = pkgs.hello;
            };
          };
        };
      };
      packages = eval.config.environment.systemPackages;
      # Find the deferred app package (not icon theme or libnotify)
      deferredPkg = builtins.head (
        builtins.filter (p: lib.hasPrefix "deferred-" (p.name or "")) packages
      );
    in
    # Verify the desktop file uses the key name, not the package pname
    mkBuildCheck "pkg-module-extraApps-key-name" deferredPkg ''
      # Should be named after the key "my-custom-hello", not package pname "hello"
      if [ -f "$drvPath/share/applications/my-custom-hello.desktop" ]; then
        echo "OK: Desktop file uses key name: my-custom-hello.desktop"
      else
        echo "FAIL: Expected my-custom-hello.desktop but found:"
        ls -la "$drvPath/share/applications/"
        exit 1
      fi

      # Verify it's NOT named after the package pname
      if [ -f "$drvPath/share/applications/hello.desktop" ]; then
        echo "FAIL: Should NOT create hello.desktop when using extraApps key"
        exit 1
      fi
    '';

  # ===========================================================================
  # MODULE INTEGRATION TESTS - Home Manager
  # ===========================================================================

  # Test: Home Manager module packages option works
  pkg-module-hm-packages =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          packages = [
            pkgs.hello
            pkgs.cowsay
          ];
        };
      };
    in
    mkCheck "pkg-module-hm-packages" (forceEvalHomePackages eval);

  # Test: Home Manager module extraApps with package option works
  pkg-module-hm-extraApps-package =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            my-hello = {
              package = pkgs.hello;
              createTerminalCommand = false;
            };
          };
        };
      };
    in
    mkCheck "pkg-module-hm-extraApps-package" (forceEvalHomePackages eval);

  # ===========================================================================
  # NAMES AND METADATA
  # ===========================================================================

  pkg-helpers =
    let
      inherit (deferredAppsLib)
        getPnameFromPackage
        getMainProgramFromPackage
        getDescriptionFromPackage
        ;
      nameOf = name: getPnameFromPackage { inherit name; };
    in
    mkChecks "pkg-helpers" {
      "pname" = getPnameFromPackage pkgs.hello == "hello";
      # Without a pname, it is the name up to the version
      "name that starts with a number" = nameOf "7zip-24.08" == "7zip";
      "name with a number" = nameOf "2048-in-terminal-1.0" == "2048-in-terminal";
      "version with a suffix" = nameOf "hello-2.12rc1" == "hello";
      "main program" = getMainProgramFromPackage pkgs.obs-studio == "obs";
      "no main program" = getMainProgramFromPackage { pname = "tool"; } == "tool";
      "no description" = getDescriptionFromPackage { } == "Application";
    };

  # Test: Names taken from a path of the package do not make the build of the launcher
  # download it
  pkg-names-without-context =
    let
      name = baseNameOf (lib.getExe pkgs.hello);
      refersToPackage =
        args:
        let
          launcher = deferredAppsLib.mkDeferredApp ({ package = pkgs.hello; } // args);
          strings = lib.filter lib.isString (lib.attrValues launcher.drvAttrs);
          context = builtins.getContext (lib.concatStrings (strings ++ [ launcher.wrapperScript.text ]));
        in
        context ? ${builtins.unsafeDiscardStringContext pkgs.hello.drvPath};
    in
    mkCheck "pkg-names-without-context" (
      builtins.hasContext name
      && !refersToPackage { exe = name; }
      && !refersToPackage { desktopId = name; }
      && !refersToPackage { icon = name; }
      && !refersToPackage {
        package = pkgs.hello // {
          meta.mainProgram = name;
        };
      }
      # An icon file is needed to build the launcher
      && refersToPackage { icon = "${pkgs.hello}/icon.svg"; }
      &&
        deferredAppsLib.detectCollisions [
          {
            package = pkgs.hello;
            exe = name;
            desktopId = name;
          }
        ] == null
    );

  # The version is in the name, so that comparing two systems shows an update, and
  # the name can still be told apart from it
  pkg-version-in-name =
    let
      launcher =
        name: attrs:
        deferredAppsLib.mkDeferredApp {
          package = (pkgs.runCommand name { } "exit 1") // attrs;
          cliOnly = true;
        };
      is =
        drv: name: getName:
        drv.name == name && lib.getName drv == getName && builtins.isString drv.drvPath;
    in
    mkCheck "pkg-version-in-name" (
      is (deferredAppsLib.mkDeferredApp {
        package = pkgs.hello;
      }) "deferred-hello-${pkgs.hello.version}" "deferred-hello"
      && is (launcher "tool-v1.2" {
        pname = "tool";
        version = "v1.2";
      }) "deferred-tool-v1.2" "deferred-tool"
      && is (launcher "2048-in-terminal-1.0"
        { }
      ) "deferred-2048-in-terminal-1.0" "deferred-2048-in-terminal"
      # A version that is not recognised as one stays part of the name
      && is (launcher "foo-unstable-2024-01-01"
        { }
      ) "deferred-foo-unstable-2024-01-01" "deferred-foo-unstable-2024-01-01"
      # Characters that a store path cannot have
      && is (launcher "odd" { version = "1.0 (beta)"; }) "deferred-odd-1.0-beta-" "deferred-odd"
      # No version
      && is (launcher "plain" { }) "deferred-plain" "deferred-plain"
      && is (launcher "plain" { version = null; }) "deferred-plain" "deferred-plain"
      # By name the version is not known before the launch
      && is (deferredAppsLib.mkDeferredApp { pname = "hello"; }) "deferred-hello" "deferred-hello"
    );
}
