# Works in a NixOS and in a Home Manager configuration; the options are the same.
{ pkgs, ... }:
{
  programs.deferredApps = {
    enable = true;

    # These get a menu entry, an icon and a command now. Each app is downloaded
    # the first time you open it, so that launch needs a network and has to wait
    # for the whole download.
    #
    # Good candidates are large apps you rarely open. Install what you use every
    # week, or need offline, the normal way. If an app is already installed,
    # remove it from your other package lists, or it is still downloaded there.
    packages = with pkgs; [
      blender
      obs-studio
      gimp
    ];

    # The launchers have their own icons. `true` would also install the
    # whole Papirus icon theme, up to about 1 GB.
    iconTheme.enable = false;

    # For the `deferred-apps` command. `deferred-apps status` shows what is downloaded,
    # `deferred-apps doctor` looks for problems.
    # cli.enable = true;
  };
}
