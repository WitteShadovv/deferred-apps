# App set tests
#
# Tests for how the module combines `apps`, `packages`, `cliApps`, `cliPackages`
# and `extraApps` into one set of apps. The logic is shared by both modules, so
# these tests use the Home Manager module, which evaluates much faster.
#
# They look at `passthru.deferred` of the wrappers instead of building them.
#
{
  pkgs,
  lib,
  self,
  helpers,
}:

let
  inherit (helpers)
    deferredAppsLib
    evalHomeModule
    mkCheck
    mkClosureCheck
    ;

  evalApps =
    modules:
    evalHomeModule {
      imports = map (deferredApps: { programs.deferredApps = deferredApps; }) (
        [ { enable = true; } ] ++ modules
      );
      options.warnings = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
    };
  packagesOf = modules: (evalApps modules).config.home.packages;
  warningsOf = modules: (evalApps modules).config.warnings;

  # One wrapper for each app, or an evaluation error
  wrappersOf = modules: lib.filter (pkg: pkg ? deferred) (packagesOf modules);
  # name -> manifest
  appsOf =
    modules:
    lib.listToAttrs (map (w: lib.nameValuePair w.deferred.name w.deferred) (wrappersOf modules));
  count = modules: lib.length (wrappersOf modules);
  # The text of the generated script
  scriptOf = module: (lib.head (wrappersOf [ module ])).wrapperScript.text;

  fails =
    modules:
    !(builtins.tryEval (builtins.deepSeq (map (w: w.drvPath) (packagesOf modules)) true)).success;

  isPackage = package: app: app.outPath == builtins.unsafeDiscardStringContext package.outPath;
