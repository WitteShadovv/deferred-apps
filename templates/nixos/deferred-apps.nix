# Works with NixOS and with Home Manager.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;

    # Each app gets a menu entry and a command, and is downloaded when you first open
    # it. This is best for large apps you rarely open. If an app is already installed,
    # remove it from your other package lists.
    packages = with pkgs; [
      blender
      obs-studio
      gimp
    ];

    # The launchers have their own icons. `true` also installs the whole Papirus icon
    # theme, up to about 1 GB.
    iconTheme.enable = false;

    # Adds the `deferred-apps` command. `deferred-apps status` shows what is downloaded.
    # cli.enable = true;
  };
}
