# Batch function tests
#
# Tests for the functions that make several launchers at once.
#
{ pkgs, helpers }:

let
  inherit (helpers) deferredAppsLib mkChecks;
  inherit (deferredAppsLib) mkDeferredApp;
in
{
  # They give the same launchers as mkDeferredApp for each app
  batch-functions =
    let
      same = launchers: apps: map (l: l.drvPath) launchers == map (app: (mkDeferredApp app).drvPath) apps;
      names = [
        "hello"
        "python313Packages.numpy"
        "haskellPackages.pandoc"
      ];
      flakeRef = "github:NixOS/nixpkgs/nixos-25.11";
      packages = [
        pkgs.hello
        pkgs.cowsay
      ];
      mixed = [
        { pname = "hello"; }
        {
          pname = "cowsay";
          createTerminalCommand = false;
        }
        {
          package = pkgs.tree;
          exe = "custom-tree";
        }
      ];
    in
    mkChecks "batch-functions" {
      mkDeferredApps = same (deferredAppsLib.mkDeferredApps names) (
        map (pname: { inherit pname; }) names
      );
      mkDeferredAppsFrom = same (deferredAppsLib.mkDeferredAppsFrom flakeRef names) (
        map (pname: { inherit pname flakeRef; }) names
      );
      mkDeferredPackages = same (deferredAppsLib.mkDeferredPackages packages) (
        map (package: { inherit package; }) packages
      );
      mkDeferredAppsAdvanced = same (deferredAppsLib.mkDeferredAppsAdvanced mixed) mixed;
    };
}
