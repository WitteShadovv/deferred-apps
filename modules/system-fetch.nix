# Deferred Apps - System Fetch Service (NixOS only, opt-in)
#
# Lets users who may not talk to the Nix daemon download the apps on the
# administrator's list, and nothing else. See ../docs/selinux.md for the reasons
# behind the design and for its limits.
#
# How a request travels:
#
#   deferred-apps-fetch NAME          runs as the user, writes NAME to the socket
#   deferred-apps-fetch.socket        systemd accepts, within limits
#   deferred-apps-fetch@.service      runs as its own unprivileged user: looks
#                                     NAME up in the registry and asks the Nix
#                                     daemon for the store path written there
#
# There is no polkit rule: no user gets to start, name or influence a unit. A
# rule for a template unit would also authorise `systemd-run` with that unit's
# name, which runs any command as root whenever the unit is not on disk.
{
  config,
  options,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.deferredApps;
  fetchCfg = cfg.systemFetch;

  user = "deferred-apps-fetch";
  stateDir = "/var/lib/deferred-apps-fetch";
  socketPath = "/run/deferred-apps/fetch.sock";

  inherit (import ../package.nix { inherit pkgs lib; }) getPnameFromPackage;

  # Package mode only: the store path of an app given by name is not known here,
  # finding it would mean evaluating a flake for the user.
  # extraApps.<name> also changes the settings of an app from one of the lists.
  packages =
    lib.listToAttrs (
      map (package: lib.nameValuePair (getPnameFromPackage package) package) (
        cfg.packages ++ cfg.cliPackages
      )
    )
    // lib.mapAttrs (_: app: app.package) (lib.filterAttrs (_: app: app.package != null) cfg.extraApps);
  defaultRegistry = lib.mapAttrs (
    name: package:
    let
      own = cfg.extraApps.${name}.gcRoot or null;
    in
    {
      # Without its context, the path does not pull in the app
      path = builtins.unsafeDiscardStringContext (lib.getBin package).outPath;
      gcRoot = if own != null then own else cfg.gcRoot;
    }
  ) packages;

  registry = pkgs.writeText "deferred-apps-registry" (
    lib.concatStrings (
      lib.mapAttrsToList (
        name: app: "${name}\t${app.path}\t${if app.gcRoot then "1" else "0"}\n"
      ) fetchCfg.registry
    )
  );

  # The script with the tools it uses at fixed paths, whatever PATH says
  mkScript =
    {
      name,
      dir,
      source,
      tools,
      variables,
    }:
    pkgs.writeTextFile {
      inherit name;
      executable = true;
      destination = "/${dir}/${name}";
      text = ''
        #!${pkgs.runtimeShell}
        export LC_ALL=C
        PATH=${lib.makeBinPath tools}
        ${lib.toShellVars variables}
      ''
      + builtins.readFile source;
    };

  server = mkScript {
    name = "deferred-apps-system-fetch";
    dir = "libexec";
    source = ../wrappers/system-fetch.sh;
    tools = [
      config.nix.package
      pkgs.coreutils
      pkgs.util-linux
    ];
    variables = {
      REGISTRY = "${registry}";
      CURRENT_REGISTRY = "/etc/deferred-apps/registry";
      STATE_DIR = stateDir;
      TIMEOUT = fetchCfg.timeout;
    };
  };
  serverExe = "${server}/libexec/${server.name}";

  client = mkScript {
    name = "deferred-apps-fetch";
    dir = "bin";
    source = ../wrappers/system-fetch-client.sh;
    tools = [
      pkgs.coreutils
      pkgs.socat
    ];
    variables = {
      SOCKET = socketPath;
      TIMEOUT = maxRunTime;
    };
  };

  # Waiting for another download of the same app, then downloading
  maxRunTime = 2 * fetchCfg.timeout + 60;

  # The service only needs the Nix daemon's socket: the daemon does the network
  # access, with the proxy and (on SELinux hosts) in the domain set up for it.
  serviceConfig = {
    User = user;
    Group = user;
    StateDirectory = baseNameOf stateDir;
    UMask = "0022";
    CapabilityBoundingSet = "";
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    MemoryMax = "512M";
    NoNewPrivileges = true;
    PrivateDevices = true;
    PrivateNetwork = true;
    PrivateTmp = true;
    ProtectClock = true;
    ProtectControlGroups = true;
    ProtectHome = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProtectSystem = "strict";
    RestrictAddressFamilies = "AF_UNIX";
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged @resources"
    ];
    TasksMax = 64;
  };
  environment = {
    NIX_REMOTE = "daemon";
    HOME = stateDir;
  };

  # nixos-selinux: a confined login (user_t, staff_t) may not connect to a socket
  # of an unconfined service, so the service gets a domain that has a name. Like
  # the Nix daemon's, that domain is not confined by itself.
  hasSelinuxPolicy =
    options ? security.selinux.policy.extraRules && options ? security.selinux.fhsEquivalents;
  selinuxPolicy = {
    policy = {
      extraRules = ''

        # deferred-apps: the system fetch service
        type deferred_apps_fetch_t;
        type deferred_apps_fetch_exec_t;
        init_daemon_domain(deferred_apps_fetch_t, deferred_apps_fetch_exec_t)
        unconfined_domain(deferred_apps_fetch_t)
        type deferred_apps_fetch_var_run_t;
        files_pid_file(deferred_apps_fetch_var_run_t)
        gen_require(`
        	attribute user_usertype, staff_usertype;
        ')
        stream_connect_pattern({ user_usertype staff_usertype }, deferred_apps_fetch_var_run_t, deferred_apps_fetch_var_run_t, deferred_apps_fetch_t)
      '';
      extraFileContexts = ''
        /run/deferred-apps(/.*)?	gen_context(system_u:object_r:deferred_apps_fetch_var_run_t,s0)
        /usr/libexec/deferred-apps-system-fetch	--	gen_context(system_u:object_r:deferred_apps_fetch_exec_t,s0)
      '';
    };
    fhsEquivalents = [
      {
        path = serverExe;
        fhs = "/usr/libexec/deferred-apps-system-fetch";
      }
    ];
  };
in
{
  options.programs.deferredApps.systemFetch = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to run a service that downloads deferred apps for users who may
        not use the Nix daemon themselves, because of
        {option}`nix.settings.allowed-users` or because their login is confined
        by SELinux.

        Users can ask it for the apps in {option}`programs.deferredApps.packages`,
        {option}`programs.deferredApps.cliPackages` and those in
        {option}`programs.deferredApps.extraApps` that set `package`, by name,
        with `deferred-apps-fetch NAME`. Apps given only by name (`apps`,
        `cliApps`) are not covered. Neither are packages that no configured
        binary cache has: the service never builds.

        The service runs as the user `${user}`, which is added to the users that
        may connect to the Nix daemon.
      '';
    };

    group = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "users";
      description = "Group whose members may use the service. `null` allows every local user and service.";
    };

    timeout = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3600;
      description = "Seconds after which the download of one app is given up.";
    };

    maxRequests = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16;
      description = "How many requests may be open at the same time. More are turned away, and the client tries again for a minute.";
    };

    maxRequestsPerUser = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "How many of {option}`programs.deferredApps.systemFetch.maxRequests` one user may have open.";
    };

    registry = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            path = lib.mkOption {
              type = lib.types.str;
              description = "Store path to download, a string without context.";
            };
            gcRoot = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether to protect the app from garbage collection.";
            };
          };
        }
      );
      default = defaultRegistry;
      defaultText = lib.literalMD "all apps in package mode";
      internal = true;
      description = "What users can ask for: app names, and the store path of each.";
    };
  };

  config = lib.mkIf (cfg.enable && fetchCfg.enable) (
    {
      assertions = [
        {
          assertion = config.nix.enable;
          message = "deferred-apps: systemFetch needs the Nix daemon (nix.enable = true).";
        }
      ]
      ++ lib.mapAttrsToList (name: app: {
        # The service refuses other names, and the registry is a line format
        assertion =
          builtins.match "[A-Za-z0-9_][A-Za-z0-9._+-]{0,127}" name != null
          &&
            builtins.match "${lib.escapeRegex builtins.storeDir}/[A-Za-z0-9][A-Za-z0-9._?=+-]*" app.path
            != null;
        message = "deferred-apps: systemFetch cannot offer the app '${name}' (${app.path}): unsupported name or path.";
      }) fetchCfg.registry;

      users.users.${user} = {
        isSystemUser = true;
        group = user;
        description = "Deferred Apps fetch service";
      };
      users.groups.${user} = { };

      # Not nix.settings.allowed-users: a definition there would replace the
      # default "*" and lock everybody else out. This adds to either.
      nix.extraOptions = ''
        extra-allowed-users = ${user}
      '';

      environment.systemPackages = [ client ];
      # For the launchers, which compare the path with their own. The service
      # reads the same file by its store path, and this one after a download to
      # notice a switch in the meantime.
      environment.etc."deferred-apps/registry".source = registry;

      systemd = {
        sockets.deferred-apps-fetch = {
          description = "Deferred Apps fetch service socket";
          wantedBy = [ "sockets.target" ];
          # NixOS leaves a changed socket as it is until the next boot, which would
          # delay a new `group`. This stops the socket together with the service
          # below, which does get restarted and then starts it again.
          partOf = [ "deferred-apps-fetch-clean.service" ];
          socketConfig = {
            ListenStream = socketPath;
            SocketMode = if fetchCfg.group == null then "0666" else "0660";
            SocketGroup = lib.mkIf (fetchCfg.group != null) fetchCfg.group;
            Accept = true;
            MaxConnections = fetchCfg.maxRequests;
            MaxConnectionsPerSource = fetchCfg.maxRequestsPerUser;
            # Slow a flood down. The default trigger limit would instead close
            # the socket for good, which would let one user disable the service.
            PollLimitIntervalSec = "2s";
            PollLimitBurst = 30;
            TriggerLimitIntervalSec = 0;
            RemoveOnStop = true;
          };
        };

        services."deferred-apps-fetch@" = {
          description = "Deferred Apps fetch request";
          # A running download goes on during a switch. Restarting it would fail:
          # an instance cannot start without its connection.
          restartIfChanged = false;
          inherit environment;
          unitConfig.CollectMode = "inactive-or-failed";
          serviceConfig = serviceConfig // {
            ExecStart = serverExe;
            StandardInput = "socket";
            StandardOutput = "socket";
            StandardError = "journal";
            RuntimeMaxSec = maxRunTime;
          };
        };

        # Runs at boot, and at a switch that changes the registry or the socket
        services.deferred-apps-fetch-clean = {
          description = "Remove GC roots of apps that are no longer deferred";
          wantedBy = [ "multi-user.target" ];
          wants = [ "deferred-apps-fetch.socket" ];
          restartTriggers = [ (builtins.toJSON config.systemd.sockets.deferred-apps-fetch.socketConfig) ];
          inherit environment;
          serviceConfig = serviceConfig // {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${serverExe} clean";
          };
        };
      };
    }
    // lib.optionalAttrs hasSelinuxPolicy {
      security.selinux = lib.mkIf config.security.selinux.enable selinuxPolicy;
    }
  );
}
