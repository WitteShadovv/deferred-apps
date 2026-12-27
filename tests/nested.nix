# Nested package tests
#
# Tests for names with a dot, such as python313Packages.numpy.
#
{ pkgs, helpers }:

let
  inherit (helpers) mkLauncherCheck;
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
}
