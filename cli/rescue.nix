# Used by "deferred-apps rescue": the same configuration with a launcher in place of
# one package
#
# The command passes this function to `nix eval --apply`, so it works on a finished
# configuration from the outside and in pure evaluation. Nothing here is an option.
#
{
  # "nixos" or "home-manager"
  kind,
  # The recipe of the package to replace. null: only describe the configuration.
  drvPath ? null,
  # package.nix and what it needs, for a configuration without our module
  source ? null,
}:

# An element of nixosConfigurations or homeConfigurations
machine:

let
  inherit (machine) config pkgs;
  inherit (pkgs) lib;

  drvOf = package: builtins.unsafeDiscardStringContext (package.drvPath or "");

  buildOf =
    result:
    drvOf (if kind == "nixos" then result.config.system.build.toplevel else result.activationPackage);

  # Every list of installed packages. Our module can be set below `module`.
  places =
    if kind == "nixos" then
      [
        {
          label = "the system";
          option = [
            "environment"
            "systemPackages"
          ];
          module = [ ];
        }
      ]
      ++ map (user: {
        label = "the user ${user}";
        option = [
          "users"
          "users"
          user
          "packages"
        ];
        module = [ ];
      }) (lib.attrNames config.users.users or { })
      ++ map (user: {
        label = "Home Manager of ${user}";
        option = [
          "home-manager"
          "users"
          user
          "home"
          "packages"
        ];
        module = [
          "home-manager"
          "users"
          user
        ];
      }) (lib.attrNames config.home-manager.users or { })
    else
      [
        {
          label = "Home Manager";
          option = [
            "home"
            "packages"
          ];
          module = [ ];
        }
      ];

  packagesIn = place: lib.attrByPath place.option [ ] config;
  isTarget = package: drvOf package == drvPath;
  affected = lib.filter (place: lib.any isTarget (packagesIn place)) places;
  target = lib.findFirst isTarget (throw "the package is not installed") (
    lib.concatMap packagesIn affected
  );
  launcherNames = [
    ownLauncher.name
    "deferred-${lib.getName target}" # Without the version, as in v0.3.0
  ];

  hasModule =
    place:
    lib.attrByPath (
      place.module
      ++ [
        "programs"
        "deferredApps"
        "enable"
      ]
    ) false config;

  # The configuration with the package in the list of our module
  withTarget =
    place:
    machine.extendModules {
      modules = [
        (lib.setAttrByPath (
          place.module
          ++ [
            "programs"
            "deferredApps"
            "packages"
          ]
        ) [ target ])
      ];
    };

  # The .drv files that the module keeps for keepDrv
  recipesOption =
    place:
    place.module
    ++ [
      "programs"
      "deferredApps"
      "recipes"
    ];
  recipesIn = place: result: lib.attrByPath (recipesOption place) [ ] result.config;

  # The launcher that this configuration would make, with all its settings
  launcherFromModule =
    place:
    let
      extended = withTarget place;
      installed =
        if kind == "nixos" && place.module == [ ] then
          extended.config.environment.systemPackages
        else
          lib.attrByPath (
            place.module
            ++ [
              "home"
              "packages"
            ]
          ) [ ] extended.config;
    in
    lib.findFirst (
      package: lib.elem (package.name or "") launcherNames
    ) (throw "the deferred-apps module made no launcher") installed;

  ownLibrary = import "${source}/package.nix" {
    inherit pkgs lib;
    # The icon theme would be a large download
    resolveIcons = false;
  };
  # Where the system or the Home Manager generation can keep a recipe itself. In the
  # profile it would break programs that export its closure, such as nixos-selinux.
  extraDependencies = [
    (if kind == "nixos" then "system" else "home")
    "extraDependencies"
  ];
  canKeep = lib.hasAttrByPath extraDependencies (machine.options or { });
  ownLauncher = ownLibrary.mkDeferredApp {
    package = target;
    recipeInLauncher = !canKeep;
  };

  replaceIn =
    place:
    let
      launchers =
        if hasModule place then
          [ (launcherFromModule place) ]
        else
          [
            ownLauncher
            pkgs.libnotify # Its messages
          ];
    in
    # Wins over lib.mkForce in the configuration, too
    lib.setAttrByPath place.option (
      lib.mkOverride 5 (lib.filter (package: !isTarget package) (packagesIn place) ++ launchers)
    );

  # The launcher only names the recipe, so the configuration has to keep it
  recipesFor =
    place:
    let
      added = lib.subtractLists (recipesIn place machine) (recipesIn place (withTarget place));
    in
    if hasModule place then
      lib.optional (added != [ ]) (lib.setAttrByPath (recipesOption place) added)
    else
      lib.optional (canKeep && ownLibrary.keepsRecipe "unfree" target) (
        lib.setAttrByPath extraDependencies [ (ownLibrary.recipeOf target) ]
      );

  replaced = machine.extendModules {
    modules =
      map replaceIn affected
      ++ lib.concatMap recipesFor affected
      ++ lib.optional (kind == "nixos") {
        environment.pathsToLink = [
          "/share/applications"
          "/share/icons"
          "/share/deferred-apps"
        ];
      };
  };
in
if drvPath != null then
  {
    build = buildOf replaced;
    original = buildOf machine;
    machine = replaced; # For the tests
  }
else
  {
    build = buildOf machine;
    original = buildOf machine;
    packages = lib.concatMap (
      place:
      map
        (package: {
          name = lib.getName package;
          drvPath = drvOf package;
          program = package.meta.mainProgram or null;
          place = place.label;
        })
        (
          # A profile of Home Manager is a package of the user as well
          lib.filter (package: package ? drvPath && lib.getName package != "home-manager-path") (
            packagesIn place
          )
        )
    ) places;
  }
