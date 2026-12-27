# Deferred Apps - Comprehensive Test Suite
#
# This is the main entry point that combines all test modules.
# Tests are organized into logical categories for maintainability.
#
# Run with: nix flake check
#
# Test Categories:
#   internal     - Internal function tests (capitalize, isDerivationUnfree)
#   library      - mkDeferredApp parameter tests (pname mode)
#   package-mode - mkDeferredApp with direct package references
#   batch        - mkDeferredApps, mkDeferredAppsFrom, mkDeferredAppsAdvanced
#   collision    - Terminal command collision detection
#   module       - NixOS module integration tests
#   home-manager - Home Manager module integration tests
#   nested       - Nested package support (python313Packages.numpy, etc.)
#   error        - Error case validation
#   compat       - default.nix compatibility tests (structure only)
#   wrapper      - Wrapper scripts run against fake nix commands, and shellcheck
#   wrapper-output - Manifest, desktop entry, icon and commands of a wrapper
#   app-set      - How the module combines its lists, extraApps and global settings
#   cli          - The "deferred-apps" command, with fake nix commands and a real Nix
#   cli-savings  - "deferred-apps savings", on a small made-up profile
#   cli-rescue   - "deferred-apps rescue", on made-up configurations and real NixOS ones
#   deferred-paths - Folders that download themselves
#   keep-compressed - Compressed copies of apps
#   search       - The app search and its option
#   keep-recipes - Where the modules keep the .drv files of keepDrv
#   templates    - Files in ./templates and ./examples
#
# Not covered by `nix flake check`: launches on a running system, see the VM tests in
# tests/vm, dialogs and notifications on a real desktop, and unfree packages with a
# real Nix. TESTING.md explains what to check by hand.
#
{
  pkgs,
  lib,
  self,
  system,
}:

let
  # Import shared test helpers
  helpers = import ./lib.nix {
    inherit
      pkgs
      lib
      self
      system
      ;
  };

  # Import all test modules
  internalTests = import ./internal.nix { inherit pkgs lib helpers; };
  libraryTests = import ./library.nix { inherit pkgs lib helpers; };
  packageModeTests = import ./package-mode.nix { inherit pkgs lib helpers; };
  batchTests = import ./batch.nix { inherit pkgs helpers; };
  collisionTests = import ./collision.nix { inherit pkgs lib helpers; };
  moduleTests = import ./module.nix {
    inherit
      pkgs
      lib
      self
      helpers
      ;
  };
  homeManagerTests = import ./home-manager.nix { inherit pkgs lib helpers; };
  nestedTests = import ./nested.nix { inherit pkgs helpers; };
  errorTests = import ./error.nix { inherit pkgs self; };
  compatTests = import ./compat.nix { inherit pkgs; };
  cliModeTests = import ./cli-mode.nix { inherit helpers pkgs; };
  wrapperTests = import ./wrapper.nix { inherit pkgs lib helpers; };
  wrapperOutputTests = import ./wrapper-output.nix { inherit pkgs lib helpers; };
  appSetTests = import ./app-set.nix {
    inherit
      pkgs
      lib
      self
      helpers
      ;
  };
  cliTests = import ./cli.nix { inherit pkgs helpers; };
  cliSavingsTests = import ./cli-savings.nix {
    inherit
      pkgs
      self
      system
      helpers
      ;
  };
  cliRescueTests = import ./cli-rescue.nix {
    inherit
      pkgs
      lib
      self
      helpers
      ;
  };
  flatnixTests = import ./flatnix-recipe.nix { inherit pkgs lib helpers; };
  systemFetchTests = import ./system-fetch.nix { inherit pkgs lib helpers; };
  keepCompressedTests = import ./keep-compressed.nix { inherit pkgs lib helpers; };
  keepRecipesTests = import ./keep-recipes.nix {
    inherit
      pkgs
      lib
      self
      helpers
      ;
  };
  deferredPathsTests = import ./deferred-paths.nix { inherit pkgs lib helpers; };
  searchTests = import ./search.nix { inherit pkgs lib helpers; };
  openWithTests = import ./open-with.nix { inherit pkgs lib helpers; };
  templateTests = import ./templates.nix {
    inherit
      pkgs
      lib
      self
      system
      helpers
      ;
  };

  # The checks that run a real Nix, also with the newest one and with Lix: launchers and
  # the command read what Nix prints
  otherNixTests =
    lib.concatMapAttrs
      (
        variant: nix:
        let
          args = {
            inherit helpers;
            pkgs = pkgs // {
              inherit nix;
            };
          };
          tests = import ./wrapper.nix (args // { inherit lib; }) // import ./cli.nix args;
        in
        lib.mapAttrs' (name: lib.nameValuePair "${name}-${variant}") {
          inherit (tests) wrapper-real-nix wrapper-real-nix-broken-cache cli-real-nix;
        }
      )
      {
        inherit (pkgs.nixVersions) latest;
        inherit (pkgs.lixPackageSets.latest) lix;
      };

  # Meta test for infrastructure validation
in
{
  meta-test-infrastructure = helpers.mkCheckValidator "test-infrastructure";
}
# Combine all test modules
// internalTests
// libraryTests
// packageModeTests
// batchTests
// collisionTests
// moduleTests
// homeManagerTests
// nestedTests
// errorTests
// compatTests
// cliModeTests
// wrapperTests
// wrapperOutputTests
// appSetTests
// cliTests
// otherNixTests
// cliSavingsTests
// cliRescueTests
// flatnixTests
// systemFetchTests
// deferredPathsTests
// keepCompressedTests
// searchTests
// openWithTests
// keepRecipesTests
// templateTests
