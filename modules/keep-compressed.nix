# Deferred Apps - Compressed Copies (NixOS only, opt-in)
#
# programs.deferredApps.keepCompressed = [ "gimp" ] keeps the package of an app on disk
# as the archives that a binary cache serves. The first launch unpacks them instead of
# downloading, so it works without a network.
#
#   deferred-apps-compressed.service   downloads the archives after a switch and at
#                                      boot, see ../wrappers/keep-compressed.sh
#   /var/lib/deferred-apps-compressed  the archives, which belong to the service's user
#   /run/deferred-apps-compressed      a read-only view of them, for everybody else
#   nix.settings.trusted-substituters  lets the launchers of ordinary users name the
#                                      archives as a source. Nix does not ask this
#                                      source by itself, so nothing else changes, and
#                                      it checks the signatures as for a download
#
# The view exists for the Nix daemon. It runs as root, creates missing files in a binary
# cache that it opens, and follows links. In a folder of another user, that would let
# this user overwrite any file. On a read-only file system without links, it cannot.
#
# The service runs as a system user of its own, which owns the archives, and nothing of
# it runs as root. The Nix daemon adds its GC roots, as for any user, and systemd hands
# it a copy of the passwords for private binary caches.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.deferredApps;
  # The view
  inherit (cfg.compressedCopies) dir apps;
  stateDir = "/var/lib/deferred-apps-compressed";
  user = "deferred-apps-compressed";
  exe = "${script}/libexec/deferred-apps-keep-compressed";

  table = pkgs.writeText "deferred-apps-compressed" (
    lib.concatMapStrings (app: "${app.name}\t${app.path}\t${toString app.minFreeSpaceMb}\n") apps
  );

  script = pkgs.writeTextFile {
    name = "deferred-apps-keep-compressed";
    executable = true;
    destination = "/libexec/deferred-apps-keep-compressed";
    text = ''
      #!${pkgs.runtimeShell}
      export LC_ALL=C
      PATH=${
        lib.makeBinPath [
          config.nix.package
          config.systemd.package
          pkgs.coreutils
          pkgs.curl
        ]
      }
      ${lib.toShellVars {
        TABLE = "${table}";
        DIR = stateDir;
        SYSTEM = "/run/current-system";
        STORE = builtins.storeDir;
        RETRY_AFTER = 15;
        PATIENCE = 60;
      }}
      NETRC_FILE="''${CREDENTIALS_DIRECTORY:-}/netrc"
    ''
    + builtins.readFile ../wrappers/keep-compressed.sh;
  };
in
{
  options.programs.deferredApps = {
    keepCompressed = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "gimp" ];
      description = ''
        Names of apps to keep on disk as compressed archives. Their first launch
        unpacks them and works without a network.

        A service downloads the archives after the rebuild. This needs packages
        that a binary cache has with a trusted signature. It does not work for
        apps in `apps` and `cliApps` or for most unfree packages.

        An unpacked app takes its normal space in addition to the archives until
        it is garbage collected.
      '';
    };

    compressedCopies = lib.mkOption {
      type = lib.types.raw;
      internal = true;
      readOnly = true;
      description = "Directory of the archives, and name, store path and `minFreeSpaceMb` of each app.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      # The last name was removed, so no service is left to clean up. Does nothing if
      # the directory does not exist.
      (lib.mkIf (apps == [ ]) {
        systemd.tmpfiles.rules = [ "R ${stateDir}" ];
      })
      (lib.mkIf (apps != [ ]) {
        assertions = [
          {
            assertion = config.nix.enable;
            message = "deferred-apps: keepCompressed needs the Nix daemon (nix.enable = true).";
          }
        ];

        nix.settings.trusted-substituters = [ "file://${dir}" ];
        # Not nix.settings.allowed-users: a definition there would replace the default "*"
        # and lock everybody else out. This adds to either.
        nix.extraOptions = ''
          extra-allowed-users = ${user}
        '';

        users = {
          users.${user} = {
            isSystemUser = true;
            group = user;
            description = "Deferred Apps compressed copies";
          };
          groups.${user} = { };
        };

        systemd = {
          mounts = [
            {
              description = "Read-only view of the compressed copies of deferred apps";
              wantedBy = [ "multi-user.target" ];
              what = stateDir;
              where = dir;
              type = "none";
              options = "bind,ro,nosymfollow,nosuid,nodev,noexec";
              # Every user can have a folder in it open. Without this, that would keep the
              # view of the deleted copies, also after the option is used again.
              mountConfig.LazyUnmount = true;
            }
          ];
          # Launchers write to it if they could not unpack an archive. It stores nothing,
          # and the service does not use what they write.
          sockets.deferred-apps-compressed = {
            description = "Requests to check compressed copies of deferred apps";
            wantedBy = [ "sockets.target" ];
            socketConfig = {
              ListenFIFO = "${dir}-check";
              SocketMode = "0622";
              RemoveOnStop = true;
              FlushPending = true;
              # Every user can write. The default would close it for good after a flood.
              TriggerLimitIntervalSec = 0;
              PollLimitIntervalSec = "10s";
              PollLimitBurst = 2;
            };
          };
          # The script then reads all archives, if it has not done so for six days
          timers.deferred-apps-compressed = {
            description = "Weekly check of compressed copies of deferred apps";
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "weekly";
              Persistent = true;
              RandomizedDelaySec = "1h";
            };
          };

          services.deferred-apps-compressed = {
            description = "Download of compressed copies of deferred apps";
            # Not a oneshot unit that stays active: every switch starts it again, because
            # each system contains other paths. The switch does not wait for it.
            wantedBy = [ "multi-user.target" ];
            # A socket cannot start once its service runs. A switch may start the service
            # first, and would then fail. This starts the socket before the service.
            wants = [ "deferred-apps-compressed.socket" ];
            after = [
              "deferred-apps-compressed.socket"
              "nix-daemon.socket"
              "network.target"
            ];
            # Any user can start it through the socket, which must not make it fail
            startLimitIntervalSec = 0;
            environment = {
              NIX_REMOTE = "daemon";
              HOME = "/tmp";
              NIX_SSL_CERT_FILE = config.security.pki.caBundle;
            }
            // config.networking.proxy.envVars;
            serviceConfig = import ./service-hardening.nix // {
              Type = "exec";
              NotifyAccess = "all";
              ExecStart = exe;
              User = user;
              Group = user;
              # Only root can read the original. Without the second line, a missing file would
              # be an error.
              LoadCredential = "netrc:${config.nix.settings.netrc-file or "/etc/nix/netrc"}";
              SetCredential = "netrc:#";
              Restart = "no";
              # Also the folders in it, before anything else can create them
              StateDirectory = map (name: baseNameOf stateDir + name) [
                ""
                "/nar"
                "/ready"
                "/roots"
              ];
              # An archive that needs too much memory to unpack is a bad one, and no reason to
              # stop
              OOMPolicy = "continue";
              # Nix starts threads for every processor
              TasksMax = 1024;
              # Unlike the other services, this one downloads by itself
              PrivateNetwork = false;
              RestrictAddressFamilies = "AF_UNIX AF_INET AF_INET6";
              Nice = 19;
              CPUSchedulingPolicy = "batch";
              IOSchedulingClass = "idle";
            };
          };
        };
      })
    ]
  );
}
