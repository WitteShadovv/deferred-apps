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
  # The command with the app search, and the files for the desktops
  search = pkgs.callPackage ../search {
    flatnix = cfg.flatnix.command;
    flakeRegistry = cfg.flatnix.registry;
  };

  inherit (import ../lib/keep-for.nix { inherit pkgs lib; }) mkExpireScript;

  removedOptions = import ../lib/removed-options.nix { inherit lib; };
  removedOptionMessages =
    removedOptions.messages "programs.deferredApps." options.programs.deferredApps
    ++ lib.concatMap (app: app.removedOptionMessages) (lib.attrValues cfg.extraApps);

  # ===========================================================================
  # Shared Options (identical for NixOS and Home Manager)
  # ===========================================================================

  # Types of the options that exist globally and for each app
  downloadTypes = {
    confirmDownload = lib.types.enum [
      "never"
      "ask"
      "metered"
    ];
    minFreeSpaceMb = lib.types.ints.unsigned;
    notificationDetail = lib.types.enum [
      "full"
      "generic"
    ];
    keepDrv = lib.types.either lib.types.bool (lib.types.enum [ "unfree" ]);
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
        Overrides the global `${name}` option for this app. `null` uses the global option.${note}
      '';
    };

  # Submodule for extraApps configuration
  extraAppModule = lib.types.submodule (
    { name, options, ... }:
    {
      options = {
        package = lib.mkOption {
          type = lib.types.nullOr lib.types.package;
          default = null;
          example = lib.literalExpression "pkgs-unstable.spotify";
          description = ''
            Package to defer.

            If null, it comes from the list the app is in, or the name is looked up
            as in `apps`. `flakeRef` and `allowUnfree` are ignored if this is set.
          '';
        };

        exe = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Program to start from the `bin` directory of the package. Detected if null.
          '';
        };

        desktopName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Name in the menu and in notifications. Detected from the package if null.";
        };

        description = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Description in the menu. Detected from the package if null.";
        };

        icon = lib.mkOption {
          type = lib.types.nullOr (lib.types.either lib.types.str lib.types.path);
          default = null;
          example = lib.literalExpression "./my-icon.svg";
          description = ''
            Icon name in the icon theme, or path of an image file.

            If null, the icon name comes from the package. Files in the Nix store
            are copied into the launcher.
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
            Menu categories from the freedesktop.org specification.

            If this is not set, the categories of the package are used when they are
            known.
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

            If null, those of the package are used when they are known. Set `[ ]` to
            never offer the app for a file.
          '';
        };

        keywords = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.str);
          default = null;
          example = [ "music" ];
          description = ''
            Search words for the menu.

            If null, those of the package are used when they are known.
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
                      Arguments for the app. Field codes such as `%U` keep their meaning.
                      Write `%%` for a percent sign.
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
            Entries of the right-click menu.

            If null, those of the package are used when they are known.
          '';
        };

        startupWMClass = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Code";
          description = ''
            Window class of the app. Desktops use it to match windows with their
            menu entry.

            If null, it comes from the package if it is known there. Otherwise it is
            the name of the program.
          '';
        };

        desktopId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "org.gnome.Calculator";
          description = ''
            Name of the `.desktop` file. Defaults to the name of the app.

            Set this to the ID of the real app if your desktop does not recognise
            its windows.
          '';
        };

        createTerminalCommand = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to create a terminal command for this app.";
        };

        allowUnfree = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Overrides the global `allowUnfree` option for this app. `null` uses the global option.
            Ignored if `package` is set.
          '';
        };

        gcRoot = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Overrides the global `gcRoot` option for this app. `null` uses the global option.
          '';
        };

        flakeRef = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "github:user/repo";
          description = ''
            Overrides the global `flakeRef` option for this app. `null` uses the global option.
            Ignored if `package` is set.

            For packages outside of nixpkgs you may also have to set `exe`.
          '';
        };

        showNotification = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Overrides the global `showNotification` option for this app. `null` uses the global option.
          '';
        };

        cliOnly = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = ''
            Whether to leave out the menu entry and the icon.

            If null, this is true for apps in `cliPackages` and `cliApps` and false
            for all others.
          '';
        };

        confirmDownload = mkOverride "confirmDownload" "";
        minFreeSpaceMb = mkOverride "minFreeSpaceMb" "";
        notificationDetail = mkOverride "notificationDetail" "";
        keepDrv = mkOverride "keepDrv" "\n\nThis has no effect on apps that are configured by name only.";
        keepFor = mkOverride "keepFor" "\n\nAn app that sets this or `gcRoot` ignores both global options.";
        updates = mkOverride "updates" "\n\nThis has no effect on apps that are configured by name only.";
        updatesMaxAge = mkOverride "updatesMaxAge" "";
        openAfterDownload = mkOverride "openAfterDownload" "";

        removedOptionMessages = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          internal = true;
          readOnly = true;
          default = removedOptions.messages "programs.deferredApps.extraApps.${name}." options;
          description = "What to do instead of removed options that are set.";
        };
      }
      // removedOptions.perAppOptions;
    }
  );

  # ===========================================================================
  # Shared Package Building Logic
  # ===========================================================================

  # NixOS only, see ./keep-compressed.nix
  isKeptCompressed = name: lib.elem name (cfg.keepCompressed or [ ]);
  # The read-only view of the archives
  archiveDir = "/run/deferred-apps-compressed";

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
      confirmDownload = setting "confirmDownload";
      minFreeSpaceMb = setting "minFreeSpaceMb";
      notificationDetail = setting "notificationDetail";
      openAfterDownload = setting "openAfterDownload";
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
        // lib.optionalAttrs (isKeptCompressed app.name) { inherit archiveDir; }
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
    assert lib.assertMsg (
      removedOptionMessages == [ ]
    ) "deferred-apps: ${lib.concatStringsSep "\n" removedOptionMessages}";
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
            lib.optionals (
              launchers.${name} ? deferredFlatnixRecipe
            ) launchers.${name}.deferredFlatnixRecipe.appOutputs
          )
        );

  # What the service in ./keep-compressed.nix needs to know
  compressedCopies = {
    dir = archiveDir;
    apps = map (
      name:
      let
        app =
          finalApps.${name}
            or (throw "deferred-apps: keepCompressed contains '${name}', but no app has that name. Configured apps: ${lib.concatStringsSep ", " (lib.attrNames finalApps)}");
      in
      if !(app ? package) then
        throw "deferred-apps: keepCompressed needs the exact package of '${name}', but it is configured by name only. Move it from 'apps' to 'packages', or set 'extraApps.${name}.package'."
      else if launchers.${name} ? deferredFlatnixRecipe then
        throw "deferred-apps: keepCompressed does not work with flatnix's recipe mode yet. Remove '${name}' from keepCompressed."
      else
        {
          inherit name;
          inherit (app) minFreeSpaceMb;
          # Without its context, the path does not pull in the app
          path = builtins.unsafeDiscardStringContext (lib.getBin app.package).outPath;
        }
    ) (lib.unique cfg.keepCompressed);
  };

  # CLI-only apps do not need an icon theme
  hasDesktopApps = lib.any (app: !app.cliOnly) (lib.attrValues finalApps);

  # name -> launcher
  launchers = lib.mapAttrs (
    _: app:
    deferredAppsLib.mkDeferredApp (
      app
      // lib.optionalAttrs (app ? package) {
        # If the module is off, nothing else keeps it
        recipeInLauncher = !(cfg.enable && cfg.keepsRecipes);
      }
    )
  ) finalApps;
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

  # The launchers under "Open with". They would start an app outside of flatnix.
  hasFlatnix = options ? security && options.security ? flatnix && config.security.flatnix.enable;
  launchersWithFiles = lib.optionals (!hasFlatnix) (lib.filter (l: l ? filesItem) wrappers);
  opensUnknownFiles = cfg.search.enable && cfg.search.openUnknownFiles;
  opensFiles = launchersWithFiles != [ ];
  mkOpenWith = import ../lib/open-with.nix { inherit pkgs lib; };
  # In the order that desktops read them. The search starts its apps in the sandbox of
  # flatnix itself.
  openWith = mkOpenWith "deferred-apps-open" launchersWithFiles;
  openUnknown = mkOpenWith "deferred-apps-open-unknown" [ search ];
  # Usage: <script> <directories>, for Home Manager. NixOS names the directory for unknown
  # files once for each profile. Only the last profile, the system, has it.
  addOpenDirectories = pkgs.writeShellScript "deferred-apps-data-dirs" (
    ''
      dirs="$1"
    ''
    + lib.optionalString opensFiles ''
      before="''${dirs%/share/deferred-apps-open-unknown*}"
      [ "$before" = "$dirs" ] || before="''${before%:*}"
      dirs="$before:${config.xdg.dataHome}/deferred-apps/open-with''${dirs#"$before"}"
    ''
    + lib.optionalString opensUnknownFiles ''
      dirs="$dirs:${config.xdg.dataHome}/deferred-apps/open-unknown"
    ''
    + ''
      printf '%s\n' "$dirs"
    ''
  );
  openDirectories =
    lib.optional opensFiles "/share/deferred-apps-open"
    ++ lib.optional opensUnknownFiles "/share/deferred-apps-open-unknown";

  # All packages for the profile (shared between NixOS and HM)
  deferredPackages =
    wrappers
    ++ lib.optional cfg.search.enable search
    ++ lib.optional (cfg.cli.enable && !cfg.search.enable) cli
    ++ lib.optional (cfg.iconTheme.enable && hasDesktopApps) cfg.iconTheme.package
    ++ [
      # Required for notifications. Another notify-send of the user wins. Home Manager
      # would fail with two of the same priority. Launchers have 10.
      (lib.setPrio 9 pkgs.libnotify)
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
          app = name;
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
          package = app.package or (baseLib.findPackage app.pname);
          # A second one on purpose: with a name of its own, from another flake, or
          # without the command that the installed one has
          isSeparate =
            app ? package && name != baseLib.getPnameFromPackage package
            || (cfg.extraApps.${name}.flakeRef or null) != null
            || !(app.createTerminalCommand or true);
          inherit (baseLib.getAppNames app) terminalCommand;
          found = lib.findFirst (isSame package) null (installed.${terminalCommand} or [ ]);
        in
        lib.optional (package != null && !isSeparate && found != null) "  - ${name} (${found.name})";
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

  imports = [
    (import ./flatnix.nix { inherit target; })
    (import ./keep-recipes.nix { inherit target; })
  ];

  options.programs.deferredApps = removedOptions.options // {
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
        Names of nixpkgs packages to defer. They are looked up in `flakeRef` at
        every launch.

        Nested names such as `python313Packages.numpy` work too. Unfree packages
        need `allowUnfree = true`. Use `packages` if you can.
      '';
    };

    flakeRef = lib.mkOption {
      type = lib.types.str;
      default = "nixpkgs";
      example = "github:NixOS/nixpkgs/nixos-unstable";
      description = ''
        Flake that the packages in `apps` and `cliApps` come from.

        The default comes from the flake registry. On NixOS with flakes that is
        usually the nixpkgs of your system. Use a commit to always get the same
        version.
      '';
    };

    allowUnfree = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Allow unfree packages in `apps` and `cliApps`.

        Unfree packages are then evaluated with `--impure`, so environment
        variables can affect them. Free packages are not affected.
      '';
    };

    gcRoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Protect downloaded apps from garbage collection.

        The links that protect them are in
        `~/.local/share/deferred-apps/gcroots/`. They stay until you delete them.
        Use `keepFor` to keep apps only as long as you use them.
      '';
    };

    keepFor = lib.mkOption {
      type = lib.types.nullOr downloadTypes.keepFor;
      default = null;
      example = "60d";
      description = ''
        Protect downloaded apps from garbage collection until you have not
        started them for this long. Takes a number of days or a string such as
        `"12h"`, `"60d"` or `"8w"`.

        Set either this or `gcRoot = true`. A systemd user timer ends the
        protection. The next garbage collection then removes the app.
      '';
    };

    updates = lib.mkOption {
      type = downloadTypes.updates;
      default = "wait";
      example = "background";
      description = ''
        What to do if an update of an app is not downloaded yet.

        `"wait"` downloads it before the app starts. `"background"` starts the
        version you used last and downloads the new one in the meantime. A
        notification tells you when an old version starts.

        Leave browsers and mail programs on `"wait"`, because updates often close
        security holes. Garbage collection removes the old version unless
        `keepFor` or `gcRoot` protects it.

        This has no effect on `apps` and `cliApps`.
      '';
    };

    updatesMaxAge = lib.mkOption {
      type = downloadTypes.updatesMaxAge;
      default = 7;
      example = "12h";
      description = ''
        How long an old version may start with `updates = "background"`. Takes a
        number of days or a string such as `"12h"`.

        The time counts from the first launch after the update. After that the
        app waits for the download.
      '';
    };

    openAfterDownload = lib.mkOption {
      type = downloadTypes.openAfterDownload;
      default = "always";
      example = "ask";
      description = ''
        What to do after a download. `"always"` opens the app. `"ask"` shows a
        notification with an Open button if the download took more than 45
        seconds.

        The app does not start if you close the notification or wait 30 minutes.
        It still opens by itself if you started it in a terminal or your desktop
        has no buttons in notifications. This has no effect on command-line apps.
      '';
    };

    showNotification = lib.mkOption {
      type = lib.types.bool;
      default = true;
      example = false;
      description = "Whether to show notifications about downloads and failed launches.";
    };

    notificationDetail = lib.mkOption {
      type = downloadTypes.notificationDetail;
      default = "full";
      description = ''
        `"generic"` leaves the name and icon of the app out of notifications and
        dialogs. Logs still contain the name.
      '';
    };

    confirmDownload = lib.mkOption {
      type = downloadTypes.confirmDownload;
      default = "never";
      description = ''
        `"ask"` shows the size and asks before each download. `"metered"` only
        asks if NetworkManager reports a metered connection.

        The question appears in the terminal, or in a dialog if you started the
        app from the menu. The dialog needs `zenity` or `kdialog`, which you have
        to install. Without them the app is not downloaded.
      '';
    };

    minFreeSpaceMb = lib.mkOption {
      type = downloadTypes.minFreeSpaceMb;
      default = 0;
      example = 2048;
      description = ''
        Refuse a download that would leave less than this many MiB free on the
        disk with the Nix store. `0` turns this off.

        For apps that are built on your machine only the free space before the
        build counts.
      '';
    };

    keepDrv = lib.mkOption {
      type = downloadTypes.keepDrv;
      default = "unfree";
      example = true;
      description = ''
        Keep the build recipes (`.drv` files) of all packages (`true`), of none
        (`false`) or only of unfree ones (`"unfree"`).

        Packages that no binary cache has are built at the first launch and need
        these files. Garbage collection removes them otherwise. They take about
        20 MiB and are part of your system.

        Set `extraApps.<name>.keepDrv = true` for a free package that you changed.
        This has no effect on `apps` and `cliApps`.
      '';
    };

    cli.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to install the `deferred-apps` command. It shows which apps are
        downloaded, downloads them ahead of time and frees space.
      '';
    };

    search.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to find and start apps that are not in your configuration.

        GNOME and KRunner show them in their search as "Get Apps". The
        `deferred-apps` command gets the subcommands `search`, `run` and `open`.
        A window asks before an app is downloaded for the first time.

        With flatnix the apps start in its sandbox. This turns on
        `security.flatnix.imperativeRun.enable`. If you turn it off, no app starts
        from the search.
      '';
    };

    search.openUnknownFiles = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Whether to suggest apps for files that no app on this computer opens.

        A window lists the apps for the file. It asks before the download and then
        opens the file. Installed apps and launchers come first. Text files are left
        out.

        Needs `search.enable`.
      '';
    };

    launchers = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.package;
      readOnly = true;
      default = publicLaunchers;
      defaultText = lib.literalMD "the launchers of all configured apps";
      description = ''
        The launcher of each app by name, for use in other parts of the
        configuration. The real package does not become part of your system.

        `lib.getExe` gives the program to start and `deferred.desktopId` the name
        of the desktop file. The launchers also exist if `enable` is false.
      '';
    };

    iconTheme = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        example = true;
        description = ''
          Whether to install the whole icon theme for the rest of your desktop.

          The launchers do not need this because they contain their icons. Papirus
          adds about 1 GB. You still have to select the theme in ${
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

          If false, the icons have to be in the theme of your desktop. Icon files
          set with `extraApps.<name>.icon` still work.
        '';
      };

      package = lib.mkPackageOption pkgs "papirus-icon-theme" {
        extraDescription = ''
          It must have application icons in share/icons/*/apps/.
        '';
      };

      name = lib.mkOption {
        type = lib.types.str;
        default = "Papirus-Dark";
        example = "Papirus";
        description = ''
          Icon theme to take the icons from. This is the name of a directory in the
          icon theme package, for example `Papirus`, `Papirus-Dark` or
          `Papirus-Light`.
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
        Packages to defer. Each one gets a menu entry with an icon and a terminal
        command. The package itself is downloaded or built at the first launch.

        You get the version from your configuration with your overlays applied.
        Allow unfree packages with `nixpkgs.config.allowUnfree`.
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
      description = "Like `packages` but without menu entry and icon. For command-line tools.";
    };

    cliApps = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "hello"
        "cowsay"
        "tree"
      ];
      description = "Like `apps` but without menu entry and icon. For command-line tools.";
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
        Settings for single apps, and apps with a name of your own.

        If an app is also in `packages`, `apps`, `cliPackages` or `cliApps`, the
        entry changes only what it sets. Apps in `packages` and `cliPackages` go
        by their `pname`.
      '';
    };
  };

  # ===========================================================================
  # Config (target-specific implementation)
  # ===========================================================================

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs.deferredApps = {
          flatnix.launchers = lib.mapAttrsToList (name: app: {
            inherit name;
            cli = app.cliOnly;
          }) finalApps;
          recipes = lib.mkIf cfg.keepsRecipes (
            map (app: baseLib.recipeOf app.package) (
              lib.filter (app: app ? package && baseLib.keepsRecipe app.keepDrv app.package) (
                lib.attrValues finalApps
              )
            )
          );
        };
      }
      # The tests evaluate the Home Manager module without all of Home Manager
      (lib.optionalAttrs (options ? warnings) {
        warnings = misnamedWarnings ++ installedTwiceWarnings ++ updateWarnings;
      })
      # Places in the home directory: not every session reads the profile, and the
      # plugins of Noctalia have to be there
      (lib.optionalAttrs (options ? dbus.packages && options ? xdg.dataFile) (
        lib.mkIf cfg.search.enable {
          dbus.packages = [ search ];
          xdg.dataFile."noctalia/plugins/deferred-apps-search".source =
            "${search}/share/noctalia-plugin/deferred-apps-search";
        }
      ))
      (
        if target == "nixos" then
          # -------------------------------------------------------------------------
          # NixOS Configuration
          # -------------------------------------------------------------------------
          {
            programs.deferredApps = { inherit compressedCopies; };
            # Only evaluated by those who build it
            system.build.deferredApps = allPackages;

            environment = {
              systemPackages =
                deferredPackages ++ lib.optional opensFiles openWith ++ lib.optional opensUnknownFiles openUnknown;

              # Link desktop entries, icons and manifests into the system profile
              pathsToLink = [
                "/share/applications"
                "/share/icons"
                "/share/deferred-apps"
              ]
              # NixOS links the D-Bus service itself
              ++ lib.optionals cfg.search.enable [
                "/share/gnome-shell/search-providers"
                "/share/krunner/dbusplugins"
                "/share/noctalia-plugin"
              ]
              ++ openDirectories;

              # After the other directories, see ../lib/open-with.nix
              profileRelativeSessionVariables = lib.mkIf (openDirectories != [ ]) {
                XDG_DATA_DIRS = lib.mkAfter openDirectories;
              };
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
            home = {
              packages = deferredPackages;
            }
            # After the other directories, see ../lib/open-with.nix. `xdg.systemDirs.data`
            # would put it before them. The path stays the same after a rebuild, because
            # a session reads this only once. The entry for unknown files stays the last
            # one, also if NixOS has it.
            // lib.optionalAttrs (options ? home.sessionVariablesExtra) {
              # In a script, because Home Manager translates these lines for fish and
              # fails for most of what can change a string.
              sessionVariablesExtra = lib.mkIf (opensFiles || opensUnknownFiles) ''
                export XDG_DATA_DIRS="$(${addOpenDirectories} "''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}")"
              '';
            };
          }
          // lib.optionalAttrs (options ? xdg.dataFile && options ? submoduleSupport.externalPackageInstall) {
            xdg.dataFile = {
              # Not in the profile, because a profile of NixOS comes before the apps of
              # the system
              "deferred-apps/open-with" = lib.mkIf opensFiles {
                source = "${openWith}/share/deferred-apps-open";
              };
              "deferred-apps/open-unknown" = lib.mkIf opensUnknownFiles {
                source = "${openUnknown}/share/deferred-apps-open-unknown";
              };
              # With home-manager.useUserPackages, NixOS builds the profile and links only
              # what its own pathsToLink names. A Home Manager module cannot change that,
              # so put the manifests where the deferred-apps command finds them, too.
              "deferred-apps/apps.d" = lib.mkIf config.submoduleSupport.externalPackageInstall {
                source = "${
                  pkgs.buildEnv {
                    name = "deferred-apps-manifests";
                    paths = wrappers;
                    pathsToLink = [ "/share/deferred-apps/apps.d" ];
                  }
                }/share/deferred-apps/apps.d";
              };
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
