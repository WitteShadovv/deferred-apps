# Shared test helpers for deferred-apps test suite
#
# This module provides common utilities used across all test files.
#
{
  pkgs,
  lib,
  self,
  system,
}:

let
  # Import the library for direct testing
  deferredAppsLib = import ../package.nix { inherit pkgs lib; };

  # ===========================================================================
  # NixOS Module Testing
  # ===========================================================================

  # Minimal NixOS config boilerplate for module tests
  minimalNixosConfig = {
    boot.loader.grub.enable = false;
    fileSystems."/".device = "none";
    fileSystems."/".fsType = "tmpfs";
    system.stateVersion = "25.11";
  };

  # Helper to create a NixOS evaluation with deferred-apps
  evalModule =
    config:
    lib.nixosSystem {
      inherit system;
      modules = [
        self.nixosModules.default
        minimalNixosConfig
        # The same packages for every system, instead of evaluating them each time
        { nixpkgs = { inherit pkgs; }; }
        config
      ];
    };

  # Helper to force evaluation of systemPackages (catches eval-time errors)
  # We use seq with length to force the list structure, and then map to force
  # the .name attribute of each package (which triggers most eval-time errors)
  # We can't use deepSeq because packages have circular references
  forceEvalPackages =
    eval:
    let
      pkgList = eval.config.environment.systemPackages;
      # Force the list by getting its length
      forcedLength = builtins.length pkgList;
      # Force each package's name attribute (this triggers most validation)
      forcedNames = map (pkg: pkg.name or "unnamed") pkgList;
    in
    builtins.seq forcedLength (builtins.seq (builtins.length forcedNames) true);

  # ===========================================================================
  # Home Manager Module Testing
  # ===========================================================================

  # The Home Manager that nixpkgs packages. A flake input would end up in the
  # lock files of all users; this follows the nixpkgs lock instead.
  homeManagerSource = builtins.fetchTarball {
    url = "https://github.com/nix-community/home-manager/archive/${pkgs.home-manager.src.rev}.tar.gz";
    sha256 = pkgs.home-manager.src.outputHash;
  };

  # Minimal Home Manager config boilerplate for module tests
  minimalHomeConfig = {
    home = {
      username = "testuser";
      homeDirectory = "/home/testuser";
      stateVersion = "25.11";
    };
  };

  # Helper to create a Home Manager evaluation with deferred-apps
  # Note: This creates a standalone evaluation without the full home-manager
  # infrastructure. It's sufficient for testing option evaluation and package
  # generation, but not for testing actual home activation.
  evalHomeModule = evalHomeModuleWith { };
  # specialArgs: for example the `osConfig` that Home Manager gives inside NixOS
  evalHomeModuleWith =
    specialArgs: config:
    lib.evalModules {
      modules = [
        self.homeManagerModules.default
        minimalHomeConfig
        config
        # Provide required Home Manager infrastructure stubs
        (
          { lib, ... }:
          {
            options = {
              home = {
                packages = lib.mkOption {
                  type = lib.types.listOf lib.types.package;
                  default = [ ];
                };
                sessionVariables = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                };
                username = lib.mkOption { type = lib.types.str; };
                homeDirectory = lib.mkOption { type = lib.types.str; };
                stateVersion = lib.mkOption { type = lib.types.str; };
              };
            };
          }
        )
      ];
      specialArgs = {
        inherit pkgs lib;
      }
      // specialArgs;
    };

  # Helper to force evaluation of home.packages (catches eval-time errors)
  forceEvalHomePackages =
    eval:
    let
      pkgList = eval.config.home.packages;
      forcedLength = builtins.length pkgList;
      forcedNames = map (pkg: pkg.name or "unnamed") pkgList;
    in
    builtins.seq forcedLength (builtins.seq (builtins.length forcedNames) true);

  # ===========================================================================
  # Generic Test Helpers
  # ===========================================================================

  # Helper to create a simple check derivation
  mkCheck =
    name: assertion:
    assert assertion;
    pkgs.runCommand "check-${name}" { } ''
      echo "Check passed: ${name}"
      touch $out
    '';

  # Several conditions in one check, each with a name for the error
  mkChecks =
    name: conditions:
    let
      failed = lib.attrNames (lib.filterAttrs (_: holds: !holds) conditions);
    in
    assert lib.assertMsg (failed == [ ]) "${name}: ${lib.concatStringsSep ", " failed}";
    mkCheck name true;

  # Helper to verify a derivation builds and has expected structure
  mkBuildCheck =
    name: drv: checks:
    pkgs.runCommand "check-${name}"
      {
        buildInputs = [ drv ];
        drvPath = drv;
      }
      ''
        echo "Checking: ${name}"
        ${checks}
        echo "All checks passed!"
        touch $out
      '';

  # Build launchers and look at what is in them. Each one is a set of:
  #   args: the arguments of mkDeferredApp
  #   commands: everything in bin, in the order of ls
  #   script: variables that the script must set, NAME="value"
  #   entry: lines of the desktop entry, with OUT for the path of the launcher
  mkLauncherCheck =
    name: cases:
    pkgs.runCommand "check-${name}" { } ''
      fail() { echo "FAIL: $1"; exit 1; }
      has() { grep -qxF -- "$2" "$1" || { cat "$1"; fail "no line: $2"; }; }
      ${lib.concatMapStrings (
        {
          args,
          commands,
          script ? [ ],
          entry ? [ ],
        }:
        let
          launcher = deferredAppsLib.mkDeferredApp args;
          inherit (launcher) deferred;
          lines = file: lib.concatMapStrings (line: "has ${file} ${lib.escapeShellArg line}\n");
        in
        ''
          launcher=${launcher}
          echo "Launcher: $launcher"
          script="$launcher/libexec/deferred-${deferred.name}"
          [ -x "$script" ] || fail "no script"
          ${lines "\"$script\"" (map (line: "_deferred_${line}") script)}
          ${
            if commands == [ ] then
              ''
                [ ! -e "$launcher/bin" ] || fail "has a command"
              ''
            else
              ''
                [ "$(ls "$launcher/bin" | tr '\n' ' ')" = "${toString commands} " ] || fail "commands: $(ls "$launcher/bin")"
                for command in "$launcher"/bin/*; do
                  [ "$(readlink "$command")" = "$script" ] || fail "$command is another program"
                done
              ''
          }
          ${
            if deferred.cliOnly then
              ''
                [ ! -e "$launcher/share/applications" ] || fail "has a desktop entry"
                [ ! -e "$launcher/share/icons" ] || fail "has an icon"
              ''
            else
              ''
                [ "$(ls "$launcher/share/applications")" = "${deferred.desktopId}" ] || fail "other desktop entries"
                sed "s|$launcher|OUT|g" "$launcher/share/applications/${deferred.desktopId}" > entry
                ${lines "entry" entry}
                icon=$(sed -n 's|^Icon=OUT/||p' entry)
                [ -z "$icon" ] || [ -f "$launcher/$icon" ] || fail "no icon file"
              ''
          }
        ''
      ) cases}
      touch $out
    '';

  # Helper to test that an expression fails when evaluated
  # This forces drvPath evaluation which triggers most validation errors
  testShouldFail =
    name: expr:
    let
      # Force drvPath specifically - this triggers requirePackage and assertions
      forced = builtins.tryEval (builtins.deepSeq expr.drvPath expr.drvPath);
    in
    mkCheck name (!forced.success);

  # Helper to test that a LIST-producing expression fails
  # For functions like mkDeferredApps that return lists
  testListShouldFail =
    name: expr:
    let
      # Force evaluation of the list and all derivation paths within
      forcedList = builtins.tryEval (
        builtins.deepSeq (map (d: d.drvPath) expr) (map (d: d.drvPath) expr)
      );
    in
    mkCheck name (!forcedList.success);

  # Helper to verify mkCheck itself works (meta-test)
  # This validates that our test infrastructure is sound using tryEval
  # to verify both that true passes and false fails at evaluation time
  mkCheckValidator =
    name:
    let
      # Test that true assertion succeeds
      trueResult = builtins.tryEval (mkCheck "validator-true" true);
      # Test that false assertion fails (the assert should throw)
      falseResult = builtins.tryEval (mkCheck "validator-false" false);
      # Infrastructure is valid if true succeeds AND false fails
      infrastructureValid = trueResult.success && !falseResult.success;
    in
    mkCheck name infrastructureValid;

  # ===========================================================================
  # Closure Size Testing
  # ===========================================================================

  # Helper to verify a derivation's runtime closure meets expectations.
  # Uses exportReferencesGraph to analyze closure at build time.
  #
  # Arguments:
  #   name: Test name
  #   drv: The derivation to check
  #   checks: An attrset with optional checks:
  #     - maxPaths: Maximum number of store paths allowed in closure (default: no limit)
  #     - forbiddenPatterns: List of patterns that must NOT appear in closure paths
  #     - requiredPatterns: List of patterns that MUST appear in at least one closure path
  #
  # Example:
  #   mkClosureCheck "my-test" myDrv {
  #     maxPaths = 5;
  #     forbiddenPatterns = [ "papirus" ".drv$" ];
  #   }
  #
  mkClosureCheck =
    name: drv: checks:
    let
      maxPaths = checks.maxPaths or null;
      forbiddenPatterns = checks.forbiddenPatterns or [ ];
      requiredPatterns = checks.requiredPatterns or [ ];

      # Build the check script
      maxPathsCheck =
        if maxPaths != null then
          ''
            path_count=$(grep "^/nix/store" closure | sort -u | wc -l)
            if [ "$path_count" -gt ${toString maxPaths} ]; then
              echo "FAIL: Closure has $path_count paths, expected at most ${toString maxPaths}"
              echo "Paths in closure:"
              grep "^/nix/store" closure | sort -u
              exit 1
            fi
            echo "OK: Closure has $path_count paths (max: ${toString maxPaths})"
          ''
        else
          "";

      forbiddenChecks = lib.concatMapStrings (pattern: ''
        if grep -qE "${pattern}" closure; then
          echo "FAIL: Closure contains forbidden pattern '${pattern}'"
          echo "Matching paths:"
          grep -E "${pattern}" closure || true
          exit 1
        fi
        echo "OK: No paths match forbidden pattern '${pattern}'"
      '') forbiddenPatterns;

      requiredChecks = lib.concatMapStrings (pattern: ''
        if ! grep -qE "${pattern}" closure; then
          echo "FAIL: Closure missing required pattern '${pattern}'"
          exit 1
        fi
        echo "OK: Found required pattern '${pattern}'"
      '') requiredPatterns;

    in
    pkgs.runCommand "check-${name}"
      {
        exportReferencesGraph = [
          "closure"
          drv
        ];
      }
      ''
        echo "Checking closure for: ${name}"
        echo ""

        ${maxPathsCheck}
        ${forbiddenChecks}
        ${requiredChecks}

        echo ""
        echo "All closure checks passed!"
        touch $out
      '';

in
{
  inherit
    # Library
    deferredAppsLib
    # NixOS helpers
    minimalNixosConfig
    evalModule
    forceEvalPackages
    # Home Manager helpers
    homeManagerSource
    minimalHomeConfig
    evalHomeModule
    evalHomeModuleWith
    forceEvalHomePackages
    # Generic helpers
    mkCheck
    mkChecks
    mkBuildCheck
    mkLauncherCheck
    testShouldFail
    testListShouldFail
    mkCheckValidator
    # Closure testing
    mkClosureCheck
    ;
}
