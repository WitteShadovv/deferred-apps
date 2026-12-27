# Internal function tests
#
# Tests for helper functions and for the texts of errors.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) deferredAppsLib mkCheck mkChecks;
in
{
  # The name in the menu, made from the name of the app
  internal-display-name =
    let
      displayNameOf =
        pnameOverride:
        (deferredAppsLib.mkDeferredApp {
          package = pkgs.hello;
          inherit pnameOverride;
        }).deferred.displayName;
    in
    mkCheck "internal-display-name" (
      displayNameOf "git-crypt" == "Git Crypt"
      && displayNameOf "Already-Upper" == "Already Upper"
      && displayNameOf "a-b" == "A B"
      && displayNameOf "foo--bar" == "Foo  Bar"
    );

  # Licenses that nixpkgs combines with AND, OR and WITH are written out, because
  # older nixpkgs do not have these functions
  internal-unfree =
    let
      inherit (lib.licenses) mit unfree;
      combine = operator: licenses: {
        licenseType = "compound";
        inherit operator licenses;
      };
      isUnfree = license: deferredAppsLib.isDerivationUnfree { meta = { inherit license; }; };
    in
    mkChecks "internal-unfree" {
      "one license" = isUnfree unfree && !isUnfree mit;
      "no license" = !deferredAppsLib.isDerivationUnfree { };
      "several" =
        !isUnfree [
          mit
          mit
        ]
        && isUnfree [
          mit
          unfree
        ];
      "no attribute free" = !isUnfree { shortName = "own"; };
      "only a name" = !isUnfree "MIT";
      "AND" =
        isUnfree (
          combine "AND" [
            mit
            unfree
          ]
        )
        && isUnfree [
          mit
          (combine "AND" [ unfree ])
        ]
        && isUnfree (
          combine "AND" [
            mit
            (combine "OR" [ unfree ])
          ]
        );
      "OR" =
        !isUnfree (
          combine "OR" [
            mit
            unfree
          ]
        );
      "plus" = isUnfree {
        licenseType = "plus";
        operator = "+";
        license = unfree;
      };
      "WITH" =
        !isUnfree {
          licenseType = "exception";
          operator = "WITH";
          license = mit;
          exception = mit;
        };
    };

  # ===========================================================================
  # ERROR MESSAGES
  # ===========================================================================

  # tryEval cannot read an error, so these look at the texts
  internal-not-found-message =
    let
      names = lib.flip lib.genAttrs (_: { });
      inherit
        (import ../package.nix {
          inherit lib;
          pkgs =
            names [
              "blender"
              "gimp"
              "gimp3"
              "obs-cli"
              "obs-studio"
              "obscura"
              "vlc"
            ]
            // {
              # As in nixpkgs after a package was removed
              gimp2 = throw "'gimp2' has been removed";
              python313Packages = names [
                "numpy"
                "numba"
              ];
              tool = "not a set";
            };
        })
        notFoundMessage
        ;
      says = name: text: lib.elem text (lib.splitString "\n" (notFoundMessage name));
    in
    mkCheck "internal-not-found-message" (
      says "gimpp" "Similar names: gimp, gimp3"
      && says "GIMP" "Similar names: gimp"
      && says "obs" "Similar names: obs-cli, obscura, obs-studio"
      && says "vlcc" "Similar names: vlc"
      # Nested: only that set, or the name of the set
      && says "python313Packages.numpyy" "Similar names: python313Packages.numpy"
      && says "python313Package.numpy" "Similar names: python313Packages"
      && says "python313Packages.gimp" "Check the spelling."
      && says "tool.gimp" "Check the spelling."
      && says "nothing-like-it" "Check the spelling."
      && lib.hasPrefix "deferred-apps: Package 'gimpp' not found" (notFoundMessage "gimpp")
    );

  # The set of all packages, not a made-up one
  internal-not-found-nixpkgs = mkCheck "internal-not-found-nixpkgs" (
    lib.hasInfix "Similar names: blender\n" (deferredAppsLib.notFoundMessage "blendr")
    && lib.hasInfix "obs-studio" (deferredAppsLib.notFoundMessage "obs")
    && lib.hasInfix "kdePackages.kate" (deferredAppsLib.notFoundMessage "kdePackages.katee")
  );

  # The modules name their own options
  internal-unfree-message =
    let
      module = import ../package.nix {
        inherit pkgs lib;
        unfreeAdvice = "Module advice";
      };
    in
    mkCheck "internal-unfree-message" (
      lib.hasInfix "'spotify' is unfree. Set 'allowUnfree = true'" (
        deferredAppsLib.unfreeMessage "spotify"
      )
      && lib.hasSuffix "'spotify' is unfree. Module advice" (module.unfreeMessage "spotify")
    );
}
