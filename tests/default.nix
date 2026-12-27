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

  # Gives each file the arguments that it names
  load =
    file:
    let
      tests = import file;
    in
    tests (
      builtins.intersectAttrs (builtins.functionArgs tests) {
        inherit
          pkgs
          lib
          self
          system
          helpers
          ;
      }
    );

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
          tests = import ./wrapper (args // { inherit lib; }) // import ./cli.nix args;
        in
        lib.mapAttrs' (name: lib.nameValuePair "${name}-${variant}") {
          inherit (tests) wrapper-real-nix wrapper-real-nix-broken-cache cli-real-nix;
        }
      )
      {
        inherit (pkgs.nixVersions) latest;
        inherit (pkgs.lixPackageSets.latest) lix;
      };
in
# The same name in two files is an error
lib.foldl' lib.attrsets.unionOfDisjoint
  {
    meta-test-infrastructure = helpers.mkCheckValidator "test-infrastructure";
  }
  (
    [ otherNixTests ]
    ++ map load [
      ./internal.nix
      ./library.nix
      ./package-mode.nix
      ./batch.nix
      ./collision.nix
      ./module.nix
      ./home-manager.nix
      ./nested.nix
      ./error.nix
      ./cli-mode.nix
      ./wrapper
      ./wrapper-output.nix
      ./app-set.nix
      ./cli.nix
      ./cli-savings.nix
      ./cli-rescue.nix
      ./flatnix-recipe.nix
      ./system-fetch.nix
      ./deferred-paths.nix
      ./keep-compressed.nix
      ./search.nix
      ./open-with.nix
      ./keep-recipes.nix
      ./templates.nix
    ]
  )
