# Keeps the .drv files of `keepDrv`, for NixOS and Home Manager
#
# Nix cannot export a closure with a .drv file unless everything that it builds is
# there, too. nixos-selinux exports /etc and the system profile, so neither may refer
# to a recipe. Only the system itself does, or the Home Manager generation.
{ target }:

{
  config,
  options,
  lib,
  ...
}@moduleArgs:

let
  cfg = config.programs.deferredApps;

  # Home Manager as a part of NixOS is in /etc. The NixOS module takes its recipes.
  # A standalone Home Manager can have an osConfig, too, but NixOS does not know it.
  nixos =
    if target == "home-manager" && config.submoduleSupport.enable or false then
      moduleArgs.osConfig or { }
    else
      { };
  nixosKeepsThem = nixos.programs.deferredApps or { } ? recipes;

  recipesOfUser =
    user:
    user.programs.deferredApps.recipes or [ ]
    ++ lib.concatMap (special: special.configuration.programs.deferredApps.recipes or [ ]) (
      lib.attrValues (user.specialisation or { })
    );

  # `nixos-rebuild build-vm` and the NixOS tests export the whole system, so these
  # machines cannot have the recipes. Only they have this option.
  isVm = options ? virtualisation.additionalPaths || nixos.virtualisation or { } ? additionalPaths;
in
{
  options.programs.deferredApps = {
    recipes = lib.mkOption {
      type = lib.types.listOf lib.types.pathInStore;
      internal = true;
      default = [ ];
      description = "The `.drv` files to keep.";
    };

    keepsRecipes = lib.mkOption {
      type = lib.types.bool;
      internal = true;
      readOnly = true;
      # Not in an old Home Manager. Then the launchers refer to their recipes.
      default = target == "nixos" || nixosKeepsThem || isVm || options ? home.extraDependencies;
      description = "Whether the launchers can leave `recipes` to this module.";
    };
  };

  config =
    if target == "nixos" then
      {
        # Also if only users of Home Manager have deferred apps
        system.extraDependencies = lib.mkIf (!isVm) (
          lib.unique (
            cfg.recipes ++ lib.concatMap recipesOfUser (lib.attrValues (config.home-manager.users or { }))
          )
        );
      }
    else
      lib.optionalAttrs (options ? home.extraDependencies) {
        home.extraDependencies = lib.mkIf (!nixosKeepsThem && !isVm) (lib.unique cfg.recipes);
      };
}
