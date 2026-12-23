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
  helpers,
}:

let
  inherit (helpers) evalHomeModule mkCheck mkClosureCheck;

  packagesOf =
    modules:
    (evalHomeModule {
      imports = map (deferredApps: { programs.deferredApps = deferredApps; }) (
        [ { enable = true; } ] ++ modules
      );
    }).config.home.packages;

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

  # ===========================================================================
  # NOTIFICATIONS
  # ===========================================================================

  app-set-notifications =
    let
      quiet = {
        showNotification = false;
        notificationTitle = "Global title";
        notificationBody = "Global body";
        apps = [ "hello" ];
      };
      script = scriptOf quiet;
      overridden = scriptOf (
        quiet
        // {
          extraApps.hello = {
            showNotification = true;
            notificationTitle = "Own title";
          };
        }
      );
    in
    mkCheck "app-set-notifications" (
      lib.hasInfix ''SHOW_NOTIFICATION="0"'' script
      && lib.hasInfix ''NOTIFICATION_TITLE="Global title"'' script
      && lib.hasInfix ''NOTIFICATION_BODY="Global body"'' script
      && lib.hasInfix ''SHOW_NOTIFICATION="1"'' overridden
      && lib.hasInfix ''NOTIFICATION_TITLE="Own title"'' overridden
      && lib.hasInfix ''NOTIFICATION_BODY="Global body"'' overridden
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
        offline = true;
        preDownloadCheck = "global-check";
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
        ''OFFLINE="0"''
        ''PRE_DOWNLOAD_CHECK=""''
        ''CONFIRM_DOWNLOAD="never"''
        ''MIN_FREE_SPACE_MB="0"''
        ''NOTIFICATION_DETAIL="full"''
      ]
      && has (scriptOf (apps // global // { extraApps.hello = { }; })) [
        ''OFFLINE="1"''
        ''PRE_DOWNLOAD_CHECK="global-check"''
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
                offline = false;
                preDownloadCheck = "";
                confirmDownload = "never";
                minFreeSpaceMb = 0;
                notificationDetail = "full";
              };
            }
          ))
          [
            ''OFFLINE="0"''
            ''PRE_DOWNLOAD_CHECK=""''
            ''CONFIRM_DOWNLOAD="never"''
            ''MIN_FREE_SPACE_MB="0"''
            ''NOTIFICATION_DETAIL="full"''
          ]
      && fails [ (apps // { confirmDownload = "always"; }) ]
      && fails [ (apps // { minFreeSpaceMb = -1; }) ]
    );

  # Only with keepDrv does a wrapper refer to the derivation of its package
  app-set-keepDrv =
    let
      keeps = module: builtins.hasContext (lib.head (wrappersOf [ module ])).wrapperScript.text;
      packages.packages = [ pkgs.hello ];
    in
    mkCheck "app-set-keepDrv" (
      !keeps packages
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
  # PRELOAD
  # ===========================================================================

  app-set-preload-errors = mkCheck "app-set-preload-errors" (
    # Not an app
    fails [ { preload = [ "hello" ]; } ]
    # Only known by name
    && fails [
      {
        apps = [ "hello" ];
        preload = [ "hello" ];
      }
    ]
  );

  # Only the preloaded package is in the closure of the profile
  app-set-preload-closure =
    mkClosureCheck "app-set-preload-closure"
      (pkgs.buildEnv {
        name = "preload-profile";
        paths = lib.filter (pkg: lib.hasPrefix "deferred-" pkg.name) (packagesOf [
          {
            packages = [
              pkgs.hello
              pkgs.cowsay
            ];
            preload = [ "hello" ];
          }
        ]);
      })
      {
        requiredPatterns = [ "^${pkgs.hello}$" ];
        forbiddenPatterns = [
          "^${builtins.unsafeDiscardStringContext pkgs.cowsay.outPath}$"
          "papirus"
          "\\.drv$"
        ];
      };
}
