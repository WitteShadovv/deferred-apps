# Deferred Apps - Folders That Download Themselves (NixOS only, opt-in)
#
# programs.deferredApps.paths.NAME = package shows the package as /deferred/NAME
# and downloads it when a program first opens something in there. See
# ../docs/deferred-folders.md for what readers notice, and for the limits.
#
# What happens on the first access, with the units of one folder:
#
#   deferred-NAME.automount        the kernel holds the reading program and tells
#                                  systemd, which starts the mount
#   deferred-NAME.mount            first needs the service, then shows the store
#                                  path of its GC root read-only (a bind mount)
#   deferred-path-NAME.service     asks the Nix daemon for the store path, as its
#                                  own unprivileged user, and holds the GC root
#                                  for as long as the folder is mounted
#
# The units do not contain the store path but read it from the running system. So an
# update of a package changes no unit, and a switch does not restart the mount, which
# would also stop the services that use the folder.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.deferredApps;
  pathCfg = cfg.pathSettings;
  names = lib.attrNames cfg.paths;

  user = "deferred-apps-paths";
  etcDir = "deferred-apps/paths";
  recipeDir = "deferred-apps/path-recipes";
  # Not /etc, where the entry can be a link to a link
  currentEtc = "/run/current-system/etc";
  runtimeDir = "/run/${user}";
  # There while the computer goes to sleep
  sleepingDir = "${user}.sleeping";
  stateDir = "/var/lib/${user}";

  inherit (import ../package.nix { inherit pkgs lib; })
    isDerivationUnfree
    hasStorePath
    keepsRecipe
    recipeOf
    ;

  # For the deferred-apps command. A list, because toJSON treats a set with a member
  # called outPath as a package.
  description = builtins.toJSON {
    schema = 1;
    inherit (pathCfg) parent;
    folders = lib.mapAttrsToList (name: package: {
      inherit name;
      storePath = builtins.unsafeDiscardStringContext package.outPath;
    }) cfg.paths;
  };

  where = name: "${pathCfg.parent}/${name}";
  serviceName = name: "deferred-path-${name}";

  script = pkgs.writeTextFile {
    name = "deferred-path";
    executable = true;
    destination = "/libexec/deferred-path";
    text = ''
      #!${pkgs.runtimeShell}
      export LC_ALL=C
      PATH=${
        lib.makeBinPath [
          config.nix.package
          config.systemd.package
          pkgs.coreutils
          pkgs.util-linux
        ]
      }
      ${lib.toShellVars {
        PATHS = "${currentEtc}/${etcDir}";
        RECIPES = "${currentEtc}/${recipeDir}";
        RUNTIME = runtimeDir;
        SLEEPING = "/run/${sleepingDir}";
        GC_ROOTS = stateDir;
        KEEP = if pathCfg.gcRoot then "1" else "0";
        PARENT = pathCfg.parent;
      }}
    ''
    + builtins.readFile ../wrappers/deferred-path.sh;
  };
  exe = "${script}/libexec/deferred-path";

  hardening = import ./service-hardening.nix;

  mkService = name: {
    description = "Download of ${where name}";
    after = [ "nix-daemon.socket" ];
    # A switch lets a running download finish, and leaves mounted folders alone
    restartIfChanged = false;
    environment = {
      NIX_REMOTE = "daemon";
      HOME = "${runtimeDir}/${name}";
    };
    unitConfig = {
      # Ends with the mount, which releases the GC root
      StopWhenUnneeded = true;
      # By default, five failures in a row would block the folder until root helps
      StartLimitIntervalSec = 0;
    };
    serviceConfig =
      hardening
      // {
        Type = "oneshot";
        RemainAfterExit = true;
        User = user;
        Group = user;
        ExecStart = "${exe} fetch ${name}";
        RuntimeDirectory = "${user}/${name}";
        TimeoutStartSec = pathCfg.timeout;
      }
      // lib.optionalAttrs pathCfg.gcRoot { StateDirectory = user; };
  };

  # Not part of the boot: nothing may wait for a download there
  mountUnitConfig = {
    DefaultDependencies = false;
    StartLimitIntervalSec = 0;
  };
  mkMount = name: {
    description = "Deferred folder ${where name}";
    # The GC root, not the path of the running system. After a switch, systemd can
    # mount the folder again before the service has run for the new version, and what
    # it shows must be protected from garbage collection.
    what = "${runtimeDir}/${name}/root";
    where = where name;
    type = "none";
    options = "bind,ro,nosuid,nodev";
    # Only matters when the folder is removed from the configuration while it is in
    # use: the switch would fail if systemd stops this unit before the automount.
    mountConfig.LazyUnmount = true;
    requires = [ "${serviceName name}.service" ];
    after = [ "${serviceName name}.service" ];
    before = [ "umount.target" ];
    conflicts = [ "umount.target" ];
    unitConfig = mountUnitConfig;
  };
  mkAutomount = name: {
    description = "Deferred folder ${where name}";
    where = where name;
    wantedBy = [ "multi-user.target" ];
    before = [ "umount.target" ];
    conflicts = [ "umount.target" ];
    unitConfig = mountUnitConfig;
    automountConfig.TimeoutIdleSec = pathCfg.idleTimeout;
  };
