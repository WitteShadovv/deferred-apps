# If you already have a home.nix, use that one instead.
{
  home = {
    username = "myuser";
    homeDirectory = "/home/myuser";

    # The Home Manager release you started with. Keep your existing value.
    stateVersion = "26.11";
  };

  # Installs the `home-manager` command.
  programs.home-manager.enable = true;

  # On a distribution other than NixOS, turn this on. It adds your Nix profile to
  # the directories where the desktop looks for menu entries. Log out and in
  # afterwards. Deferred Apps has not been tested outside NixOS; graphics apps
  # may also need Home Manager's GPU setup.
  # targets.genericLinux.enable = true;
}
