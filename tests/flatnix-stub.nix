# A stand-in for flatnix with just what the integration touches, so that the
# main test suite does not need flatnix. The real one is tested in ./flatnix.
#
# Nothing here is ever sandboxed or built.
{ pkgs, lib }:

rec {
  # Like lib/wrapPackage.nix of flatnix: a raw derivation whose `flatnix`
  # attribute is the spec, and which depends on the package.
  wrap =
    {
      spec ? { },
      extra ? { },
    }:
    package:
    let
      flatnixSpec = {
        specVersion = 1;
        package = {
          inherit (package) name;
          # The selected output and those that a profile would install
          outputs = lib.genAttrs (lib.unique (
            [ (package.outputName or "out") ] ++ package.meta.outputsToInstall or [ ]
          )) (output: "${package.${output}}");
        };
        launcher = "${pkgs.bash}/bin/stub-flatnix-run";
        fhsEnv = null;
        propagated = [ ];
        profileDefaults.tools.nixStore = "/run/current-system/sw/bin/nix-store";
      }
      // spec;
    in
    derivation {
      inherit (package) name;
      system = pkgs.stdenv.hostPlatform.system;
      builder = "${pkgs.bash}/bin/bash";
      args = [ "wrap" ];
      outputs = [ "out" ];
      __structuredAttrs = true;
      exportReferencesGraph.closure = [
        "${package}"
        "${pkgs.bash}"
      ];
      flatnix = flatnixSpec;
    }
    // {
      inherit flatnixSpec;
      flatnixWrapped = true;
      unwrapped = package;
      outputSpecified = false;
      meta = package.meta or { };
    }
    // extra;

  # What `security.flatnix.imperativeRun.enable` installs
  command = pkgs.writeShellScriptBin "flatnix" "exit 1" // {
    flatnixSkip = true;
  };

  # target: "nixos" or "home-manager"
  module = moduleWith { };
  # Before flatnix had `flatnix run`
  oldModule = moduleWith { hasRun = false; };

  moduleWith =
    {
      hasRun ? true,
    }:
    target:
    { config, ... }:
    let
      cfg = config.security.flatnix;
      wrapPackage =
        p:
        if
          !lib.isDerivation p
          || lib.elem (lib.getName p) cfg.exclude
          || p.flatnixWrapped or false
          || p.flatnixSkip or false
        then
          p
        else
          wrap { } p;
      apply = map (if cfg.enable then wrapPackage else lib.id);
    in
    {
      options = {
        security.flatnix = {
          enable = lib.mkEnableOption "the flatnix stub";
          exclude = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          wrapPackage = lib.mkOption {
            type = lib.types.raw;
            readOnly = true;
            default = wrapPackage;
          };
        }
        // lib.optionalAttrs hasRun {
          imperativeRun.enable = lib.mkEnableOption "the command `flatnix run`";
        };
      }
      // (
        if target == "nixos" then
          { environment.systemPackages = lib.mkOption { inherit apply; }; }
        else
          { home.packages = lib.mkOption { inherit apply; }; }
      );
    };
}