in
{
  options.programs.deferredApps = {
    paths = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      default = { };
      example = lib.literalExpression "{ texlive = pkgs.texliveFull; }";
      description = ''
        Folders that show the content of a package and download it when a program
        first opens something in them. The attribute name is the name of the
        folder in {option}`programs.deferredApps.pathSettings.parent`.

        The program waits for the download without a message. If the download
        fails, it gets an error.
      '';
    };

    pathSettings = {
      parent = lib.mkOption {
        type = lib.types.str;
        default = "/deferred";
        description = "Directory that holds the folders of {option}`programs.deferredApps.paths`.";
      };

      timeout = lib.mkOption {
        type = lib.types.ints.positive;
        default = 4 * 60 * 60;
        description = ''
          Seconds after which a download is given up and the waiting programs get
          an error. The next attempt keeps what was already downloaded.
        '';
      };

      idleTimeout = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 60 * 60;
        description = ''
          Seconds without use after which a folder is unmounted. Garbage collection
          can then delete its content unless `gcRoot` is set. `0` never unmounts.
        '';
      };

      gcRoot = lib.mkOption {
        type = lib.types.bool;
        default = cfg.gcRoot;
        defaultText = lib.literalExpression "config.programs.deferredApps.gcRoot";
        description = "Whether to protect unused folders from garbage collection.";
      };

      keepDrv = lib.mkOption {
        type = lib.types.either lib.types.bool (lib.types.enum [ "unfree" ]);
        default = cfg.keepDrv;
        defaultText = lib.literalExpression "config.programs.deferredApps.keepDrv";
        description = ''
          Keep the build recipes of all packages (`true`), of none (`false`) or only
          of unfree ones (`"unfree"`). A package that no binary cache has can then
          be built when the folder is first read.
        '';
      };
    };
  };

  config = lib.mkIf (cfg.enable && cfg.paths != { }) {
    assertions = [
      {
        assertion = config.nix.enable;
        message = "deferred-apps: paths needs the Nix daemon (nix.enable = true).";
      }
      {
        assertion =
          builtins.match "(/[A-Za-z0-9_][A-Za-z0-9._-]*)+" pathCfg.parent != null
          && !lib.hasPrefix "${builtins.storeDir}/" "${pathCfg.parent}/";
        message = "deferred-apps: pathSettings.parent must be an absolute path of simple names outside of the Nix store, not '${pathCfg.parent}'.";
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (name: package: [
        {
          # It becomes part of unit names and command lines
          assertion = builtins.match "[A-Za-z0-9_][A-Za-z0-9._-]{0,99}" name != null;
          message = "deferred-apps: paths cannot have a folder named '${name}': use letters, digits, '.', '_' and '-'.";
        }
        {
          assertion = hasStorePath package;
          message = "deferred-apps: paths.${name} is content-addressed or depends on such a package. Its store path is not known before it is built.";
        }
        {
          assertion = keepsRecipe pathCfg.keepDrv package || !isDerivationUnfree package;
          message = ''
            deferred-apps: paths.${name} is unfree, so cache.nixos.org does not have it, and reading the folder would fail.
            Set programs.deferredApps.pathSettings.keepDrv = "unfree" to build it on this machine when it is first read, or install it normally.
          '';
        }
      ]) cfg.paths
    );

    warnings =
      let
        inherit (config.services) locate;
        covered = path: path == "/" || lib.hasPrefix "${path}/" "${pathCfg.parent}/";
      in
      lib.optional (locate.enable && !lib.any covered (map toString locate.prunePaths)) ''
        deferred-apps: services.locate.prunePaths does not contain "${pathCfg.parent}", so updatedb will download everything in programs.deferredApps.paths. Add it to your list.
      '';

    users.users.${user} = {
      isSystemUser = true;
      group = user;
      description = "Deferred Apps folders";
    };
    users.groups.${user} = { };
    # Adds to nix.settings.allowed-users, a definition there would replace its default
    nix.extraOptions = ''
      extra-allowed-users = ${user}
    '';

    programs.deferredApps.recipes = map recipeOf (
      lib.filter (keepsRecipe pathCfg.keepDrv) (lib.attrValues cfg.paths)
    );

    environment.etc = lib.mkMerge (
      [ { "deferred-apps/paths.json".text = description; } ]
      ++ lib.mapAttrsToList (
        name: package:
        {
          # Without its context, the path does not pull in the package
          "${etcDir}/${name}".source = builtins.unsafeDiscardStringContext package.outPath;
        }
        // lib.optionalAttrs (keepsRecipe pathCfg.keepDrv package) {
          # Only the path, `recipes` keeps the file
          "${recipeDir}/${name}".source = builtins.unsafeDiscardStringContext package.drvPath;
        }
      ) cfg.paths
    );

    systemd = {
      mounts = map mkMount names;
      automounts = map mkAutomount names;
      services =
        lib.listToAttrs (map (name: lib.nameValuePair (serviceName name) (mkService name)) names)
        // {
          # Runs at boot, and at a switch that changes a package or a setting
          deferred-paths-refresh = {
            description = "Unmount outdated deferred folders";
            wantedBy = [ "multi-user.target" ];
            restartTriggers = [ description ];
            # Runs as root in the mount namespace of the system, to unmount. The
            # restrictions of the other services would give it a namespace of its own.
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${exe} refresh";
              CapabilityBoundingSet = [
                "CAP_SYS_ADMIN"
                # The links belong to the user of the downloads
                "CAP_DAC_OVERRIDE"
              ];
              LockPersonality = true;
              MemoryDenyWriteExecute = true;
              NoNewPrivileges = true;
              RestrictAddressFamilies = "none";
              RestrictNamespaces = true;
              RestrictRealtime = true;
              RestrictSUIDSGID = true;
              SystemCallArchitectures = "native";
              SystemCallFilter = [
                "@system-service"
                "@mount"
              ];
            };
          };

          deferred-paths-sleep = {
            description = "Stop downloads of deferred folders before sleep";
            wantedBy = [ "sleep.target" ];
            before = [ "sleep.target" ];
            # Active until the computer wakes up, and its directory exists as long
            unitConfig.StopWhenUnneeded = true;
            serviceConfig = hardening // {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = sleepingDir;
              ExecStart = "${exe} sleep";
            };
          };
        };
    };

    # updatedb would download everything. With the priority of the option's default,
    # this adds to that default. A list set by the user replaces both.
    services.locate.prunePaths = lib.mkOptionDefault [ pathCfg.parent ];
  };
}
