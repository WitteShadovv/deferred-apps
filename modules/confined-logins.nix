# Deferred Apps - Warning for confined SELinux logins (NixOS only)
#
# With the module of nixos-selinux, logins mapped to a confined SELinux user may
# not use the Nix daemon by default. Their deferred apps then appear in the
# launcher but cannot be downloaded. Tell the administrator at rebuild time.
#
# Needs ./system-fetch.nix for the list of apps in package mode.
#
# Does nothing without nixos-selinux: its options are only read if they exist.
{
  config,
  options,
  lib,
  ...
}:

let
  cfg = config.programs.deferredApps;

  hasSelinuxModule =
    options ? security.selinux.enable
    && options ? security.selinux.logins
    && options ? security.selinux.nixForConfinedLogins;

  confined = lib.attrNames (
    lib.filterAttrs (_: selinuxUser: selinuxUser != "unconfined_u") config.security.selinux.logins
  );

  # The policy in ./system-fetch.nix lets only these connect to the service
  served = lib.filter (
    login:
    lib.elem config.security.selinux.logins.${login} [
      "user_u"
      "staff_u"
    ]
  ) confined;
  notServed = lib.subtractLists served confined;

  # Preloaded apps need no download
  notPreloaded = lib.subtractLists (cfg.preload or [ ]);
  byPackage = notPreloaded (lib.attrNames cfg.systemFetch.registry);
  byName = notPreloaded (
    lib.subtractLists (lib.attrNames cfg.systemFetch.registry) (
      lib.unique (cfg.apps ++ cfg.cliApps ++ lib.attrNames cfg.extraApps)
    )
  );

  # Apps that a confined login has no way to download
  uncovered = byName != [ ] || (byPackage != [ ] && (!cfg.systemFetch.enable || notServed != [ ]));

  list = lib.concatStringsSep ", ";

  preload =
    if options ? programs.deferredApps.preload then
      "programs.deferredApps.preload"
    else
      "environment.systemPackages instead of programs.deferredApps";
in
{
  options.programs.deferredApps.silenceConfinedLoginWarning = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Whether to silence the warning that confined SELinux logins cannot download
      deferred apps, for example because these users do not need them.
    '';
  };

  config = lib.optionalAttrs hasSelinuxModule {
    warnings =
      lib.mkIf
        (
          cfg.enable
          && !cfg.silenceConfinedLoginWarning
          && config.security.selinux.enable
          && !config.security.selinux.nixForConfinedLogins
          && confined != [ ]
          && uncovered
        )
        [
          (lib.concatStringsSep "\n" (
            [
              "deferred-apps: These logins are confined by SELinux (security.selinux.logins) and may not use the Nix daemon, so they cannot download deferred apps: ${list confined}."
            ]
            ++ lib.optional (
              cfg.systemFetch.enable && byName != [ ]
            ) "The fetch service does not cover apps given by name (apps, cliApps): ${list byName}."
            ++
              lib.optional (notServed != [ ])
                "The fetch service (systemFetch) only serves user_u and staff_u, not these logins: ${list notServed}."
            ++ [
              "Remedies, the first is the simplest:"
              "  1. Preload what these users need, so that it is installed with the system: ${preload}."
            ]
            ++ lib.optionals (served != [ ]) [
              "  2. For ${list served}: list the apps as packages (packages, cliPackages or extraApps.<name>.package) and set programs.deferredApps.systemFetch.enable = true."
              "security.selinux.nixForConfinedLogins = true would also work for them, but it undoes much of the confinement."
            ]
            ++ [
              "If these users do not need the apps, set programs.deferredApps.silenceConfinedLoginWarning = true."
            ]
          ))
        ];
  };
}
