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

  # Turn this on if you do not use NixOS. The desktop then finds the menu entries after
  # you log out and in. Graphics apps may also need Home Manager's GPU setup.
  # targets.genericLinux.enable = true;
}
