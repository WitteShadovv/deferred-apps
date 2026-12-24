# Deferred Apps - Shared Module Factory
#
# This module factory generates NixOS or Home Manager modules from a single
# source of truth. Options are defined once; only the config implementation
# differs between targets.
#
# Usage:
#   # For NixOS:
#   import ./shared.nix { target = "nixos"; }
#
#   # For Home Manager:
#   import ./shared.nix { target = "home-manager"; }
#
# This pattern ensures:
#   - Options are defined exactly once (no drift between NixOS/HM)
#   - Adding new options requires editing only this file
#   - Target-specific behavior is explicit and localized
#   - Future targets (nix-darwin?) need only a new thin wrapper
#
{ target }:

assert builtins.elem target [
  "nixos"
  "home-manager"
];

{
  config,
  options,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.deferredApps;

  # Import the deferred apps library with icon theme configuration
  # Icon resolution happens at BUILD TIME (inside derivations) to:
  # 1. Avoid derivation references at evaluation time (CI/CD compatible)
  # 2. Produce absolute icon paths that work regardless of user's DE theme
  baseLib = import ../package.nix {
    inherit pkgs lib;
    iconThemePackage = cfg.iconTheme.package;
    iconThemeName = cfg.iconTheme.name;
    resolveIcons = cfg.iconTheme.resolve;
    inherit unfreeAdvice;
  };

  unfreeAdvice = ''
    Recommended: list it in `packages` (or `cliPackages`) and set nixpkgs.config.allowUnfree = true.
    To keep it by name, set programs.deferredApps.allowUnfree = true (uses --impure at every launch).'';

  # With flatnix's recipe mode, see ./flatnix.nix, launchers start apps in a sandbox
  deferredAppsLib = baseLib // {
    mkDeferredApp = args: cfg.flatnix.finishLauncher args (baseLib.mkDeferredApp args);
  };

  cli = pkgs.callPackage ../cli { };

  inherit (import ../lib/keep-for.nix { inherit pkgs lib; }) mkExpireScript;

  # ===========================================================================
  # Shared Options (identical for NixOS and Home Manager)
  # ===========================================================================

  # Types of the options that exist globally and for each app
  downloadTypes = {
    offline = lib.types.bool;
    preDownloadCheck = lib.types.str;
    confirmDownload = lib.types.enum [
      "never"
      "ask"
    ];
    minFreeSpaceMb = lib.types.ints.unsigned;
    notificationDetail = lib.types.enum [
      "full"
      "generic"
    ];
    keepDrv = lib.types.bool;
    keepFor = duration;
    updates = lib.types.enum [
      "wait"
      "background"
    ];
    updatesMaxAge = duration;
    openAfterDownload = lib.types.enum [
      "always"
      "ask"
    ];
    openAfterDownloadThreshold = lib.types.ints.unsigned;
  };

  # A number of days, or "12h", "60d", "8w"
  duration = lib.types.either lib.types.ints.positive (lib.types.strMatching baseLib.durationPattern);

  # The option of an app for a global setting
  mkOverride =
    name: note:
    lib.mkOption {
      type = lib.types.nullOr downloadTypes.${name};
      default = null;
      description = ''
        Override the global `${name}` setting for this specific app.

        If null (default), uses the global `${name}` option.${note}
      '';
    };

  # Submodule for extraApps configuration
  extraAppModule = lib.types.submodule (
    { options, ... }:
    {
      options = {
        package = lib.mkOption {
          type = lib.types.nullOr lib.types.package;
          default = null;
          example = lib.literalExpression "pkgs-unstable.spotify";
          description = ''
            Direct package derivation to use for this app.

            If null (default), the package comes from the list the app is in, or
            is looked up by attribute name.

            When provided, the package is used directly. This enables:
            - Using packages from custom nixpkgs instances (e.g., unstable)
            - Packages with overlays applied
            - Packages pinned to your flake.lock

            The package is NOT built at system build time. Only the store paths
            are captured, and the actual package is downloaded on first launch
            via binary cache or built locally.

            Note: When `package` is provided, `flakeRef` and `allowUnfree` are
            ignored since the package source is already determined.
          '';
        };

        exe = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Executable name (overrides auto-detection).";
        };

        desktopName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Display name in the launcher and in notifications (overrides auto-generation).";
        };

        description = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Application description (overrides auto-detection).";
        };

        icon = lib.mkOption {
          type = lib.types.nullOr (lib.types.either lib.types.str lib.types.path);
          default = null;
          example = lib.literalExpression "./my-icon.svg";
          description = ''
            Icon name in the icon theme, or path of an icon file.

            Defaults to the icon of the package's own desktop entry if it is
            known, or the package name. Files in the Nix store are copied into the
            wrapper, so their package does not become a dependency.
          '';
        };

        categories = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "Utility" ];
          example = [
            "AudioVideo"
            "Audio"
          ];
          description = ''
            Freedesktop.org desktop entry categories.

            Unless this is set, the categories of the package's own desktop entry
            are used if they are known.
          '';
        };

        categoriesAreSet = lib.mkOption {
          type = lib.types.bool;
          internal = true;
          readOnly = true;
          default = options.categories.highestPrio < (lib.mkOptionDefault null).priority;
          description = "Whether `categories` was set by the user.";
        };

        mimeTypes = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.str);
          default = null;
          example = [
            "video/mp4"
            "x-scheme-handler/magnet"
          ];
          description = ''
            File types and URL schemes this app can open.

            If null (default), those of the package's own desktop entry are used
            if they are known. Set to `[ ]` to never offer the app for a file.
          '';
        };

        keywords = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.str);
          default = null;
          example = [ "music" ];
          description = ''
            Extra words that find this app in the launcher.

            If null (default), those of the package's own desktop entry are used
            if they are known.
          '';
        };

        actions = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  name = lib.mkOption {
                    type = lib.types.str;
                    description = "Label in the menu.";
                  };
                  args = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                    example = [
                      "--private-window"
                      "%U"
                    ];
                    description = ''
                      Arguments for the app. Field codes such as `%U` keep their
                      meaning, write `%%` for a percent sign.
                    '';
                  };
                };
              }
            )
          );
          default = null;
          example = lib.literalExpression ''
            {
              new-window = {
                name = "New Window";
                args = [ "--new-window" ];
              };
            }
          '';
          description = ''
            Entries for the right-click menu of the launcher icon.

            If null (default), those of the package's own desktop entry are used
            if they are known.
          '';
        };

        startupWMClass = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Code";
          description = ''
            Window class of the app. Desktops use it to group windows with their
            launcher icon.

            If null (default), the one of the package's own desktop entry is used
            if it is known, or the executable name.
          '';
        };

        desktopId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "org.gnome.Calculator";
          description = ''
            Name of the `.desktop` file (defaults to the name of the app).

            Set this to the ID of the real app if the desktop does not recognise
            its windows. Pinned launchers and file associations refer to this ID.
          '';
        };

        createTerminalCommand = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Whether to create a terminal command for this application.

            When enabled (default), you can launch the app by typing its
            executable name in a terminal (e.g., "spotify").

            Disable this if you only want the application accessible via
            the desktop launcher/GUI, not from the command line.
          '';
        };

        allowUnfree = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Override the global `allowUnfree` setting for this specific app.

            If null (default), uses the global `allowUnfree` option.
            Set to `true` to allow this specific unfree package.
            Set to `false` to require this package to be free.

            Note: This is ignored when `package` is provided.
          '';
        };

        gcRoot = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Override the global `gcRoot` setting for this specific app.

            If null (default), uses the global `gcRoot` option.
          '';
        };

        flakeRef = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "github:user/repo";
          description = ''
            Flake reference for this specific app.

            Use this when the package comes from a different flake than
            the default. For example, packages from your own flake's
            overlay (like sandboxed apps) need to reference your flake
            instead of nixpkgs.

            If null (default), uses the global `flakeRef` option.

            Note: This is ignored when `package` is provided.
          '';
        };

        notificationTitle = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Loading {app}";
          description = ''
            Custom notification title.

            If null (default), uses the global `notificationTitle` option.

            Use `{app}` as a placeholder for the name of the app in the menu.
            Example: "Loading {app}" will show "Loading Obs Studio" for obs-studio.
          '';
        };

        notificationBody = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Please wait while {app} downloads...";
          description = ''
            Custom notification body text.

            If null (default), uses the global `notificationBody` option.

            Use `{app}` as a placeholder for the name of the app in the menu.
            Example: "Downloading {app}" will show "Downloading Obs Studio" for obs-studio.
          '';
        };

        showNotification = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Whether to show download notifications for this specific app.

            If null (default), uses the global `showNotification` option.
            Set to `false` to disable notifications entirely for this app.
            Set to `true` to force notifications even if globally disabled.
          '';
        };

        cliOnly = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Whether this is a CLI-only application (no desktop file or icons).

            If true, the deferred app will not create a desktop entry or icons,
            which is useful for terminal tools like ripgrep, fd, jq, etc.

            If null (default), this depends on the list the app is in: true for
            `cliPackages` and `cliApps`, false otherwise.
          '';
        };

        offline = mkOverride "offline" "";
        preDownloadCheck = mkOverride "preDownloadCheck" " Set to `\"\"` for no check.";
        confirmDownload = mkOverride "confirmDownload" "";
        minFreeSpaceMb = mkOverride "minFreeSpaceMb" "";
        notificationDetail = mkOverride "notificationDetail" "";
        keepDrv = mkOverride "keepDrv" "\n\nNote: This has no effect on apps that are configured by name only.";
        keepFor = mkOverride "keepFor" "\n\nThis or `gcRoot` for the same app wins over both global settings: `gcRoot = true` keeps the app forever, `gcRoot = false` does not protect it.";
        updates = mkOverride "updates" "\n\nNote: This has no effect on apps that are configured by name only.";
        updatesMaxAge = mkOverride "updatesMaxAge" "";
        openAfterDownload = mkOverride "openAfterDownload" "";
        openAfterDownloadThreshold = mkOverride "openAfterDownloadThreshold" "";
      };
    }
  );

  # ===========================================================================
  # Shared Package Building Logic
  # ===========================================================================

  firstNonNull = value: fallback: if value != null then value else fallback;

  # The entries of the four lists, with the option they come from
  listedApps =
    let
      byPname =
        source: cliOnly:
        map (pname: {
          inherit source cliOnly pname;
          name = pname;
          package = null;
        });
      byPackage =
        source: cliOnly:
        map (package: {
          inherit source cliOnly package;
          name = deferredAppsLib.getPnameFromPackage package;
          pname = null;
        });
    in
    byPname "apps" false cfg.apps
    ++ byPackage "packages" false cfg.packages
    ++ byPackage "cliPackages" true cfg.cliPackages
    ++ byPname "cliApps" true cfg.cliApps;

  # extraApps entries that configure an app of their own
  standaloneApps = map (name: {
    inherit name;
    source = "extraApps";
    cliOnly = false;
    pname = name;
    package = null;
  }) (lib.attrNames (removeAttrs cfg.extraApps (map (app: app.name) listedApps)));

  # The arguments of mkDeferredApp for an app: global settings, overlaid with
  # extraApps.<name> if there is one
  resolveApp =
    app:
    let
      opts = cfg.extraApps.${app.name} or null;
      # A setting that exists globally and for each app
      setting = name: if opts == null then cfg.${name} else firstNonNull opts.${name} cfg.${name};
      package = if opts == null then app.package else firstNonNull opts.package app.package;
      # gcRoot and keepFor are two answers to the same question, so an app that sets
      # one of them does not take the other from the global settings
      own = {
        gcRoot = if opts == null then null else opts.gcRoot;
        keepFor = if opts == null then null else opts.keepFor;
      };
    in
    assert lib.assertMsg (own.gcRoot == null || own.keepFor == null)
      "deferred-apps: extraApps.${app.name} sets both gcRoot and keepFor. Set only one: gcRoot = true keeps the app forever, keepFor until it was not used for that time.";
    {
      cliOnly = if opts == null then app.cliOnly else firstNonNull opts.cliOnly app.cliOnly;
      gcRoot = own.keepFor == null && setting "gcRoot";
      keepFor = if own.gcRoot != null then null else setting "keepFor";
      showNotification = setting "showNotification";
      notificationTitle = setting "notificationTitle";
      notificationBody = setting "notificationBody";
      offline = setting "offline";
      preDownloadCheck = setting "preDownloadCheck";
      confirmDownload = setting "confirmDownload";
      minFreeSpaceMb = setting "minFreeSpaceMb";
      notificationDetail = setting "notificationDetail";
      openAfterDownload = setting "openAfterDownload";
      openAfterDownloadThreshold = setting "openAfterDownloadThreshold";
    }
    // (
      if package != null then
        {
          inherit package;
          # Name the desktop file etc. after the key in extraApps, so the same
          # package can be used under several names (spotify-unstable)
          pnameOverride = app.name;
          keepDrv = setting "keepDrv";
          updates = setting "updates";
          updatesMaxAge = setting "updatesMaxAge";
        }
      else
        {
          inherit (app) pname;
          flakeRef = setting "flakeRef";
          allowUnfree = setting "allowUnfree";
        }
    )
    // lib.optionalAttrs (opts != null) {
      inherit (opts)
        exe
        desktopName
        description
        icon
        mimeTypes
        keywords
        actions
        startupWMClass
        desktopId
        createTerminalCommand
        ;
      # The option has a default for display only: the library knows better
      categories = if opts.categoriesAreSet then opts.categories else null;
    };

  # All apps with their final arguments. The same app can be listed several
  # times, for example by two modules: equal entries become one, entries that
  # differ stay and are reported as a collision.
  resolvedApps = lib.foldl' (
    acc: app:
    let
      args = resolveApp app;
    in
    if lib.any (other: other.args == args) (lib.filter (other: other.name == app.name) acc) then
      acc
    else
      acc
      ++ [
        {
          inherit (app) name source;
          inherit args;
        }
      ]
  ) [ ] (listedApps ++ standaloneApps);

  # Entries of extraApps that add an app of their own, although their name fits a
  # listed app: extraApps.pinta, but the pname of pkgs.pinta is "Pinta". With
  # `package` or `flakeRef` they are meant to be separate.
  misnamedApps = lib.concatMap (
    { name, ... }:
    let
      opts = cfg.extraApps.${name};
      fits =
        app:
        lib.elem (lib.toLower name) [
          (lib.toLower app.name)
          (deferredAppsLib.getAppNames (resolveApp app)).terminalCommand
        ];
      listed = lib.findFirst fits null listedApps;
      key = lib.strings.escapeNixIdentifier;
    in
    lib.optional (opts.package == null && opts.flakeRef == null && listed != null) {
      isFound = opts.exe != null || deferredAppsLib.getPackage name != null;
      text = ''
        extraApps.${key name} is not the name of a listed app, so it is an app of its own.
        '${listed.name}' from ${listed.source} looks like the same app. Did you mean extraApps.${key listed.name}?
        If you want both, set `package` or `flakeRef` in extraApps.${key name}.'';
    }
  ) standaloneApps;
  misnamedText = lib.concatMapStringsSep "\n" (app: app.text) misnamedApps;

  collision = deferredAppsLib.detectCollisions (
    map (app: app.args // { inherit (app) source; }) resolvedApps
  );

  # name -> arguments of mkDeferredApp
  finalApps =
    assert lib.assertMsg (lib.all (app: app.isFound) misnamedApps) "deferred-apps: ${misnamedText}";
    assert lib.assertMsg (collision == null) (
      lib.optionalString (misnamedApps != [ ]) "deferred-apps: ${misnamedText}\n\n" + collision
    );
    lib.listToAttrs (map (app: lib.nameValuePair app.name app.args) resolvedApps);

  # Entries of a linkFarm for what the launcher of an app needs from its package
  linksTo =
    directory: name: package:
    [
      {
        name = "${directory}/${name}";
        # The output that the wrapper runs
        path = lib.getBin package;
      }
    ]
    # flatnix's recipe mode needs every output that it wraps
    ++
      map
        (output: {
          name = "${directory}/${name}^${output}";
          path = package.${output};
        })
        (
          lib.filter (output: package.${output}.outPath != (lib.getBin package).outPath) (
            launchers.${name}.deferredFlatnixRecipe.appOutputs or [ ]
          )
        );

  # Packages of the apps in `preload`. The wrappers have no reference to their
  # packages, so this adds one: links in a package that is part of the profile.
  preloadLinks =
    name:
    let
      app =
        finalApps.${name}
          or (throw "deferred-apps: preload contains '${name}', but no app has that name. Configured apps: ${lib.concatStringsSep ", " (lib.attrNames finalApps)}");
    in
    # What `nix shell` resolves at runtime can differ from anything known here
    if app ? package then
      linksTo "share/deferred-apps/preload" name app.package
    else
      throw "deferred-apps: preload needs the exact package of '${name}', but it is configured by name only. Move it from 'apps' to 'packages', or set 'extraApps.${name}.package'.";

  preloadPackages = lib.optional (cfg.preload != [ ]) (
    pkgs.linkFarm "deferred-apps-preload" (lib.concatMap preloadLinks (lib.unique cfg.preload))
  );

  # CLI-only apps do not need an icon theme
  hasDesktopApps = lib.any (app: !app.cliOnly) (lib.attrValues finalApps);

  # name -> launcher
  launchers = lib.mapAttrs (_: deferredAppsLib.mkDeferredApp) finalApps;
  wrappers = lib.attrValues launchers;

  # The same for other parts of the configuration. lib.getExe needs a program in bin,
  # so a launcher without terminal command gets one here. The installed one does not.
  publicLaunchers = lib.mapAttrs (
    name: launcher:
    let
      program = "deferred-${name}";
    in
    if launcher.meta ? mainProgram then
      launcher
    else
      pkgs.runCommand launcher.name
        {
          inherit (launcher) pname version;
          meta = lib.getAttrs [ "description" "priority" ] launcher.meta // {
            mainProgram = program;
          };
          passthru = {
            inherit (launcher) deferred;
          }
          // lib.optionalAttrs (launcher ? deferredFlatnixRecipe) {
            inherit (launcher) deferredFlatnixRecipe;
          };
        }
        ''
          mkdir -p "$out/bin"
          ln -s ${launcher}/* "$out"
          ln -s ${launcher}/libexec/${lib.escapeShellArg program} "$out/bin/"
        ''
  ) launchers;

  # Every real package, for system.build.deferredApps. The system must not refer to it.
  allPackages =
    let
      byName = lib.attrNames (lib.filterAttrs (_: app: !(app ? package)) finalApps);
    in
    lib.warnIf (byName != [ ])
      "deferred-apps: system.build.deferredApps leaves out the apps that are configured by name only: ${lib.concatStringsSep ", " byName}"
      (
        pkgs.linkFarm "deferred-apps-packages" (
          lib.concatLists (
            lib.mapAttrsToList (name: app: linksTo "apps" name app.package) (removeAttrs finalApps byName)
          )
          ++ lib.mapAttrsToList (name: path: {
            name = "folders/${name}";
            inherit path;
          }) cfg.paths
        )
      );

  # All packages for the profile (shared between NixOS and HM)
  deferredPackages =
    wrappers
    ++ preloadPackages
    ++ lib.optional cfg.cli.enable cli
    ++ lib.optional (cfg.iconTheme.enable && hasDesktopApps) cfg.iconTheme.package
    ++ [
      pkgs.libnotify # Required for notifications
    ];

  # ===========================================================================
  # keepFor
  # ===========================================================================

  # Links that launchers with keepFor can make. The first has the name of the app.
  # More exist for an update that was downloaded in the background, and for the
  # outputs of apps by name. Never a link that belongs to another app.
  expiringLinks = lib.concatLists (
    lib.mapAttrsToList (
      name: app:
      map
        (link: {
          name = link;
          hours = baseLib.durationToHours "keepFor" app.keepFor;
        })
        (
          [
            name
            ".update-${name}"
          ]
          ++ lib.filter (link: !(finalApps ? ${link})) (map (n: "${name}-${toString n}") (lib.range 2 20))
        )
    ) (lib.filterAttrs (_: app: app.keepFor != null) finalApps)
  );

  # A user can have both modules, and the units of Home Manager would hide those of NixOS
  expireSuffix = if target == "home-manager" then "-home" else "";
  expireUnit = "deferred-apps-keep-for${expireSuffix}";
  expireScript = mkExpireScript {
    record = "keep-for${expireSuffix}";
    links = expiringLinks;
    dataHome =
      if target == "home-manager" && options ? xdg.dataHome && config.xdg.enable then
        config.xdg.dataHome
      else
        null;
  };
  expireDescription = "Remove the protection of deferred apps that were not used for a while";
  # Like systemd-tmpfiles-clean.timer
  expireTimes = {
    OnStartupSec = "5min";
    OnUnitActiveSec = "1d";
  };

  # ===========================================================================
  # Warnings
  # ===========================================================================

  # Apps with updates = "background" that can never use it, or only in a terminal
  backgroundApps =
    test:
    lib.attrNames (
      lib.filterAttrs (_: app: (app.updates or "wait") == "background" && test app) finalApps
    );
  silentApps = backgroundApps (app: !app.showNotification);
  askingApps = backgroundApps (app: app.confirmDownload == "ask");
  updateWarnings =
    lib.optional (silentApps != [ ]) ''
      programs.deferredApps: updates = "background" needs notifications, but they are off for: ${lib.concatStringsSep ", " silentApps}
      An old version only starts if the user can be told about it. So outside of a
      terminal these apps wait for the download of an update, as with updates = "wait".
      Set showNotification = true, or updates = "wait".''
    ++ lib.optional (askingApps != [ ]) ''
      programs.deferredApps: updates = "background" has no effect together with confirmDownload = "ask": ${lib.concatStringsSep ", " askingApps}
      These apps ask first and then wait for the download, as with updates = "wait".'';

  # Apps that are deferred and also installed normally: the real one wins
  installedTwice =
    let
      program =
        package:
        let
          name = baseLib.getMainProgramFromPackage package;
        in
        # Nothing else needs this value of an installed package, so it can be anything
        if lib.isString name then lib.toLower (builtins.unsafeDiscardStringContext name) else "";
      isLauncher =
        package:
        package ? deferred
        || package.flatnixWrapped or false && package.unwrapped ? deferred
        # Repackaged by the user, for example with symlinkJoin
        || lib.hasPrefix "deferred-" package.name;
      # Not something like pkgs.git.doc
      hasProgram =
        package:
        !(package.outputSpecified or false)
        || lib.elem package.outputName [
          "out"
          "bin"
        ];
      installed = builtins.groupBy program (
        lib.filter (package: hasProgram package && !isLauncher package) (
          import ../lib/installed-packages.nix { inherit lib target config; }
        )
      );
      # Variants of an app, such as one with plugins, often have another name.
      # Another app can have a program of the same name, but not the same version.
      # Without a version it is probably a script of the user that starts the app.
      isSame =
        package: other:
        !lib.elem (lib.getVersion other) [
          null
          ""
        ]
        && (lib.getName other == lib.getName package || lib.getVersion other == lib.getVersion package);
      check =
        name: app:
        let
          package = app.package or (baseLib.getPackage app.pname);
          # A second one on purpose: with a name of its own, from another flake, or
          # without the command that the installed one has
          isSeparate =
            app ? package && name != baseLib.getPnameFromPackage package
            || (cfg.extraApps.${name}.flakeRef or null) != null
            || !(app.createTerminalCommand or true);
          inherit (baseLib.getAppNames app) terminalCommand;
          found = lib.findFirst (isSame package) null (installed.${terminalCommand} or [ ]);
        in
        lib.optional (
          package != null && !isSeparate && !lib.elem name cfg.preload && found != null
        ) "  - ${name} (${found.name})";
    in
    lib.concatLists (lib.mapAttrsToList check finalApps);
  installedTwiceWarnings = lib.optional (installedTwice != [ ]) ''
    programs.deferredApps: these apps are also installed normally, so deferring them saves nothing:
    ${lib.concatStringsSep "\n" installedTwice}
    Remove them from one of the two. An option such as programs.firefox.enable installs
    an app as well.'';

  misnamedWarnings = lib.optional (misnamedApps != [ ]) "programs.deferredApps: ${misnamedText}";

in
{
  # ===========================================================================
  # Options (shared between NixOS and Home Manager)
  # ===========================================================================

  imports = [ (import ./flatnix.nix { inherit target; }) ];

  options.programs.deferredApps = {
    enable = lib.mkEnableOption "deferred applications that download on first launch";

    apps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "spotify"
        "obs-studio"
        "discord"
        "blender"
        "python313Packages.numpy"
      ];
      description = ''
        List of nixpkgs package names to create deferred launchers for.

        These applications appear in your desktop launcher immediately,
        but only download when you first click them.

        Supports nested packages with dot notation:
        - `python313Packages.numpy`
        - `haskellPackages.pandoc`
        - `nodePackages.typescript`

        Executable names are automatically detected from package metadata.
        For example, "obs-studio" correctly launches "obs", and "discord"
        correctly launches "Discord" (with capital D).

        Note: For unfree packages (spotify, discord, etc.), you must set
        `allowUnfree = true`.
      '';
    };

    flakeRef = lib.mkOption {
      type = lib.types.str;
      default = "nixpkgs";
      example = "github:NixOS/nixpkgs/nixos-unstable";
      description = ''
        Flake reference used when downloading packages at runtime.

        The default "nixpkgs" uses the registry's nixpkgs (usually the
        system flake's nixpkgs). Pin to a specific revision for reproducibility:

        ```nix
        flakeRef = "github:NixOS/nixpkgs/nixos-26.11";
        ```
      '';
    };

    allowUnfree = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Allow unfree packages (spotify, discord, steam, etc.).

        > **Security Warning**: Enabling this uses `--impure` mode for unfree
        > packages, which allows environment variables to affect the build.
        > This is required because `NIXPKGS_ALLOW_UNFREE=1` must be set at
        > evaluation time.
        >
        > Free packages always use pure mode regardless of this setting.

        If you only use free packages, leave this disabled for better security.
      '';
    };

    gcRoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Create GC roots for downloaded packages.

        When enabled, packages downloaded by deferred apps are protected
        from garbage collection. This prevents re-downloads after
        `nix-collect-garbage`, but requires manual cleanup.

        GC roots are stored in `~/.local/share/deferred-apps/gcroots/`.
        To clean up: `rm -rf ~/.local/share/deferred-apps/gcroots/`

        To keep apps only as long as you use them, set `keepFor` instead.
      '';
    };

    keepFor = lib.mkOption {
      type = lib.types.nullOr downloadTypes.keepFor;
      default = null;
      example = "60d";
      description = ''
        EXPERIMENTAL: protect downloaded packages from garbage collection until the
        app was not started for this long. A number of days, or a duration in hours,
        days or weeks such as `"12h"`, `"60d"` or `"8w"`.

        This uses the same GC roots as `gcRoot`, so set only one of the two. Every
        launch renews the date of the root, and nothing else is recorded. A systemd
        user timer removes roots that are older. The packages stay until the next
        garbage collection.
      '';
    };

    updates = lib.mkOption {
      type = downloadTypes.updates;
      default = "wait";
      example = "background";
      description = ''
        EXPERIMENTAL: what to do when an app was updated and the new version is not
        downloaded yet.

        `"wait"` downloads it before the app starts. `"background"` starts the version
        that ran last, if it is still there, and downloads the new one behind it. A
        notification says so at every such launch, and when the new version is ready.
        If it cannot be sent, the launch waits. "Do not disturb" hides it.

        Leave this on `"wait"` for browsers and mail programs: an old version can
        have known security holes. After a garbage collection, the old version is
        only there if `keepFor` or `gcRoot` protects it.

        This has no effect on apps that are configured by name only.
      '';
    };

    updatesMaxAge = lib.mkOption {
      type = downloadTypes.updatesMaxAge;
      default = 7;
      example = "12h";
      description = ''
        With `updates = "background"`: how long an old version may start instead of an
        update that could not be downloaded, as a number of days or a duration such as
        `"12h"`. The time counts from the first launch after the update. After that,
        the launch waits for the download.
      '';
    };

    openAfterDownload = lib.mkOption {
      type = downloadTypes.openAfterDownload;
      default = "always";
      example = "ask";
      description = ''
        EXPERIMENTAL: what to do after a long download. `"always"` opens the app.
        With `"ask"`, a notification with an Open button says that the app is ready,
        so that no window takes the keyboard while you do something else. If you close
        the notification, or after 30 minutes, the app does not start.

        The app still opens by itself after a download of up to
        `openAfterDownloadThreshold` seconds, if it was started in a terminal, and if
        the desktop has no buttons in notifications. This has no effect on CLI-only
        apps.
      '';
    };

    openAfterDownloadThreshold = lib.mkOption {
      type = downloadTypes.openAfterDownloadThreshold;
      default = 45;
      description = ''
        With `openAfterDownload = "ask"`: ask if more than this many seconds have
        passed since the app was started, or since the question of `confirmDownload`.
      '';
    };

    showNotification = lib.mkOption {
      type = lib.types.bool;
      default = true;
      example = false;
      description = ''
        Whether to show a notification when an app is downloaded or fails to
        start. Can be overridden with `extraApps.<name>.showNotification`.
      '';
    };

    notificationTitle = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Loading {app}";
      description = ''
        Title of the download notification for all apps. `{app}` stands for the
        name of the app in the menu. If null (default), a built-in text is used.
      '';
    };

    notificationBody = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Please wait while {app} downloads...";
      description = ''
        Text of the download notification for all apps. `{app}` stands for the
        name of the app in the menu. If null (default), a built-in text is used.
      '';
    };

    notificationDetail = lib.mkOption {
      type = downloadTypes.notificationDetail;
      default = "full";
      description = ''
        What notifications and download dialogs show: `"full"`, or `"generic"` to
        leave out the name and icon of the app, for example because others can see
        the screen.

        This is only about the screen. Logs, the Nix store and network traffic
        still show which app was started.
      '';
    };

    offline = lib.mkOption {
      type = downloadTypes.offline;
      default = false;
      description = ''
        Never download on launch, only start apps that are there already.

        To do the same for a single launch or session, set the environment
        variable `DEFERRED_APPS_OFFLINE=1`.
      '';
    };

    preDownloadCheck = lib.mkOption {
      type = lib.types.nullOr downloadTypes.preDownloadCheck;
      default = null;
      example = lib.literalExpression ''
        # Not over a connection that is paid by volume
        "! ''${pkgs.networkmanager}/bin/nmcli -t -f GENERAL.METERED device show | grep -q yes"
      '';
      description = ''
        Shell command that decides if an app may be downloaded. The launch stops
        if it fails. It does not run for apps that are there already.

        It runs with `/bin/sh` as the user who starts the app, and gets
        `DEFERRED_APP_NAME` and, if it is known, the store path in
        `DEFERRED_APP_PATH`. Packages it refers to become dependencies of the
        launchers.
      '';
    };

    confirmDownload = lib.mkOption {
      type = downloadTypes.confirmDownload;
      default = "never";
      description = ''
        Set to `"ask"` to be asked before each download, with its size.

        The question appears in the terminal, or in a dialog if the app was
        started from the desktop. Dialogs need `zenity` or `kdialog`, which you
        have to install yourself; without them the app is not downloaded.
      '';
    };

    minFreeSpaceMb = lib.mkOption {
      type = downloadTypes.minFreeSpaceMb;
      default = 0;
      example = 2048;
      description = ''
        Do not download an app if less than this many MiB would be free in the Nix
        store afterwards. 0 (default) turns this off.

        The size comes from the binary caches. How much a build needs is not
        known, so for apps that have to be built only the space that is free
        before the build counts.
      '';
    };

    keepDrv = lib.mkOption {
      type = downloadTypes.keepDrv;
      default = false;
      description = ''
        Keep what is needed to build the packages of `packages`, `cliPackages` and
        `extraApps.<name>.package`, but not the packages themselves.

        Packages that are in no binary cache, such as Spotify, Discord and other
        unfree ones, are built on first launch. That needs their `.drv` files,
        which the garbage collector removes. Without them, such an app can only be
        started again after the next rebuild of your configuration.

        This is off because of its size: 12 to 19 MiB for one app and about 20 MiB
        for several, in thousands of small files that become part of every system
        generation. To pay this only where it helps, set
        `extraApps.<name>.keepDrv`. Apps that are configured by name do not need
        it: they are evaluated on each launch.
      '';
    };

    cli.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to install the `deferred-apps` command. It shows which apps are
        downloaded, downloads them ahead of time and helps to free space again.
      '';
    };

    preload = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "firefox" ];
      description = ''
        Names of apps to download together with the system instead of on first
        launch, for example because they have to work offline.

        The packages of these apps become part of the system closure, everything
        else about the apps stays the same. This needs the exact package, so it
        works for apps from `packages`, `cliPackages` and
        `extraApps.<name>.package`, but not for apps that are only configured by
        name.
      '';
    };

    launchers = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.package;
      readOnly = true;
      default = publicLaunchers;
      defaultText = lib.literalMD "the launchers of all configured apps";
      description = ''
        The launcher of each app, by the name of the app, for use in other parts of
        the configuration. `lib.getExe` gives the program to start, and
        `deferred.desktopId` the name of the desktop file.

        Unlike `''${pkgs.blender}`, a launcher does not make the real package part of
        your system. The launchers also exist if `enable` is false.
      '';
    };

    iconTheme = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        example = true;
        description = ''
          Whether to also install the icon theme into the profile.

          Deferred apps do not need this: their icons are copied from the theme
          into the launchers when those are built. Enable it if you want to use
          the theme for the rest of your desktop. Papirus adds about 1 GB to the
          closure, and the theme still has to be selected in ${
            if target == "home-manager" then
              "`gtk.iconTheme` or your desktop's settings"
            else
              "your desktop's settings"
          }.
        '';
      };

      resolve = lib.mkOption {
        type = lib.types.bool;
        default = true;
        example = false;
        description = ''
          Whether to copy the icons of deferred apps from the icon theme into the
          launchers.

          If false, launchers only name their icon. They do not need the icon theme
          to be built, but icons that the theme of your desktop does not have are
          missing. An `extraApps.<name>.icon` that is a file is still used.
        '';
      };

      package = lib.mkPackageOption pkgs "papirus-icon-theme" {
        extraDescription = ''
          Must be a freedesktop.org-compliant icon theme that includes
          application icons in share/icons/*/apps/.
        '';
      };

      name = lib.mkOption {
        type = lib.types.str;
        default = "Papirus-Dark";
        example = "Papirus";
        description = ''
          The icon theme to take the icons of deferred apps from.

          This should match a directory name in the icon theme package.
          Common values for Papirus: "Papirus", "Papirus-Dark", "Papirus-Light".
        '';
      };
    };

    packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression ''
        [
          pkgs-unstable.spotify
          myOverlay.discord
          inputs.some-flake.packages.''${system}.custom-app
        ]
      '';
      description = ''
        List of package derivations to create deferred launchers for.

        Unlike `apps` (which takes package names and uses `nix build` at runtime),
        `packages` takes actual package derivations directly. This enables:

        - **Custom nixpkgs instances**: Use packages from nixpkgs-unstable or
          other nixpkgs variants with your overlays applied.
        - **Flake.lock pinning**: Packages are pinned to the exact versions in
          your flake.lock, ensuring reproducibility.
        - **Overlays**: Your custom overlays are respected since you're passing
          the actual package.

        At system build time, only store paths are captured - the package
        outputs are NOT built. On first launch, `nix-store -r` fetches
        the package from binary caches (or builds it if not available).

        Note: `allowUnfree` is not needed for packages passed here, as the
        license check happens when you reference the package in your flake.
      '';
    };

    cliPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      example = lib.literalExpression ''
        [
          pkgs.ripgrep
          pkgs.fd
          pkgs.jq
        ]
      '';
      description = ''
        List of CLI tools to create deferred launchers for.

        CLI-only apps do NOT create desktop files or icons, which is useful
        for terminal tools like ripgrep, fd, jq, etc. This reduces build time
        and closure size by skipping icon resolution.

        These are functionally equivalent to using `packages` with `cliOnly = true`,
        but this option provides a more convenient interface for CLI tools.
      '';
    };

    cliApps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "hello"
        "cowsay"
        "tree"
      ];
      description = ''
        List of CLI tool names to create deferred launchers for.

        CLI-only apps do NOT create desktop files or icons, which is useful
        for terminal tools like ripgrep, fd, jq, etc. This reduces build time
        and closure size by skipping icon resolution.

        These are functionally equivalent to using `apps` with `cliOnly = true`,
        but this option provides a more convenient interface for CLI tools.

        Supports nested packages with dot notation:
        - `haskellPackages.pandoc`
        - `nodePackages.typescript`

        Note: For unfree CLI tools, you must set `allowUnfree = true`.
      '';
    };

    extraApps = lib.mkOption {
      type = lib.types.attrsOf extraAppModule;
      default = { };
      example = lib.literalExpression ''
        {
          # Package with non-standard executable
          my-custom-app = {
            exe = "custom-binary";
            desktopName = "My Custom App";
            description = "A custom application";
            categories = [ "Development" ];
          };

          # Override auto-detected values
          some-package = {
            icon = "custom-icon-name";
          };

          # GUI-only app (no terminal command)
          spotify = {
            createTerminalCommand = false;
          };

          # Package from a custom flake (e.g., sandboxed apps from your config)
          spotify-sandboxed = {
            flakeRef = "/path/to/your/flake";
            exe = "spotify"; # Not known for packages outside of nixpkgs
          };

          # Direct package reference with custom options
          spotify-unstable = {
            package = pkgs-unstable.spotify;
            createTerminalCommand = false;
          };
        }
      '';
      description = ''
        Additional deferred apps with manual configuration.

        Use this for:
        - Packages not in nixpkgs (use `flakeRef` to specify the source)
        - Overriding auto-detected executable names
        - Custom icons or categories
        - Direct package references with custom options (use `package`)

        If an app is also in `apps`, `packages`, `cliApps` or `cliPackages`, the
        entry here changes only what it sets and the rest comes from the list.
        Apps in `packages` and `cliPackages` go by their `pname`.

        When `package` is provided, `flakeRef` and `allowUnfree` are ignored.
      '';
    };
  };

  # ===========================================================================
  # Config (target-specific implementation)
  # ===========================================================================

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.deferredApps.flatnix.launchers = lib.mapAttrsToList (name: app: {
          inherit name;
          cli = app.cliOnly;
        }) finalApps;
      }
      # The tests evaluate the Home Manager module without all of Home Manager
      (lib.optionalAttrs (options ? warnings) {
        warnings = misnamedWarnings ++ installedTwiceWarnings ++ updateWarnings;
      })
      (
        if target == "nixos" then
          # -------------------------------------------------------------------------
          # NixOS Configuration
          # -------------------------------------------------------------------------
          {
            # Only evaluated by those who build it
            system.build.deferredApps = allPackages;

            environment = {
              systemPackages = deferredPackages;

              # Link desktop entries, icons and manifests into the system profile
              pathsToLink = [
                "/share/applications"
                "/share/icons"
                "/share/deferred-apps"
              ];
            };

            systemd.user = lib.mkIf (expiringLinks != [ ]) {
              services.${expireUnit} = {
                description = expireDescription;
                serviceConfig = {
                  Type = "oneshot";
                  ExecStart = expireScript;
                };
              };
              timers.${expireUnit} = {
                description = expireDescription;
                wantedBy = [ "timers.target" ];
                timerConfig = expireTimes;
              };
            };
          }
        else
          # -------------------------------------------------------------------------
          # Home Manager Configuration
          # -------------------------------------------------------------------------
          {
            # Home Manager links everything in home.packages into the profile, so
            # no equivalent of pathsToLink is needed.
            home.packages = deferredPackages;
          }
          # Except with home-manager.useUserPackages: NixOS builds the profile, and
          # links only what its own pathsToLink names. A Home Manager module cannot
          # change that, so put the manifests where the deferred-apps command finds
          # them, too.
          // lib.optionalAttrs (options ? xdg.dataFile && options ? submoduleSupport.externalPackageInstall) {
            xdg.dataFile = lib.mkIf config.submoduleSupport.externalPackageInstall {
              "deferred-apps/apps.d".source = "${
                pkgs.buildEnv {
                  name = "deferred-apps-manifests";
                  paths = wrappers;
                  pathsToLink = [ "/share/deferred-apps/apps.d" ];
                }
              }/share/deferred-apps/apps.d";
            };
          }
          // lib.optionalAttrs (options ? systemd.user.timers) {
            systemd.user = lib.mkIf (expiringLinks != [ ]) {
              services.${expireUnit} = {
                Unit.Description = expireDescription;
                Service = {
                  Type = "oneshot";
                  ExecStart = "${expireScript}";
                };
              };
              timers.${expireUnit} = {
                Unit.Description = expireDescription;
                Timer = expireTimes;
                Install.WantedBy = [ "timers.target" ];
              };
            };
          }
      )
    ]
  );
}
