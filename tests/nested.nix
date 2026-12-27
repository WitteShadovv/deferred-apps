# Nested package tests
#
# Tests for names with a dot, such as python313Packages.numpy.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    deferredAppsLib
    mkCheck
    mkLauncherCheck
    testShouldFail
    ;
  inherit (pkgs.python313Packages) numpy;
in
{
  nested-basic = mkLauncherCheck "nested-basic" [
    {
      args.pname = "python313Packages.numpy";
      # Without meta.mainProgram, the last part of the name is the program
      commands = [ (numpy.meta.mainProgram or "numpy") ];
      script = [
        ''PNAME="python313Packages.numpy"''
        ''FLAKE_REF="nixpkgs"''
      ];
      entry = [
        "Name=Python313Packages.numpy"
        "Comment=${numpy.meta.description}"
      ];
    }
    {
      args.pname = "kdePackages.kate";
      commands = [ "kate" ];
      script = [ ''EXE="kate"'' ];
      entry = [ "Icon=OUT/share/icons/kdePackages.kate.svg" ];
    }
  ];

  # ===========================================================================
  # COLLISION DETECTION WITH NESTED PACKAGES
  # ===========================================================================

  # Test: No collision between nested and top-level with different names
  collision-nested-none =
    let
      result = deferredAppsLib.detectTerminalCollisions [
        { pname = "hello"; }
        { pname = "python313Packages.numpy"; }
      ];
    in
    mkCheck "collision-nested-none" (result == null);

  # Test: Collision when nested package exe matches top-level
  collision-nested-detected =
    let
      result = deferredAppsLib.detectTerminalCollisions [
        {
          pname = "hello";
          exe = "conflict";
        }
        {
          pname = "python313Packages.numpy";
          exe = "conflict";
        }
      ];
    in
    mkCheck "collision-nested-detected" (result != null && lib.hasInfix "conflict" result);

  # Test: No collision when one nested package has createTerminalCommand = false
  collision-nested-disabled =
    let
      result = deferredAppsLib.detectTerminalCollisions [
        {
          pname = "app1";
          exe = "same";
        }
        {
          pname = "python313Packages.numpy";
          exe = "same";
          createTerminalCommand = false;
        }
      ];
    in
    mkCheck "collision-nested-disabled" (result == null);

  # ===========================================================================
  # NESTED PACKAGE VALIDATION ERRORS
  # ===========================================================================

  # Test: Nested package with invalid segment (starts with dash)
  error-nested-segment-dash = testShouldFail "error-nested-segment-dash" (
    deferredAppsLib.mkDeferredApp { pname = "python313Packages.-invalid"; }
  );

  # Test: Nested package with empty segment (double dot)
  error-nested-double-dot = testShouldFail "error-nested-double-dot" (
    deferredAppsLib.mkDeferredApp { pname = "python313Packages..numpy"; }
  );

  # Test: Nested package ending with dot
  error-nested-trailing-dot = testShouldFail "error-nested-trailing-dot" (
    deferredAppsLib.mkDeferredApp { pname = "python313Packages.numpy."; }
  );

  # Test: Nested package starting with dot
  error-nested-leading-dot = testShouldFail "error-nested-leading-dot" (
    deferredAppsLib.mkDeferredApp { pname = ".python313Packages.numpy"; }
  );

  # Test: Nonexistent nested package throws error
  error-nested-nonexistent = testShouldFail "error-nested-nonexistent" (
    deferredAppsLib.mkDeferredApp {
      pname = "python313Packages.thisPackageDoesNotExist12345";
    }
  );

  # Test: Nonexistent parent in nested path
  error-nested-nonexistent-parent = testShouldFail "error-nested-nonexistent-parent" (
    deferredAppsLib.mkDeferredApp {
      pname = "nonExistentPackageSet12345.somePackage";
    }
  );
}
