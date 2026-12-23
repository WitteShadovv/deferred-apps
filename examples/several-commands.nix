# Situation: a package with more than one program. You flash a phone once a year
# and want `adb` and `fastboot` to be there when you do.
#
# A package in `packages` gets a single command. For android-tools that would be
# `android-tools`, which does not exist. So name each program. Both commands
# share one download.
#
# If you only want to try a command once, `nix shell nixpkgs#android-tools` or
# comma need no configuration.
#
# For NixOS and Home Manager.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;
    iconTheme.enable = false;

    extraApps = {
      adb = {
        package = pkgs.android-tools;
        exe = "adb";
        # Without this, both get a menu entry too, without an icon. Needs v0.4.0,
        # which is not released yet.
        # cliOnly = true;
      };
      fastboot = {
        package = pkgs.android-tools;
        exe = "fastboot";
        # cliOnly = true;
      };
    };
  };
}