in
{
  # ===========================================================================
  # DUPLICATES
  # ===========================================================================

  # Two modules may ask for the same app
  app-set-duplicates-merge = mkCheck "app-set-duplicates-merge" (
    count [
      { apps = [ "hello" ]; }
      { apps = [ "hello" ]; }
    ] == 1
    &&
      count [
        { packages = [ pkgs.hello ]; }
        { packages = [ pkgs.hello ]; }
      ] == 1
    &&
      count [
        { cliApps = [ "hello" ]; }
        { cliApps = [ "hello" ]; }
        { cliPackages = [ pkgs.tree ]; }
        { cliPackages = [ pkgs.tree ]; }
      ] == 2
  );

  # It is not clear which one is wanted if the entries differ
  app-set-different-duplicates-fail = mkCheck "app-set-different-duplicates-fail" (
    fails [
      { apps = [ "hello" ]; }
      { packages = [ pkgs.hello ]; }
    ]
    && fails [
      { apps = [ "hello" ]; }
      { cliApps = [ "hello" ]; }
    ]
    && fails [
      {
        packages = [
          pkgs.hello
          (pkgs.hello.overrideAttrs { postPatch = "true"; })
        ];
      }
    ]
  );

  # ===========================================================================
  # EXTRAAPPS OVERRIDES
  # ===========================================================================

  # Every list accepts per-app settings, the rest comes from the list
  app-set-extraApps-overrides-lists =
    let
      extraApps.hello.gcRoot = true;
      appFrom =
        list:
        let
          apps = appsOf [ (list // { inherit extraApps; }) ];
        in
        assert lib.attrNames apps == [ "hello" ];
        assert apps.hello.gcRoot;
        apps.hello;
      fromApps = appFrom { apps = [ "hello" ]; };
      fromCliApps = appFrom { cliApps = [ "hello" ]; };
      fromPackages = appFrom { packages = [ pkgs.hello ]; };
      fromCliPackages = appFrom { cliPackages = [ pkgs.hello ]; };
    in
    mkCheck "app-set-extraApps-overrides-lists" (
      fromApps.mode == "pname"
      && !fromApps.cliOnly
      && fromCliApps.mode == "pname"
      && fromCliApps.cliOnly
      && isPackage pkgs.hello fromPackages
      && !fromPackages.cliOnly
      && isPackage pkgs.hello fromCliPackages
      && fromCliPackages.cliOnly
    );

  # extraApps can replace the package and settle what the lists disagree about
  app-set-extraApps-decides =
    let
      apps = appsOf [
        {
          apps = [ "hello" ];
          cliPackages = [ pkgs.hello ];
          extraApps.hello = {
            package = pkgs.cowsay;
            cliOnly = false;
          };
        }
      ];
    in
    mkCheck "app-set-extraApps-decides" (
      lib.attrNames apps == [ "hello" ] && isPackage pkgs.cowsay apps.hello && !apps.hello.cliOnly
    );

  # Versions of a package share their pname. The names from extraApps keep them
  # apart, as the error message says.
  app-set-same-pname =
    let
      apps = appsOf [
        {
          cliPackages = [ pkgs.python313 ];
          extraApps.python312 = {
            package = pkgs.python312;
            cliOnly = true;
          };
        }
      ];
    in
    mkCheck "app-set-same-pname" (
      fails [
        {
          cliPackages = [
            pkgs.python312
            pkgs.python313
          ];
        }
      ]
      &&
        lib.mapAttrs (_: app: app.exe) apps == {
          python3 = "python3.13";
          python312 = "python3.12";
        }
    );

  # An entry that was meant for a listed app, but has another name
  app-set-extraApps-misnamed =
    let
      tool = pkgs.hello.overrideAttrs {
        pname = "Tool-Studio";
        meta.mainProgram = "Tool";
      };
      packages.packages = [ tool ];
      with' = extraApps: [ (packages // { inherit extraApps; }) ];
      gui = {
        createTerminalCommand = false;
        exe = "tool";
      };
      warns = text: modules: lib.any (lib.hasInfix text) (warningsOf modules);
    in
    mkCheck "app-set-extraApps-misnamed" (
      # Not known in nixpkgs, or the same command twice: stopped before, too
      fails (with' {
        tool.categories = [ "Utility" ];
      })
      && fails (with' {
        tool.exe = "tool";
      })
      # This makes two launchers and works, so it is only a warning
      && !fails (with' {
        tool = gui;
      })
      && warns "Did you mean extraApps.Tool-Studio?" (with' {
        tool = gui;
      })
      && warns "Did you mean extraApps.Tool-Studio?" (with' {
        tool-studio = gui;
      })
      &&
        warns
          "'python313Packages.numpy' from apps looks like the same app. Did you mean extraApps.\"python313Packages.numpy\"?"
          [
            {
              apps = [ "python313Packages.numpy" ];
              extraApps.numpy = gui;
            }
          ]
      # The right name, another app, and a second launcher on purpose
      &&
        warningsOf (with' {
          Tool-Studio.gcRoot = true;
          cowsay = { };
        }) == [ ]
      &&
        warningsOf (with' {
          tool = gui // {
            package = tool;
          };
        }) == [ ]
      &&
        warningsOf (with' {
          tool = gui // {
            flakeRef = "github:example/tools";
          };
        }) == [ ]
    );

  # What the errors say. Nix code cannot read the text of an error, so this runs Nix.
  app-set-error-texts =
    pkgs.runCommand "check-app-set-error-texts" { nativeBuildInputs = [ pkgs.nix ]; }
      ''
        export HOME="$PWD" NIX_STATE_DIR="$PWD/state" NIX_LOG_DIR="$PWD/log" NIX_CONF_DIR="$PWD"
        cat > eval.nix <<'EOF'
        deferredApps:
        let
          pkgs = import ${self.inputs.nixpkgs} {
            system = "${pkgs.stdenv.hostPlatform.system}";
            config = { };
          };
          helpers = import ${self}/tests/lib.nix {
            inherit pkgs;
            inherit (pkgs) lib;
            inherit (pkgs.stdenv.hostPlatform) system;
            self.homeManagerModules.default = ${self}/modules/home-manager.nix;
          };
        in
        map (package: package.drvPath)
          (helpers.evalHomeModule {
            options.warnings = pkgs.lib.mkOption { };
            config.programs.deferredApps = deferredApps // { enable = true; };
          }).config.home.packages
        EOF

        # The settings, then texts that the error must have
        stops_with() {
          if nix-instantiate --eval --strict -E "import ./eval.nix { $1 }" > out 2> error; then
            echo "FAIL: no error for: $1"
            exit 1
          fi
          for text in "''${@:2}"; do
            grep -qF -- "$text" error || { echo "FAIL: no '$text' in:"; cat error; exit 1; }
          done
        }
        nix-instantiate --eval --strict -E 'import ./eval.nix { apps = [ "hello" ]; }'

        stops_with 'apps = [ "gimpp" ];' "Similar names: gimp"
        # The options of the module, not the argument of the library
        stops_with 'apps = [ "unrar" ];' "set programs.deferredApps.allowUnfree = true"
        # Not known in nixpkgs, and the same command twice
        stops_with 'apps = [ "obs-studio" ]; extraApps.OBS-studio = { };' \
          "Did you mean extraApps.obs-studio?"
        stops_with 'apps = [ "obs-studio" ]; extraApps.obs.exe = "obs";' \
          "Did you mean extraApps.obs-studio?" "Terminal command collision" \
          "'obs' -> 'obs-studio' (apps), 'obs' (extraApps)"
        touch $out
      '';

  # An app that is deferred and also installed normally
  app-set-installed-twice =
    let
      tool =
        pname: version:
        pkgs.hello.overrideAttrs {
          inherit pname version;
          __intentionallyOverridingVersion = true;
          meta.mainProgram = "Tool";
        };
      app = tool "tool" "1.0";
      # The installed package that the warning names, null without a warning
      warned =
        installed: deferredApps:
        let
          warnings =
            (evalHomeModule {
              options.warnings = lib.mkOption { type = lib.types.listOf lib.types.str; };
              config = {
                home.packages = installed;
                programs.deferredApps = {
                  enable = true;
                }
                // deferredApps;
              };
            }).config.warnings;
        in
        if warnings == [ ] then
          null
        else
          assert lib.length warnings == 1;
          lib.head (builtins.match ".*  - [^ ]+ \\(([^)]*)\\)\n.*" (lib.head warnings));
      packages.packages = [ app ];
      launcher = deferredAppsLib.mkDeferredApp { package = app; };
      repackaged = pkgs.symlinkJoin {
        inherit (launcher) pname version meta;
        paths = [ launcher ];
      };
    in
    mkCheck "app-set-installed-twice" (
      warned [ app ] packages == "tool-1.0"
      && warned [ app ] { cliPackages = [ app ]; } == "tool-1.0"
      && warned [ pkgs.hello ] { apps = [ "hello" ]; } == pkgs.hello.name
      # Another version, or a variant with another name
      && warned [ (tool "tool" "2.0") ] packages == "tool-2.0"
      && warned [ (tool "wrapped-tool" "1.0") ] packages == "wrapped-tool-1.0"
      # Another app, and only launchers
      && warned [ pkgs.hello ] packages == null
      && warned [ (tool "tool-of-others" "3.0") ] packages == null
      && warned [ ] packages == null
      && warned [ launcher ] packages == null
      && warned [ repackaged ] packages == null
      # On purpose
      && warned [ app ] { extraApps.tool-unstable.package = tool "tool" "2.0"; } == null
      && warned [ (pkgs.writeShellScriptBin "tool" "exec tool --quiet") ] packages == null
      &&
        warned [ pkgs.hello ] {
          extraApps.hello = {
            flakeRef = "github:example/tools";
            exe = "hello";
          };
        } == null
      &&
        warned [ app ] {
          extraApps.tool = {
            package = tool "tool" "2.0";
            createTerminalCommand = false;
            desktopId = "tool2";
          };
        } == null
      # Other settings, also a flake for all apps, do not make it a second one
      && warned [ app ] (packages // { extraApps.tool.gcRoot = true; }) == "tool-1.0"
      &&
        warned [ pkgs.hello ] {
          apps = [ "hello" ];
          flakeRef = "github:NixOS/nixpkgs/nixos-unstable";
        } == pkgs.hello.name
      # Not the program
      && warned [ pkgs.bash.man ] { packages = [ pkgs.bash ]; } == null
      # Values that only this check reads
      &&
        warned [
          (app // { meta.mainProgram = null; })
          (app // { meta.mainProgram = "${pkgs.hello}/bin/hello"; })
        ] packages == null
    );

  # Nixpkgs has removed the name, the flake of the app still has it
  app-set-removed-name = mkCheck "app-set-removed-name" (
    let
      eval = (evalApps [ { extraApps.removed-app.exe = "app"; } ]).extendModules {
        specialArgs.pkgs = pkgs // {
          removed-app = throw "'removed-app' has been removed";
        };
        modules = [ { programs.deferredApps.flakeRef = "github:example/tools"; } ];
      };
    in
    eval.config.warnings == [ ]
    && lib.isString eval.config.programs.deferredApps.launchers.removed-app.drvPath
  );

  # An explicit value wins even if it equals the default of the option
  app-set-categories =
    let
      package = pkgs.hello.overrideAttrs {
        desktopItem = pkgs.makeDesktopItem {
          name = "x";
          desktopName = "X";
          categories = [ "Game" ];
        };
      };
      categoriesOf =
        app:
        let
          wrapper = lib.head (wrappersOf [
            {
              extraApps.hello = app // {
                inherit package;
              };
            }
          ]);
        in
        lib.head (lib.filter (lib.hasPrefix "Categories=") (lib.splitString "\n" wrapper.desktopItem.text));
    in
    mkCheck "app-set-categories" (
      categoriesOf { } == "Categories=Game"
      && categoriesOf { categories = [ "Utility" ]; } == "Categories=Utility"
    );

  # An app by name takes the global setting, unless it has its own
  app-set-allowUnfree =
    let
      unfree.apps = [ "unrar" ];
      impure = module: lib.hasInfix ''NEEDS_IMPURE="1"'' (scriptOf (unfree // module));
      own = allowUnfree: { extraApps.unrar = { inherit allowUnfree; }; };
    in
    mkCheck "app-set-allowUnfree" (
      fails [ unfree ]
      && impure { allowUnfree = true; }
      && impure (own true)
      && impure ({ allowUnfree = true; } // own null)
      && fails [ (unfree // { allowUnfree = true; } // own false) ]
      # A free app never needs it
      && !impure {
        apps = [ "hello" ];
        allowUnfree = true;
      }
    );

  # ===========================================================================
  # NOTIFICATIONS
  # ===========================================================================

  app-set-notifications =
    let
      quiet = {
        showNotification = false;
        apps = [ "hello" ];
      };
      script = scriptOf quiet;
      overridden = scriptOf (
        quiet
        // {
          extraApps.hello = {
            showNotification = true;
          };
        }
      );
    in
    mkCheck "app-set-notifications" (
      lib.hasInfix ''SHOW_NOTIFICATION="0"'' script
      && lib.hasInfix ''SHOW_NOTIFICATION="1"'' overridden
      && lib.hasInfix ''SHOW_NOTIFICATION="1"'' (scriptOf {
        apps = [ "hello" ];
      })
    );

  # ===========================================================================
  # DOWNLOADS
  # ===========================================================================

  # Each app takes the global settings, unless it has its own
  app-set-download-options =
    let
      global = {
        confirmDownload = "ask";
        minFreeSpaceMb = 100;
        notificationDetail = "generic";
      };
      apps.apps = [ "hello" ];
      values = script: lib.filter (lib.hasInfix "=") (lib.splitString "\n" script);
      has = script: lib.all (line: lib.elem "_deferred_${line}" (values script));
    in
    mkCheck "app-set-download-options" (
      has (scriptOf apps) [
        ''FLAKE_REF="nixpkgs"''
        ''CONFIRM_DOWNLOAD="never"''
        ''MIN_FREE_SPACE_MB="0"''
        ''NOTIFICATION_DETAIL="full"''
      ]
      && has (scriptOf (apps // global // { extraApps.hello = { }; })) [
        ''CONFIRM_DOWNLOAD="ask"''
        ''MIN_FREE_SPACE_MB="100"''
        ''NOTIFICATION_DETAIL="generic"''
      ]
      &&
        has
          (scriptOf (
            apps
            // global
            // {
              extraApps.hello = {
                confirmDownload = "never";
                minFreeSpaceMb = 0;
                notificationDetail = "full";
              };
            }
          ))
          [
            ''CONFIRM_DOWNLOAD="never"''
            ''MIN_FREE_SPACE_MB="0"''
            ''NOTIFICATION_DETAIL="full"''
          ]
      && fails [ (apps // { confirmDownload = "always"; }) ]
      && fails [ (apps // { minFreeSpaceMb = -1; }) ]
    );

  # Only with keepDrv does a wrapper refer to the derivation of its package. By
  # default, that is for unfree packages. This is the way for an old Home Manager
  # without home.extraDependencies, see keep-recipes.nix for the others.
  app-set-keepDrv =
    let
      keeps = module: builtins.hasContext (lib.head (wrappersOf [ module ])).wrapperScript.text;
      packages.packages = [ pkgs.hello ];
      unfree.packages = [
        (
          pkgs.hello
          // {
            meta = pkgs.hello.meta // {
              license = lib.licenses.unfree;
            };
          }
        )
      ];
    in
    mkCheck "app-set-keepDrv" (
      !keeps packages
      && keeps unfree
      && !keeps (unfree // { keepDrv = false; })
      && !keeps (packages // { keepDrv = "unfree"; })
      && fails [ (packages // { keepDrv = "free"; }) ]
      && keeps (packages // { keepDrv = true; })
      && keeps (packages // { extraApps.hello.keepDrv = true; })
      && !keeps (
        packages
        // {
          keepDrv = true;
          extraApps.hello.keepDrv = false;
        }
      )
      # Has no meaning without a package, and must not be an error
      && !keeps {
        apps = [ "hello" ];
        keepDrv = true;
      }
    );

  # gcRoot and keepFor of an app win over both global settings
  app-set-keepFor =
    let
      packages = {
        packages = [ pkgs.hello ];
      };
      protection =
        module:
        let
          script = scriptOf (packages // module);
          has = line: lib.hasInfix "\n_deferred_${line}\n" script;
        in
        if has ''KEEP_FOR="1"'' then
          assert has ''GC_ROOT="1"'';
          "for a time"
        else if has ''GC_ROOT="1"'' then
          "forever"
        else
          "none";
      own = extraApp: { extraApps.hello = extraApp; };
    in
    mkCheck "app-set-keepFor" (
      protection { } == "none"
      && protection { keepFor = "60d"; } == "for a time"
      && protection { keepFor = 60; } == "for a time"
      &&
        protection (own {
          keepFor = "60d";
        }) == "for a time"
      && protection ({ gcRoot = true; } // own { keepFor = "60d"; }) == "for a time"
      && protection ({ keepFor = "60d"; } // own { gcRoot = true; }) == "forever"
      && protection ({ keepFor = "60d"; } // own { gcRoot = false; }) == "none"
      && (appsOf [ (packages // { keepFor = "60d"; }) ]).hello.gcRoot
      && (appsOf [ (packages // { keepFor = "8w"; }) ]).hello.keepForHours == 8 * 7 * 24
      # By name as well
      && lib.hasInfix ''KEEP_FOR="1"'' (scriptOf {
        apps = [ "hello" ];
        keepFor = "60d";
      })
      # Contradictions
      && fails [
        (
          packages
          // {
            keepFor = "60d";
            gcRoot = true;
          }
        )
      ]
      && fails [
        (
          packages
          // own {
            keepFor = "60d";
            gcRoot = true;
          }
        )
      ]
      && fails [
        (
          packages
          // own {
            keepFor = "60d";
            gcRoot = false;
          }
        )
      ]
      && fails [ (packages // { keepFor = "2 months"; }) ]
    );

  app-set-updates =
    let
      packages.packages = [ pkgs.hello ];
      has = module: line: lib.hasInfix "\n_deferred_${line}\n" (scriptOf module);
      isOn =
        module: has module ''UPDATES="background"'' && lib.hasInfix "start_old_version()" (scriptOf module);
      background = {
        updates = "background";
      };
    in
    mkCheck "app-set-updates" (
      !isOn packages
      && isOn (packages // background)
      && isOn (packages // { extraApps.hello = background; })
      && !isOn (packages // background // { extraApps.hello.updates = "wait"; })
      && has (packages // background) ''VERSION="${pkgs.hello.version}"''
      && has (packages // background) ''UPDATES_MAX_AGE="604800"''
      && has (
        packages
        // background
        // {
          updatesMaxAge = 3;
          extraApps.hello.updatesMaxAge = "12h";
        }
      ) ''UPDATES_MAX_AGE="43200"''
      # Has no meaning without a package, and must not be an error
      && !isOn (background // { apps = [ "hello" ]; })
    );

  app-set-open-after-download =
    let
      packages.packages = [ pkgs.hello ];
      ask.openAfterDownload = "ask";
      asks =
        module:
        lib.hasInfix "ask_to_open()" (scriptOf module)
        && lib.hasInfix "\n_deferred_OPEN_AFTER_DOWNLOAD=\"ask\"\n" (scriptOf module);
    in
    mkCheck "app-set-open-after-download" (
      !asks packages
      && asks (packages // ask)
      && asks (ask // { apps = [ "hello" ]; })
      && asks (packages // { extraApps.hello = ask; })
      && !asks (packages // ask // { extraApps.hello.openAfterDownload = "always"; })
      && !asks (ask // { cliPackages = [ pkgs.hello ]; })
      # As the documentation says
      && lib.hasInfix "\n_deferred_LONG_DOWNLOAD=45 " (scriptOf (packages // ask))
    );

  # ===========================================================================
  # COMMAND AND ICONS
  # ===========================================================================

  app-set-cli =
    let
      hasCli = modules: lib.any (pkg: pkg.meta.mainProgram or "" == "deferred-apps") (packagesOf modules);
    in
    mkCheck "app-set-cli" (!hasCli [ ] && hasCli [ { cli.enable = true; } ]);

  app-set-iconTheme-resolve =
    let
      themeOf =
        iconTheme:
        (lib.head (wrappersOf [
          {
            apps = [ "hello" ];
            inherit iconTheme;
          }
        ])).iconThemePath;
    in
    mkCheck "app-set-iconTheme-resolve" (
      themeOf { resolve = false; } == ""
      && lib.hasSuffix "/Papirus-Light" (themeOf {
        name = "Papirus-Light";
      })
      &&
        themeOf {
          package = pkgs.adwaita-icon-theme;
          name = "Adwaita";
        } == "${pkgs.adwaita-icon-theme}/share/icons/Adwaita"
    );

  # ===========================================================================
  # LAUNCHERS FOR OTHER PARTS OF THE CONFIGURATION
  # ====================================================================
  app-set-launchers =
    let
      launchersOf = modules: (evalApps modules).config.programs.deferredApps.launchers;
      modules = [
        {
          packages = [ pkgs.hello ];
          cliPackages = [ pkgs.jq ];
          apps = [ "tree" ];
          extraApps = {
            hidden = {
              package = pkgs.cowsay;
              createTerminalCommand = false;
              desktopId = "org.example.Hidden";
            };
            Mixed = {
              package = pkgs.hello;
              exe = "Mixed-Case";
            };
          };
        }
      ];
      launchers = launchersOf modules;
      installed = lib.listToAttrs (
        map (launcher: lib.nameValuePair launcher.deferred.name launcher) (wrappersOf modules)
      );
      withoutHidden = lib.filterAttrs (name: _: name != "hidden");
    in
    assert
      lib.attrNames launchers == [
        "Mixed"
        "hello"
        "hidden"
        "jq"
        "tree"
      ];
    # The same ones as in the profile, if they have a terminal command
    assert
      lib.mapAttrs (_: launcher: launcher.outPath) (withoutHidden launchers)
      == lib.mapAttrs (_: launcher: launcher.outPath) (withoutHidden installed);
    assert launchers.hidden.deferred == installed.hidden.deferred;
    # One broken app does not break the others
    assert
      lib.getExe
        (launchersOf [
          {
            packages = [ pkgs.hello ];
            extraApps.broken = {
              package = pkgs.hello;
              exe = "broken";
              description = throw "broken";
            };
          }
        ]).hello == lib.getExe launchers.hello;
    # The module does not have to be enabled
    assert
      lib.getExe
        (evalHomeModule {
          programs.deferredApps.packages = [ pkgs.hello ];
        }).config.programs.deferredApps.launchers.hello == lib.getExe launchers.hello;
    # Read-only
    assert
      !(builtins.tryEval (lib.attrNames (launchersOf (modules ++ [ { launchers = { }; } ])))).success;
    pkgs.runCommand "check-app-set-launchers" { } ''
      fail() { echo "FAIL: $1"; exit 1; }
      check() {
        [ -x "$2" ] || fail "$1: no program $2"
        [ "$(basename "$(readlink -f "$2")")" = "deferred-$1" ] || fail "$1: $2 is not its launcher"
      }
      ${lib.concatStrings (
        lib.mapAttrsToList (name: launcher: ''
          check ${name} ${lib.getExe launcher}
        '') launchers
      )}
      [ ! -e ${installed.hidden}/bin ] || fail "the installed launcher has a terminal command"
      [ -f ${launchers.hidden}/share/applications/${launchers.hidden.deferred.desktopId} ] ||
        fail "no desktop file"
      # Up to the point where it needs Nix, which is not here
      if ${lib.getExe launchers.hidden} 2>log; then fail "started without Nix"; fi
      grep -q "Nix was not found" log || { cat log; fail "the launcher does not run"; }
      touch $out
    '';

  app-set-launchers-closure =
    let
      launchers =
        (evalApps [
          {
            packages = [ pkgs.hello ];
            extraApps.cow = {
              package = pkgs.cowsay;
              createTerminalCommand = false;
            };
          }
        ]).config.programs.deferredApps.launchers;
      plain = builtins.unsafeDiscardStringContext;
    in
    mkClosureCheck "app-set-launchers-closure"
      (pkgs.writeText "autostart" ''
        ${lib.getExe launchers.hello}
        ${lib.getExe launchers.cow}
      '')
      {
        requiredPatterns = [
          "/[0-9a-z]+-deferred-hello"
          "/[0-9a-z]+-deferred-cow"
        ];
        forbiddenPatterns = [
          "^${plain pkgs.hello.outPath}$"
          "^${plain pkgs.cowsay.outPath}$"
          "papirus"
          "\\.drv$"
        ];
      };

  # Documentation must not depend on the configured apps
  app-set-launchers-documentation =
    let
      docs = pkgs.nixosOptionsDoc {
        options.programs.deferredApps =
          (evalApps [ { apps = [ "does-not-exist" ]; } ]).options.programs.deferredApps;
      };
      entry = docs.optionsNix."programs.deferredApps.launchers";
    in
    mkCheck "app-set-launchers-documentation" (
      entry.readOnly
      && entry.default._type == "literalMD"
      && lib.isString (builtins.unsafeDiscardStringContext (builtins.toJSON docs.optionsNix))
    );

  # The expression from docs/options.md for Home Manager, which has no system.build
  app-set-all-packages-expression =
    let
      inherit
        ((evalApps [
          {
            packages = [ pkgs.hello ];
            apps = [ "tree" ];
            extraApps.cow = {
              package = pkgs.cowsay;
              createTerminalCommand = false;
            };
          }
        ]).config.programs.deferredApps
        )
        launchers
        ;
      withPackage = lib.filterAttrs (_: app: app.deferred.package != null) launchers;
      all = pkgs.linkFarm "my-deferred-apps" (
        lib.mapAttrs (_: app: lib.getBin app.deferred.package) withPackage
      );
    in
    pkgs.runCommand "check-app-set-all-packages-expression" { } ''
      [ "$(ls ${all} | tr '\n' ' ')" = "cow hello " ] || { ls ${all}; exit 1; }
      [ -x ${all}/hello/bin/hello ] && [ -x ${all}/cow/bin/cowsay ]
      touch $out
    '';

  # ===========================================================================
  # REMOVED OPTIONS
  # ===========================================================================

  # A rebuild stops and names what to do instead, whatever the value is
  app-set-removed-options =
    let
      removed = import ../lib/removed-options.nix { inherit lib; };
      hello.packages = [ pkgs.hello ];
      stops =
        name: advice: module: option: messagesOf:
        let
          messages = messagesOf (evalApps [ (hello // module) ]);
        in
        fails [ (hello // module) ]
        && lib.length messages == 1
        && lib.hasPrefix "The option `programs.deferredApps.${option}${name}` was removed. " (
          lib.head messages
        )
        && lib.hasInfix advice (lib.head messages);
      global =
        name: value: advice:
        stops name advice { ${name} = value; } "" (
          eval: removed.messages "programs.deferredApps." eval.options.programs.deferredApps
        );
      both =
        name: value: advice:
        global name value advice
        && stops name advice { extraApps.hello.${name} = value; } "extraApps.hello." (
          eval: eval.config.programs.deferredApps.extraApps.hello.removedOptionMessages
        );
    in
    mkCheck "app-set-removed-options" (
      !fails [ (hello // { extraApps.hello = { }; }) ]
      && global "preload" [ "hello" ] "deferred-apps fetch NAME"
      && both "notificationTitle" "Loading {app}" "showNotification"
      && both "notificationBody" "Loading {app}" "showNotification"
      && both "preDownloadCheck" "true" "confirmDownload"
      && both "offline" false "DEFERRED_APPS_OFFLINE=1"
      && both "openAfterDownloadThreshold" 10 "45 seconds"
    );
}
