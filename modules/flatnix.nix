# Deferred Apps - flatnix integration (NixOS and Home Manager)
#
# flatnix (https://github.com/WitteShadovv/flatnix) puts installed GUI apps in a
# sandbox. By itself it cannot handle a deferred app: it sees the launcher, not
# the app. This file does one of two things when flatnix is enabled:
#
#   programs.deferredApps.flatnix.enable = false (default)
#     warn about the launchers that will not start and about those that start
#     without a sandbox. Nothing is changed.
#
#   programs.deferredApps.flatnix.enable = true
#     recipe mode, see ../lib/flatnix-recipe.nix and ../docs/flatnix.md
#
# Recipe mode takes the launcher out of flatnix (`exclude`) and gives it a
# recipe that starts the app in the sandbox. Doing the first without the second
# would run the app with no sandbox, so both hang on the same list
# (`managedNames`), and an assertion compares the result.
#
# With programs.deferredApps.search.enable, the apps from the search start through
# `flatnix run`, see ../search/sandbox.py. This file turns that command on.
#
# ./shared.nix imports this file and passes every launcher through the internal
# `finishLauncher` function. Nothing here needs flatnix as a flake input.
{ target }:

{
  config,
  options,
  lib,
  pkgs,
  ...
}@args:

let
  cfg = config.programs.deferredApps;

  hasFlatnix = options ? security && options.security ? flatnix;
  flatnixOn = hasFlatnix && config.security.flatnix.enable;
  recipeMode = cfg.flatnix.enable;
  # Older versions of flatnix have no `flatnix run`
  hasRun = hasFlatnix && options.security.flatnix ? imperativeRun;

  # nixos-selinux: a confined login may not write to /var/lib, so the directory of
  # the search gets a type of its own. Only NixOS has these options.
  hasSelinuxPolicy =
    options ? security.selinux.policy.extraRules && options ? security.selinux.policy.extraFileContexts;
  selinuxPolicy = {
    extraRules = ''

      # deferred-apps: what the app search remembers. Nix keeps databases there,
      # which it maps into memory.
      type deferred_apps_search_var_lib_t;
      files_type(deferred_apps_search_var_lib_t)
      gen_require(`
      	type user_t, staff_t;
      ')
      files_search_var_lib({ user_t staff_t })
      manage_dirs_pattern({ user_t staff_t }, deferred_apps_search_var_lib_t, deferred_apps_search_var_lib_t)
      manage_files_pattern({ user_t staff_t }, deferred_apps_search_var_lib_t, deferred_apps_search_var_lib_t)
      manage_lnk_files_pattern({ user_t staff_t }, deferred_apps_search_var_lib_t, deferred_apps_search_var_lib_t)
      allow { user_t staff_t } deferred_apps_search_var_lib_t:file map;
    '';
    extraFileContexts = ''
      /var/lib/deferred-apps-search(/.*)?	gen_context(system_u:object_r:deferred_apps_search_var_lib_t,s0)
    '';
  };

  inherit (import ../package.nix { inherit pkgs lib; })
    getPnameFromPackage
    getMainProgramFromPackage
    keepsRecipe
    ;
  recipes = import ../lib/flatnix-recipe.nix { inherit pkgs lib; };
  inherit (recipes) launcherName;

  # ===========================================================================
  # The launchers of this configuration
  # ===========================================================================
  # Computed from programs.deferredApps only. `security.flatnix.exclude` depends
  # on it, and the list of installed packages depends on that option.
  defaultLaunchers =
    let
      fromPackage = cli: package: {
        name = getPnameFromPackage package;
        inherit cli;
      };
      fromName = cli: name: { inherit name cli; };
    in
    map (fromName false) (lib.filter (name: !(cfg.extraApps ? ${name})) cfg.apps)
    ++ map (fromPackage false) cfg.packages
    ++ map (fromPackage true) cfg.cliPackages
    ++ map (fromName true) cfg.cliApps
    ++ lib.mapAttrsToList (name: opts: fromName (opts.cliOnly == true) name) cfg.extraApps;

  isIgnored = name: lib.elem name cfg.flatnix.ignore;
  # Should the launcher of this app ask before it uses the sandbox?
  asks = name: if lib.isList cfg.flatnix.ask then lib.elem name cfg.flatnix.ask else cfg.flatnix.ask;
  considered = lib.filter (l: !(isIgnored l.name)) cfg.flatnix.launchers;
  managedNames = lib.unique (map (l: launcherName l.name) considered);

  # What ends up installed, after flatnix has replaced packages by wrappers.
  # Only for warnings and assertions.
  installed = import ../lib/installed-packages.nix { inherit lib target config; };

  # ===========================================================================
  # The app search
  # ===========================================================================
  # On NixOS flatnix's command is at a place that only root changes. Home Manager alone
  # puts it into the profile of the user, which an app with access to the home directory
  # could replace. So the search gets the store path of a command with the same settings.
  # flatnix's own one cannot be used: it refers to all packages, also to the search.
  systemFlatnix = (args.osConfig or null).security.flatnix or null;
  insideNixOS = systemFlatnix != null;
  runFile = config.xdg.dataFile."flatnix/wrap.nix".source or null;
  ownCommand =
    pkgs.runCommand "deferred-apps-flatnix"
      {
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        # What modules/app-index.nix of flatnix writes. Without imperativeRun, the
        # command says that `flatnix run` is off.
        settings = pkgs.writeText "flatnix-command.json" (
          builtins.toJSON (
            {
              schemaVersion = 1;
              indexes = [ "/etc/flatnix/apps.json" ];
              reportDirs = [ "/etc/flatnix" ];
              inherit (builtins) storeDir;
            }
            // lib.optionalAttrs (runFile != null) { imperativeRun = "${runFile}"; }
          )
        );
        meta.mainProgram = "flatnix";
      }
      ''
        makeBinaryWrapper ${config.security.flatnix.package}/bin/flatnix "$out/bin/flatnix" \
          --add-flags "--flatnix-config=$settings --"
      '';
  command =
    if target == "nixos" || !flatnixOn then
      null
    else if insideNixOS then
      "/run/current-system/sw/bin/flatnix"
    else
      lib.getExe ownCommand;
  # With flatnix the search ignores ~/.config/nix/registry.json, so the entries of Home
  # Manager reach it as a store path
  registry =
    if command == null || !(options ? nix.registry) || config.nix.registry == { } then
      null
    else
      pkgs.writeText "registry.json" (
        builtins.toJSON {
          version = 2;
          flakes = lib.mapAttrsToList (_: entry: { inherit (entry) from to exact; }) config.nix.registry;
        }
      );

  # ===========================================================================
  # Recipe mode off: say what will go wrong
  # ===========================================================================
  isWrapped =
    l:
    lib.any (p: p.flatnixWrapped or false && (p.unwrapped.deferred.name or null) == l.name) installed;
  # flatnix wraps launchers with a desktop entry. Inside the sandbox they have
  # no access to Nix, so the download fails.
  broken = lib.filter (l: !l.cli && isWrapped l) considered;
  # flatnix passes launchers without a desktop entry through (its builder
  # decides that, so `flatnixWrapped` says nothing about them), and leaves
  # excluded ones alone.
  unsandboxed = lib.filter (l: l.cli || !(isWrapped l)) considered;

  nameList = ls: lib.concatMapStringsSep "\n" (n: "  - ${n}") (lib.unique (map (l: l.name) ls));

  guardWarning = ''
    programs.deferredApps: flatnix is enabled, but it only sees the launchers of
    deferred apps, not the apps.
    ${
      lib.optionalString (broken != [ ]) ''

        These launchers will NOT START. flatnix puts the download into the sandbox,
        where it cannot work:
        ${nameList broken}

        Started through programs.deferredApps.launchers, for example at login, they
        do start, but the app has no sandbox.
      ''
    }${
      lib.optionalString (unsandboxed != [ ]) ''

        These launchers start the app WITHOUT A SANDBOX, even if it is an app that
        flatnix would sandbox when installed normally:
        ${nameList unsandboxed}
      ''
    }
    Choose one:
      - install these apps normally, so that flatnix can wrap them
      - set programs.deferredApps.flatnix.enable = true
      - accept it: add the names to programs.deferredApps.flatnix.ignore
    See docs/flatnix.md in deferred-apps.
  '';

  # ===========================================================================
  # Recipe mode on
  # ===========================================================================
  needsFlatnix = ''
    programs.deferredApps.flatnix.enable needs flatnix's ${
      if target == "nixos" then "NixOS" else "Home Manager"
    } module in the same
    configuration, with security.flatnix.enable = true.'';

  # Names in flatnix.ask without a launcher that could ask
  unknownAsks = lib.optionals (lib.isList cfg.flatnix.ask) (
    lib.subtractLists (map (l: l.name) considered) cfg.flatnix.ask
  );

  # Launchers that flatnix leaves alone because of `managedNames`, but that would
  # start an app without a recipe. For example one that was made with
  # mkDeferredApp and added to the packages by hand.
  unprotected = lib.filter (
    p:
    !(p ? deferredFlatnixRecipe)
    && (lib.elem (lib.getName p) managedNames || lib.elem p.name managedNames)
  ) installed;

  finishLauncher =
    args: launcher:
    let
      package = args.package or null;
      override = args.pnameOverride or null;
      name =
        if override != null then
          override
        else if package != null then
          getPnameFromPackage package
        else
          args.pname;
      exe = args.exe or null;
    in
    if isIgnored name then
      launcher
    else if !recipeMode then
      # Only a build on this machine can produce flatnix's wrappers, no binary
      # cache has them. Without its .drv the launcher stops working after the
      # next garbage collection.
      if
        package != null && package.flatnixWrapped or false && !keepsRecipe (args.keepDrv or false) package
      then
        throw ''
          deferred-apps: '${name}' is a flatnix wrapper, which cannot be downloaded on first launch.
          Pass the original package and set programs.deferredApps.flatnix.enable = true,
          or install the wrapper normally.''
      else if
        !lib.elem cfg.flatnix.ask [
          false
          [ ]
        ]
      then
        throw ''
          deferred-apps: programs.deferredApps.flatnix.ask needs programs.deferredApps.flatnix.enable = true.
          Without it, launchers start the apps without a sandbox.''
      else
        launcher
    else if !flatnixOn then
      throw "deferred-apps: ${needsFlatnix}"
    else if package == null then
      throw ''
        deferred-apps: '${name}' is given by name, and flatnix's recipe mode needs the package itself.
        Move it from `apps` to `packages` (or from `cliApps` to `cliPackages`, or set
        extraApps."${name}".package), for example packages = [ pkgs.${name} ].''
    else
      recipes.useRecipe {
        inherit name launcher package;
        recipe = recipes.mkRecipe {
          inherit name package;
          wrapped = config.security.flatnix.wrapPackage package;
          exe = if exe != null then exe else getMainProgramFromPackage package;
          desktopId = cfg.flatnix.desktopIds.${name} or null;
        };
        options = args;
        ask = asks name;
      };
in
{
  options.programs.deferredApps.flatnix = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Start deferred apps in the sandbox of flatnix (`security.flatnix`).

        The app is downloaded at the first launch. Then its flatnix wrapper is
        built on this machine with the permissions of a normally installed app.
        If flatnix does not sandbox an app, it is not started.

        This needs packages, so `apps` and `cliApps` do not work. FHS packages do
        not work either. Command-line tools have no flatnix sandbox and are
        refused unless you list them in `flatnix.ignore`.

        See docs/flatnix.md for the details.
      '';
    };

    ignore = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "ripgrep" ];
      description = ''
        Names of launchers that the flatnix integration leaves alone. This is the
        package name or the key in `extraApps`.

        A command-line launcher in this list starts its app without a sandbox. A
        launcher with a desktop entry does not start unless you also exclude it
        in the flatnix configuration.
      '';
    };

    ask = lib.mkOption {
      type = lib.types.either lib.types.bool (lib.types.listOf lib.types.str);
      default = false;
      example = [ "gimp" ];
      description = ''
        Ask at the first launch whether the app should run in the sandbox. `true` is
        for all apps, a list of names only for these. A name is the package name or
        the key in `extraApps`.

        The launcher stores the answer in the home directory of the user. The app
        starts in the sandbox if nobody answers. Leave this off if the sandbox is
        required.

        This needs `flatnix.enable`.
      '';
    };

    desktopIds = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        libreoffice = "startcenter.desktop";
      };
      description = ''
        The desktop entry that a launcher starts in the sandbox, by launcher name.
        Only needed if an app has several and the wrong one is used.
      '';
    };

    command = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      internal = true;
      readOnly = true;
      default = command;
      description = "The flatnix command for the app search, null to find it on NixOS.";
    };

    registry = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      internal = true;
      readOnly = true;
      default = registry;
      description = "The flake registry of Home Manager for the app search, null without one.";
    };

    launchers = lib.mkOption {
      type = lib.types.listOf lib.types.raw;
      internal = true;
      default = defaultLaunchers;
      description = ''
        Name of every launcher, and whether it has no desktop entry (`cli`). Must
        not depend on installed packages.
      '';
    };

    finishLauncher = lib.mkOption {
      type = lib.types.raw;
      internal = true;
      readOnly = true;
      default = finishLauncher;
      description = "Applied to the arguments and the result of every mkDeferredApp call.";
    };
  };

  # Without flatnix there is nothing to say: recipe mode then fails in
  # finishLauncher
  config = lib.optionalAttrs hasFlatnix (
    lib.mkIf cfg.enable {
      security = {
        flatnix = {
          exclude = lib.mkMerge [
            (lib.mkIf recipeMode managedNames)
            # It has to run Nix. The package says so itself, but then flatnix warns.
            (lib.mkIf cfg.search.enable [ "deferred-apps-search" ])
          ];
        }
        // lib.optionalAttrs hasRun {
          # A default, so that the user can still say no
          imperativeRun.enable = lib.mkIf cfg.search.enable (lib.mkDefault true);
        };
      }
      // lib.optionalAttrs hasSelinuxPolicy {
        selinux.policy = lib.mkIf (
          config.security.selinux.enable && flatnixOn && cfg.search.enable
        ) selinuxPolicy;
      };

      # Where the search remembers the wrappers. Every user gets an own directory in it,
      # which no app sees.
      ${if target == "nixos" then "systemd" else null}.tmpfiles.rules = lib.mkIf (
        flatnixOn && cfg.search.enable
      ) [ "d /var/lib/deferred-apps-search 1777 root root -" ];

      warnings =
        lib.optional (flatnixOn && !recipeMode && broken ++ unsandboxed != [ ]) guardWarning
        ++ lib.optional (flatnixOn && !hasRun && cfg.search.enable) ''
          programs.deferredApps.search.enable: this flatnix has no command `flatnix run`,
          so the search finds apps but does not start them. Update flatnix.''
        ++ lib.optional (flatnixOn && insideNixOS && !systemFlatnix.enable && cfg.search.enable) ''
          programs.deferredApps.search.enable: the command `flatnix run` comes from NixOS, so
          the search finds apps but does not start them. Set security.flatnix.enable and
          security.flatnix.imperativeRun.enable in the NixOS configuration, too.'';

      assertions = lib.optionals recipeMode [
        {
          assertion = flatnixOn;
          message = needsFlatnix;
        }
        {
          assertion = !flatnixOn || unprotected == [ ];
          message = ''
            programs.deferredApps: these launchers would start their app without a
            sandbox, because flatnix leaves them alone and they have no recipe:
              ${lib.concatMapStringsSep "\n  " (p: p.name) unprotected}
            Declare them in programs.deferredApps only, or rename them.'';
        }
        {
          assertion = unknownAsks == [ ];
          message = ''
            programs.deferredApps.flatnix.ask contains names of no app in recipe mode:
              ${lib.concatStringsSep "\n  " unknownAsks}
            Apps in recipe mode: ${
              lib.concatStringsSep ", " (lib.naturalSort (lib.unique (map (l: l.name) considered)))
            }'';
        }
      ];
    }
  );
}
