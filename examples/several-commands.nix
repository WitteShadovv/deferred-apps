# A package with more than one program.
#
# A package in `packages` gets one command. For android-tools that would be
# `android-tools`, which does not exist. So name each program here. Both share one
# download.
#
# For NixOS and Home Manager.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;

    extraApps = {
      adb = {
        package = pkgs.android-tools;
        exe = "adb";
        # No menu entry
        cliOnly = true;
      };
      fastboot = {
        package = pkgs.android-tools;
        exe = "fastboot";
        cliOnly = true;
      };
    };
  };
}
