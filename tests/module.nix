# NixOS module integration tests
#
# Tests for the NixOS module with content verification.
# Uses symlinkJoin with postBuild to verify actual derivation content.
#
{
  pkgs,
  lib,
  self,
  helpers,
}:

let
  inherit (helpers) evalModule forceEvalPackages mkCheck;

  evalNixos =
    deferredApps:
    evalModule {
      programs.deferredApps = {
        enable = true;
      }
      // deferredApps;
    };

  deferredFrom = builtins.filter (pkg: lib.hasPrefix "deferred-" (pkg.name or ""));
in
{
  # ===========================================================================
  # BASIC MODULE TESTS
  # ===========================================================================

  # Test: Module with apps only - verify content
  module-apps-only =
    let
      eval = evalModule {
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-apps-only";
      paths = deferredPkgs;
      postBuild = ''
        # Verify both apps are present
        test -L "$out/bin/hello" || { echo "FAIL: hello missing"; exit 1; }
        test -L "$out/bin/cowsay" || { echo "FAIL: cowsay missing"; exit 1; }

        # Verify desktop files exist
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/cowsay.desktop" || { echo "FAIL: cowsay.desktop missing"; exit 1; }

        echo "Module apps-only test passed"
      '';
    };

  # ===========================================================================
  # KEEPFOR AND UPDATES
  # ===========================================================================

  # The timer is only there if an app needs it, and its script removes nothing but
  # old links of the apps with keepFor
  module-keep-for =
    let
      units = apps: (evalNixos apps).config.systemd.user;
      on = units {
        keepFor = "60d";
        packages = [ pkgs.hello ];
        apps = [ "tree" ];
        extraApps = {
          cowsay.keepFor = "12h";
          jq.gcRoot = true;
          # Has the name of a second output of tree
          tree-2 = {
            package = pkgs.tree;
            exe = "tree-2";
            gcRoot = false;
          };
        };
      };
      name = "deferred-apps-keep-for";
    in
    assert
      !(units {
        packages = [ pkgs.hello ];
        gcRoot = true;
      }).services
        ? ${name};
    assert on.timers.${name}.wantedBy == [ "timers.target" ];
    assert on.timers.${name}.timerConfig ? OnUnitActiveSec;
    pkgs.runCommand "check-module-keep-for" { } ''
      fail() { echo "FAIL: $1"; ls -l --time-style=+%F "$roots"; exit 1; }
      export HOME="$PWD/home"
      unset XDG_DATA_HOME
      roots="$HOME/.local/share/deferred-apps/gcroots"
      script=${on.services.${name}.serviceConfig.ExecStart}
      "$script" || fail "should not mind that there is no directory"

      mkdir -p "$roots/.download-hello-abcdef" outside
      make() {
        ln -sfn "/nix/store/00000000000000000000000000000000-$1" "$roots/$1"
        touch -h -d "$2 ago" "$roots/$1"
      }
      make hello "61 days"
      make hello-2 "61 days"
      make tree "59 days"
      make tree-2 "61 days"
      make tree-3 "61 days"
      make cowsay "13 hours"
      make cowsay-2 "11 hours"
      # gcRoot = true, and an app that is not in the configuration
      make jq "900 days"
      make other "900 days"
      # An update that was downloaded behind the app
      make tree-update "61 days"
      mv "$roots/tree-update" "$roots/.update-tree"

      # The links can be from the time before keepFor, when no launch renewed their
      # date. So the time starts now.
      cp -a "$roots" before
      "$script" > log
      [ ! -s log ] || fail "removed links that it sees for the first time"
      [ -z "$(find "$roots" -name "hello*" -mmin +60)" ] || fail "should start the time"
      [ -n "$(find "$roots" -name jq -mmin +60)" ] || fail "changed the date of another app"
      # Only an app that is new in the list
      cp -a before/. "$roots"
      sed -i '/^hello-2$/d' "$roots/../keep-for"
      "$script" > log
      [ -L "$roots/hello-2" ] && [ ! -L "$roots/hello" ] || fail "should look at each name"
      cp -a before/. "$roots"
      "$script" > log
      [ ! -L "$roots/.update-tree" ] || fail "keeps an old update"
      left=$(cd "$roots" && echo *)
      [ "$left" = "cowsay-2 jq other tree tree-2" ] || fail "left: $left"
      grep -q hello log || fail "should say what it removed"

      # On a full disk the list of names must stay, or the time of all apps starts again
      cp -a before/. "$roots"
      (trap "" XFSZ; ulimit -f 0; "$script" > /dev/null) || fail "should work on a full disk"
      cp -a before/. "$roots"
      "$script" > log
      [ ! -L "$roots/hello" ] || fail "forgot the names on a full disk"
      # Also if an app is new in the list
      cp "$roots/../keep-for" complete
      sed -i '/^hello-2$/d' "$roots/../keep-for"
      cp "$roots/../keep-for" shorter
      (trap "" XFSZ; ulimit -f 0; "$script" > /dev/null) || fail "should work with a new app on a full disk"
      cmp "$roots/../keep-for" shorter || fail "lost the names on a full disk"
      [ ! -e "$roots/../keep-for.new" ] || fail "left a file behind"
      cp complete "$roots/../keep-for"

      # Home Manager has the same app, and its launcher makes the same links. The longer
      # time counts, and gcRoot = true is forever.
      profile="$HOME/.nix-profile/share/deferred-apps/apps.d"
      mkdir -p "$profile"
      # Usage: other <settings in its manifest> <links that stay>
      other() {
        echo '{"displayName":"\"gcRoot\":true","exe":"hello",'"$1"',"mode":"package"}' > "$profile/hello.json"
        cp -a before/. "$roots"
        "$script" > log
        left=$(cd "$roots" && shopt -s nullglob && echo hello* .update-*)
        [ "$left" = "$2" ] || fail "with $1: $left"
        [ ! -L "$roots/cowsay" ] || fail "should only keep links of that app"
      }
      mv before/.update-tree before/.update-hello
      other '"gcRoot":true,"keepForHours":null' "hello hello-2 .update-hello"
      other '"gcRoot":true,"keepForHours":2400' "hello hello-2 .update-hello"
      other '"gcRoot":true,"keepForHours":24' ""
      other '"gcRoot":true,"keepForHours":1440' ""
      other '"gcRoot":false,"keepForHours":null' ""
      rm -r "$profile"

      # Something else with the name of an app
      ln -sfn "$PWD/outside" "$roots/hello"
      touch -h -d "900 days ago" "$roots/hello"
      echo text > "$roots/cowsay"
      touch -d "900 days ago" "$roots/cowsay"
      "$script" > log
      [ -L "$roots/hello" ] && [ -f "$roots/cowsay" ] && [ -d outside ] || fail "removed a foreign file"

      # Another data directory
      mkdir -p data/deferred-apps
      mv "$roots" data/deferred-apps/gcroots
      roots="$PWD/data/deferred-apps/gcroots"
      cp "$HOME/.local/share/deferred-apps/keep-for" data/deferred-apps/
      make hello "61 days"
      XDG_DATA_HOME="$PWD/data" "$script" > log
      [ ! -L "$roots/hello" ] || fail "does not follow XDG_DATA_HOME"
      touch $out
    '';

  # An option that cannot work as expected says so at the rebuild
  module-updates-warnings =
    let
      warnings =
        apps:
        lib.filter (lib.hasInfix ''updates = "background"'')
          (evalNixos ({ packages = [ pkgs.hello ]; } // apps)).config.warnings;
      background = {
        updates = "background";
      };
      mentions = text: list: lib.length list == 1 && lib.hasInfix text (lib.head list);
    in
    mkCheck "module-updates-warnings" (
      warnings { } == [ ]
      && warnings background == [ ]
      && warnings { showNotification = false; } == [ ]
      && mentions "off for: hello" (warnings (background // { showNotification = false; }))
      && mentions "off for: hello" (
        warnings (background // { extraApps.hello.showNotification = false; })
      )
      && mentions ''confirmDownload = "ask": hello'' (
        warnings (background // { confirmDownload = "ask"; })
      )
      # The option means nothing for an app by name
      &&
        warnings (
          background
          // {
            packages = [ ];
            apps = [ "hello" ];
            showNotification = false;
          }
        ) == [ ]
    );

  # On NixOS, an app can also be installed for a user or by an option
  module-installed-twice =
    let
      warnings =
        installed:
        lib.filter (lib.hasInfix "also installed normally")
          (evalModule {
            imports = [ installed ];
            programs.deferredApps = {
              enable = true;
              packages = [
                pkgs.hello
                pkgs.git
              ];
            };
          }).config.warnings;
      mentions = text: list: lib.length list == 1 && lib.hasInfix "\n  - ${text}\n" (lib.head list);
    in
    mkCheck "module-installed-twice" (
      warnings { } == [ ]
      && mentions "hello (${pkgs.hello.name})" (warnings {
        environment.systemPackages = [ pkgs.hello ];
      })
      && mentions "hello (${pkgs.hello.name})" (warnings {
        users.users.alice = {
          isNormalUser = true;
          packages = [ pkgs.hello ];
        };
      })
      && mentions "git (${pkgs.git.name})" (warnings {
        programs.git.enable = true;
      })
    );

  # ===========================================================================
  # EXTRA APPS TESTS
  # ===========================================================================

  # Test: Module with extraApps - verify createTerminalCommand = false works
  module-extraApps-content =
    let
      eval = evalModule {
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-extraApps-content";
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

  # Test: extraApps takes precedence over apps - with verification
  module-extraApps-precedence =
    let
      eval = evalModule {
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-extraApps-precedence";
      paths = deferredPkgs;
      postBuild = ''
        # hello should NOT have terminal command (extraApps overrides apps)
        test ! -L "$out/bin/hello" || { echo "FAIL: extraApps should override apps"; exit 1; }

        # Desktop file should still exist
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
      '';
    };

  # Test: extraApps with all null values (the bug we fixed!)
  module-extraApps-all-nulls =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            hello = { }; # All defaults (exe=null, etc.)
            cowsay = {
              exe = null;
              desktopName = null;
              description = null;
              icon = null;
            };
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-extraApps-all-nulls";
      paths = deferredPkgs;
      postBuild = ''
        # Both should work with auto-detection
        test -L "$out/bin/hello" || { echo "FAIL: hello missing"; exit 1; }
        test -L "$out/bin/cowsay" || { echo "FAIL: cowsay missing"; exit 1; }
      '';
    };

  # ===========================================================================
  # PER-APP OVERRIDE TESTS
  # ===========================================================================

  # Test: Per-app flakeRef override - verify in wrapper
  module-per-app-flakeRef =
    let
      eval = evalModule {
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-per-app-flakeRef";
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

  # Test: Per-app gcRoot override - verify in wrapper
  module-per-app-gcRoot =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          gcRoot = false; # Global default
          extraApps = {
            hello = {
              gcRoot = true;
            }; # Override
            cowsay = { }; # Uses global
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-per-app-gcRoot";
      paths = deferredPkgs;
      postBuild = ''
        # hello should have gcRoot = true
        grep -q 'GC_ROOT="1"' "$out/libexec/deferred-hello" || \
          { echo "FAIL: hello should have gcRoot=1"; exit 1; }

        # cowsay should have gcRoot = false (global)
        grep -q 'GC_ROOT="0"' "$out/libexec/deferred-cowsay" || \
          { echo "FAIL: cowsay should have gcRoot=0"; exit 1; }
      '';
    };

  # Test: Per-app allowUnfree override scenarios
  module-per-app-allowUnfree =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          allowUnfree = true; # Global allows unfree
          extraApps = {
            hello = {
              allowUnfree = false;
            }; # Override to require free
            cowsay = { }; # Uses global (true)
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-per-app-allowUnfree";
      paths = deferredPkgs;
      postBuild = ''
        # hello is free, so NEEDS_IMPURE should be 0 regardless of allowUnfree setting
        grep -q 'NEEDS_IMPURE="0"' "$out/libexec/deferred-hello" || \
          { echo "FAIL: free package should not need impure"; exit 1; }

        # cowsay is also free, should also be 0
        grep -q 'NEEDS_IMPURE="0"' "$out/libexec/deferred-cowsay" || \
          { echo "FAIL: free package should not need impure"; exit 1; }
      '';
    };

  # ===========================================================================
  # ICON THEME TESTS
  # ===========================================================================

  # Test: iconTheme.enable = false
  module-iconTheme-disabled =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          iconTheme.enable = false;
        };
      };
      # Check that papirus is NOT in systemPackages
      hasPapirus = lib.any (
        pkg: lib.hasInfix "papirus" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    mkCheck "module-iconTheme-disabled" (forceEvalPackages eval && !hasPapirus);

  # Test: Custom iconTheme name
  module-iconTheme-custom-name =
    let
      eval = evalModule {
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
    mkCheck "module-iconTheme-custom-name" (forceEvalPackages eval);

  # Test: Custom iconTheme package
  module-iconTheme-custom-package =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          iconTheme = {
            enable = true;
            package = pkgs.adwaita-icon-theme;
            name = "Adwaita";
          };
        };
      };
      # Check that adwaita IS in systemPackages (not papirus)
      hasAdwaita = lib.any (
        pkg: lib.hasInfix "adwaita" (pkg.name or "")
      ) eval.config.environment.systemPackages;
      hasPapirus = lib.any (
        pkg: lib.hasInfix "papirus" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    mkCheck "module-iconTheme-custom-package" (forceEvalPackages eval && hasAdwaita && !hasPapirus);

  # Test: the icon theme (about 1 GB) is only installed on request
  module-iconTheme-default-off =
    let
      packages = (evalNixos { apps = [ "hello" ]; }).config.environment.systemPackages;
    in
    mkCheck "module-iconTheme-default-off" (
      !lib.any (pkg: lib.hasInfix "papirus" (pkg.name or "")) packages
    );

  # Test: GTK does not read GTK_ICON_THEME, so do not pretend to select a theme
  module-no-icon-theme-variable =
    let
      eval = evalNixos {
        apps = [ "hello" ];
        iconTheme.enable = true;
      };
    in
    mkCheck "module-no-icon-theme-variable" (!(eval.config.environment.variables ? GTK_ICON_THEME));

  # ===========================================================================
  # PROFILE CONTENTS
  # ===========================================================================

  # Test: what ends up in the system profile. Uses the same function and
  # settings as nixos/modules/config/system-path.nix, without the base system.
  module-profile =
    let
      eval = evalNixos {
        packages = [ pkgs.hello ];
        cliApps = [ "tree" ];
      };
      profile = pkgs.buildEnv {
        name = "module-profile";
        # The wrapper comes first, the real package must still win
        paths = deferredFrom eval.config.environment.systemPackages ++ [ pkgs.hello ];
        inherit (eval.config.environment) pathsToLink;
        ignoreCollisions = true;
      };
    in
    pkgs.runCommand "check-module-profile" { } ''
      cd ${profile}
      fail() { echo "FAIL: $1"; exit 1; }
      test -f share/applications/hello.desktop || fail "desktop file not linked"
      test -f share/deferred-apps/apps.d/hello.json || fail "manifest of hello not linked"
      test -f share/deferred-apps/apps.d/tree.json || fail "manifest of tree not linked"
      test "$(readlink -f bin/hello)" = ${pkgs.hello}/bin/hello || fail "the wrapper hides the real hello"
      test "$(basename "$(readlink -f bin/tree)")" = deferred-tree || fail "tree is not deferred"
      touch $out
    '';

  # ===========================================================================
  # ALL REAL APPS AS ONE BUILD
  # ===========================================================================

  module-all-packages =
    let
      build =
        (evalNixos {
          packages = [ pkgs.hello ];
          cliPackages = [ pkgs.jq ];
          # Left out, see module-all-packages-warning
          apps = [ "tree" ];
          extraApps.cow.package = pkgs.cowsay;
          paths.folder = pkgs.jq.dev;
        }).config.system.build.deferredApps;
    in
    pkgs.runCommand "check-module-all-packages" { } ''
      fail() { echo "FAIL: $1"; find ${build}/ -type l -printf "%p -> %l\n"; exit 1; }
      check() { [ "$(readlink ${build}/"$1")" = "$2" ] || fail "$1"; }
      check apps/hello ${pkgs.hello}
      # The output that the launcher runs
      check apps/jq ${lib.getBin pkgs.jq}
      check apps/cow ${pkgs.cowsay}
      check folders/folder ${pkgs.jq.dev}
      [ "$(find ${build}/ -type l | wc -l)" = 4 ] || fail "other content"
      touch $out
    '';

  # Nix code cannot read a warning, so this runs Nix
  module-all-packages-warning =
    pkgs.runCommand "check-module-all-packages-warning" { nativeBuildInputs = [ pkgs.nix ]; }
      ''
        export HOME="$PWD" NIX_STATE_DIR="$PWD/state" NIX_LOG_DIR="$PWD/log" NIX_CONF_DIR="$PWD"
        cat > eval.nix <<'EOF'
        deferredApps:
        (import ${self.inputs.nixpkgs}/nixos/lib/eval-config.nix {
          system = "${pkgs.stdenv.hostPlatform.system}";
          modules = [
            ${self}/modules/nixos.nix
            {
              system.stateVersion = "25.11";
              programs.deferredApps = deferredApps // { enable = true; };
            }
          ];
        }).config.system.build.deferredApps.drvPath
        EOF

        build() { nix-instantiate --eval --strict -E "import ./eval.nix { $1 }" 2> log || { cat log; exit 1; }; }
        fail() { echo "FAIL: $1"; cat log; exit 1; }
        build 'packages = [ (import ${self.inputs.nixpkgs} { }).hello ]; apps = [ "tree" ]; cliApps = [ "jq" ];'
        grep -q "leaves out the apps that are configured by name only: jq, tree$" log ||
          fail "no warning about apps that are left out"
        build 'extraApps.tree.package = (import ${self.inputs.nixpkgs} { }).tree;'
        if grep -q "leaves out" log; then fail "a warning without a reason"; fi
        touch $out
      '';

  # No derivation that the system is built from may need a real app, or every app
  # would be installed. Reads the .drv files, so that nothing has to be built.
  module-all-packages-not-in-system =
    let
      app = pkgs.runCommand "only-in-the-build-1.0" { pname = "only-in-the-build"; } "mkdir $out";
      buildWith =
        extra:
        (evalModule {
          imports = [ extra ];
          programs.deferredApps = {
            enable = true;
            packages = [ app ];
            paths.folder = app;
          };
        }).config.system.build;
      build = buildWith { };
      recipe = drv: builtins.unsafeDiscardOutputDependency drv.drvPath;
    in
    # Not even evaluated
    assert
      build.toplevel.drvPath == (buildWith {
        system.build.deferredApps = lib.mkForce (throw "the system uses system.build.deferredApps");
      }).toplevel.drvPath;
    pkgs.runCommand "check-module-all-packages-not-in-system"
      {
        toplevelRecipe = recipe build.toplevel;
        appsRecipe = recipe build.deferredApps;
      }
      ''
        needed() {
          echo "$1" > todo
          cp todo seen
          while [ -s todo ]; do
            # Only the inputs: the text of a launcher names the .drv file of its app
            { xargs grep -oh "(\"$NIX_STORE/[^\"]*\.drv\",\[" < todo || true; } |
              grep -o "/[^\"]*" | sort -u > found
            comm -13 seen found > todo
            sort -u -o seen seen todo
          done
          cat seen
        }
        needed "$appsRecipe" > all.txt
        needed "$toplevelRecipe" > system.txt
        app="/[0-9a-z]*-only-in-the-build-1[.]0[.]drv$"
        grep -q -e "$app" all.txt || { echo "FAIL: the build has no app"; exit 1; }
        grep -q -e "-deferred-only-in-the-build-" system.txt || { echo "FAIL: no launcher"; exit 1; }
        if grep -e "$app" system.txt; then echo "FAIL: the system needs the app"; exit 1; fi
        touch $out
      '';

  # ===========================================================================
  # LAUNCHERS IN THE REST OF THE CONFIGURATION
  # ===========================================================================

  # The examples of docs/options.md
  module-launchers-examples =
    let
      eval = evalModule (
        { config, ... }:
        let
          inherit (config.programs.deferredApps) launchers;
        in
        {
          programs.deferredApps = {
            enable = true;
            packages = [
              pkgs.hello
              pkgs.cowsay
            ];
            extraApps.cowsay.mimeTypes = [ "application/x-blender" ];
          };
          environment.etc."xdg/autostart/hello.desktop".source =
            "${launchers.hello}/share/applications/${launchers.hello.deferred.desktopId}";
          systemd.user.services.hello = {
            wantedBy = [ "graphical-session.target" ];
            path = [ "/run/current-system/sw" ];
            serviceConfig.ExecStart = "${lib.getExe launchers.hello} --greeting=hi";
          };
          xdg.mime.defaultApplications."application/x-blender" = launchers.cowsay.deferred.desktopId;
        }
      );
      inherit (eval.config.environment) etc;
      profile = pkgs.buildEnv {
        name = "launchers-profile";
        paths = deferredFrom eval.config.environment.systemPackages;
        inherit (eval.config.environment) pathsToLink;
      };
      files = pkgs.linkFarm "launchers-files" {
        autostart = etc."xdg/autostart/hello.desktop".source;
        unit = eval.config.systemd.user.units."hello.service".unit;
        mimeapps = etc."xdg/mimeapps.list".source;
        inherit profile;
      };
      plain = builtins.unsafeDiscardStringContext;
    in
    pkgs.runCommand "check-module-launchers-examples"
      {
        nativeBuildInputs = [ pkgs.glib ];
        exportReferencesGraph = [
          "closure"
          files
        ];
      }
      ''
        fail() { echo "FAIL: $1"; exit 1; }
        program=$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' ${files}/autostart)
        [ -x "$program" ] || fail "autostart entry starts nothing: $program"
        unit=${files}/unit/hello.service
        grep -qx 'ExecStart=.*-deferred-hello-.*/bin/hello --greeting=hi' "$unit" || fail "wrong command"
        grep -q '^Environment="PATH=/run/current-system/sw/bin:' "$unit" || fail "the launcher cannot find Nix"

        # What the desktop makes of it
        mkdir -p home config/xdg
        cp ${files}/mimeapps config/xdg/mimeapps.list
        export HOME="$PWD/home" XDG_CONFIG_DIRS="$PWD/config/xdg"
        export XDG_DATA_DIRS="${files}/profile/share:${pkgs.shared-mime-info}/share"
        gio mime application/x-blender > mime
        grep -q "Default application .*: cowsay.desktop" mime || { cat mime; fail "not the default"; }

        for app in ${plain pkgs.hello.outPath} ${plain pkgs.cowsay.outPath}; do
          if grep -qx "$app" closure; then fail "$app is installed"; fi
        done
        touch $out
      '';

  # ===========================================================================
  # MODULE ENABLE/DISABLE TESTS
  # ===========================================================================

  # Test: Module disabled (enable = false)
  module-disabled =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = false;
          apps = [ "hello" ];
        };
      };
      # systemPackages should not contain deferred-hello
      hasDeferred = lib.any (
        pkg: lib.hasInfix "deferred-hello" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    mkCheck "module-disabled" (!hasDeferred);

  # ===========================================================================
  # MODULE COLLISION AND ERROR TESTS
  # ===========================================================================

  # Test: Module THROWS on collision
  module-collision-throws =
    let
      tryEval = builtins.tryEval (
        let
          eval = evalModule {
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
        builtins.deepSeq eval.config.environment.systemPackages true
      );
    in
    mkCheck "module-collision-throws" (!tryEval.success);

  # Test: Module with nonexistent package in apps should throw
  module-error-nonexistent-package =
    let
      tryEval = builtins.tryEval (
        let
          eval = evalModule {
            programs.deferredApps = {
              enable = true;
              apps = [ "this-package-definitely-does-not-exist-xyz123" ];
            };
          };
        in
        builtins.deepSeq eval.config.environment.systemPackages true
      );
    in
    mkCheck "module-error-nonexistent-package" (!tryEval.success);

  # Test: Module collision between apps and extraApps should throw
  module-error-apps-extraApps-collision =
    let
      tryEval = builtins.tryEval (
        let
          eval = evalModule {
            programs.deferredApps = {
              enable = true;
              apps = [ "hello" ];
              extraApps = {
                cowsay = {
                  exe = "hello"; # Collides with hello from apps
                };
              };
            };
          };
        in
        builtins.deepSeq eval.config.environment.systemPackages true
      );
    in
    mkCheck "module-error-apps-extraApps-collision" (!tryEval.success);

  # ===========================================================================
  # INTEGRATION TEST - Full build verification
  # ===========================================================================

  # Test: Full module build with output verification
  integration-full-build =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          apps = [ "hello" ];
          extraApps = {
            cowsay = {
              createTerminalCommand = false;
            };
            tree = {
              exe = "my-custom-tree"; # Use a DIFFERENT exe to actually test override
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "integration-full-build";
      paths = deferredPkgs;
      postBuild = ''
        echo "Verifying full module build..."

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

        echo "All integration checks passed!"
      '';
    };

  # ===========================================================================
  # MODULE WITH NESTED PACKAGES
  # ===========================================================================

  # Test: Module with nested packages in apps list
  module-nested-apps =
    let
      eval = evalModule {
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
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-nested-apps";
      paths = deferredPkgs;
      postBuild = ''
        # Verify both apps are present
        test -x "$out/libexec/deferred-hello" || { echo "FAIL: hello missing"; exit 1; }
        test -x "$out/libexec/deferred-python313Packages.numpy" || { echo "FAIL: numpy missing"; exit 1; }

        # Verify desktop files
        test -f "$out/share/applications/hello.desktop" || { echo "FAIL: hello.desktop missing"; exit 1; }
        test -f "$out/share/applications/python313Packages.numpy.desktop" || \
          { echo "FAIL: numpy.desktop missing"; exit 1; }

        echo "Module nested apps test passed"
      '';
    };

  # Test: Module with nested packages in extraApps
  module-nested-extraApps =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps = {
            "python313Packages.numpy" = {
              desktopName = "NumPy";
              createTerminalCommand = false;
            };
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-nested-extraApps";
      paths = deferredPkgs;
      postBuild = ''
        # numpy should NOT have terminal command
        test ! -L "$out/bin/numpy" 2>/dev/null || { echo "FAIL: numpy should not have bin"; exit 1; }

        # But should have desktop file with custom name
        test -f "$out/share/applications/python313Packages.numpy.desktop" || \
          { echo "FAIL: numpy.desktop missing"; exit 1; }

        grep -q 'Name=NumPy' "$out/share/applications/python313Packages.numpy.desktop" || \
          { echo "FAIL: custom desktop name not applied"; exit 1; }
      '';
    };

  # Test: Module nested package with per-app flakeRef
  module-nested-per-app-flakeRef =
    let
      eval = evalModule {
        programs.deferredApps = {
          enable = true;
          flakeRef = "nixpkgs";
          extraApps = {
            "python313Packages.numpy" = {
              flakeRef = "github:NixOS/nixpkgs/nixos-25.11";
            };
          };
        };
      };
      deferredPkgs = builtins.filter (
        pkg: lib.hasPrefix "deferred-" (pkg.name or "")
      ) eval.config.environment.systemPackages;
    in
    pkgs.symlinkJoin {
      name = "check-module-nested-per-app-flakeRef";
      paths = deferredPkgs;
      postBuild = ''
        grep -q 'FLAKE_REF="github:NixOS/nixpkgs/nixos-25.11"' \
          "$out/libexec/deferred-python313Packages.numpy" || \
          { echo "FAIL: custom flakeRef not applied"; exit 1; }
      '';
    };
}
