# Deferred Apps - Compressed Copies (NixOS only, opt-in)
#
# programs.deferredApps.keepCompressed = [ "gimp" ] keeps the package of an app on disk
# as the archives that a binary cache serves. The first launch unpacks them instead of
# downloading, so it works without a network.
#
#   deferred-apps-compressed.service   downloads the archives after a switch and at
#                                      boot, see ../wrappers/keep-compressed.sh
#   nix.settings.trusted-substituters  lets the launchers of ordinary users name the
#                                      archives as a source. Nix does not ask this
#                                      source by itself, so nothing else changes, and
#                                      it checks the signatures as for a download
#
# The service runs as root like the Nix daemon: only root may write to the archives, add
# GC roots for paths of the system, and read the passwords of private binary caches.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.deferredApps;
  inherit (cfg.compressedCopies) dir apps;
  rootsDir = "/nix/var/nix/gcroots/deferred-apps-compressed";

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
          pkgs.gawk
          pkgs.gnused
        ]
      }
      ${lib.toShellVars {
        TABLE = "${table}";
        DIR = dir;
        ROOTS_DIR = rootsDir;
        SYSTEM = "/run/current-system";
        STORE = builtins.storeDir;
        RETRY_AFTER = 15;
      }}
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
        Experimental. Names of apps to keep on disk as compressed archives, so that
        their first launch unpacks them instead of downloading them and works
        without a network.

        A service downloads the archives after the rebuild, without what the system
        already contains. This needs a package that a binary cache has with a
        trusted signature, so it does not work for apps that are only configured by
        name, for most unfree packages and for those built on this computer.

        An app that was started takes the space of a normal installation in addition
        to its archives, until it is garbage collected.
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
      # the directories do not exist.
      (lib.mkIf (apps == [ ]) {
        systemd.tmpfiles.rules = [
          "R ${dir}"
          "R ${rootsDir}"
        ];
      })
      (lib.mkIf (apps != [ ]) {
        assertions = [
          {
            assertion = config.nix.enable;
            message = "deferred-apps: keepCompressed needs the Nix daemon (nix.enable = true).";
          }
        ];

        nix.settings.trusted-substituters = [ "file://${dir}" ];

        systemd.services.deferred-apps-compressed = {
          description = "Download of compressed copies of deferred apps";
          # Not a oneshot unit that stays active: every switch starts it again, because
          # each system contains other paths. The switch does not wait for it.
          wantedBy = [ "multi-user.target" ];
          after = [
            "nix-daemon.socket"
            "network.target"
          ];
          environment = {
            NIX_REMOTE = "daemon";
            HOME = "/tmp";
            NIX_SSL_CERT_FILE = config.security.pki.caBundle;
          }
          // config.networking.proxy.envVars;
          serviceConfig = import ./service-hardening.nix // {
            Type = "exec";
            NotifyAccess = "all";
            ExecStart = "${script}/libexec/deferred-apps-keep-compressed";
            Restart = "no";
            StateDirectory = baseNameOf dir;
            # Not only its own directory, which may not exist yet
            ReadWritePaths = [ (dirOf rootsDir) ];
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
      })
    ]
  );
}
