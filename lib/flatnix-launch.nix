# Evaluated by wrappers/flatnix.sh at every start, from its copy in the recipe.
#
# Input: ./recipe.json, written by ./flatnix-recipe.nix. No nixpkgs, no
# environment variables, no files outside the store.
#
# Result: a store path with the checked commands of the app, see
# ./flatnix-check.py. It exists only if the check passed.
let
  recipe = builtins.fromJSON (builtins.unsafeDiscardStringContext (builtins.readFile ./recipe.json));
  inherit (recipe) check;

  # The recipe refers to flatnix's tools, so this one input makes all of them
  # visible to the builders. Fails if this file is not in the store.
  self = builtins.storePath (toString ./.);
  app = map builtins.storePath recipe.appPaths;

  # flatnix's own derivation, with the downloaded app as input
  wrapper = derivation (
    recipe.wrapper
    // {
      deferredAppsRecipe = self;
      deferredAppsPackage = app;
    }
  );
in
derivation {
  inherit (check)
    name
    system
    exe
    launcher
    ;
  desktopId = if check.desktopId == null then "" else check.desktopId;
  builder = check.python;
  args = [
    "-I"
    "${self}/check.py"
  ];
  wrapperOutputs = map (o: wrapper.${o}) recipe.wrapper.outputs;
  preferLocalBuild = true;
  allowSubstitutes = false;
}
