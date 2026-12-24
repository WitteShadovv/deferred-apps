# The plain Xfce desktop of the demo. What the demo is about is in apps.nix.
{
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  # A window frame that is only a thin line, instead of a thick white one.
  frame = pkgs.runCommand "demo-window-frame" { } ''
    theme=$out/share/themes/Demo
    mkdir -p "$theme"
    cp -r --no-preserve=mode ${pkgs.xfwm4 or pkgs.xfce.xfwm4}/share/themes/Default-xhdpi/xfwm4 "$theme"
    cd "$theme/xfwm4"
    for part in left right bottom bottom-left bottom-right; do
      for state in active inactive; do
        rm -f "$part-$state.png"
        printf '%s\n' '/* XPM */' 'static char *line[] = {' \
          '"2 2 1 1",' '". c #0d2b28",' '"..",' '".."};' >"$part-$state.xpm"
      done
    done
  '';
in
{
  imports = [
    "${modulesPath}/virtualisation/qemu-vm.nix"
    "${modulesPath}/profiles/minimal.nix"
  ];

  networking.hostName = "demo";
  time.timeZone = "UTC";
  users.users.demo = {
    isNormalUser = true;
    uid = 1000;
    password = "demo";
    extraGroups = [ "wheel" ];
  };
  security.sudo.wheelNeedsPassword = false;

  nix = {
    channel.enable = false;
    nixPath = [
      "nixpkgs=${toString pkgs.path}"
      "nixos-config=/etc/nixos/configuration.nix"
    ];
  };
  # Everything the VM receives comes in at 50 Mbit/s, like on a common home line.
  # Faster, and the download is over before one can read the notification.
  systemd.services.home-line = {
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    path = [
      pkgs.iproute2
      pkgs.kmod
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      modprobe ifb numifbs=0
      ip link add line type ifb
      ip link set line up
      tc qdisc add dev line root tbf rate 50mbit burst 128k latency 2s
      tc qdisc add dev eth0 ingress
      tc filter add dev eth0 ingress matchall action mirred egress redirect dev line
    '';
  };
  # The VM starts its kernel directly.
  boot.loader.grub.enable = false;
  system.build.installBootLoader = lib.mkForce "${pkgs.coreutils}/bin/true";

  services = {
    xserver = {
      enable = true;
      desktopManager.xfce = {
        enable = true;
        enableScreensaver = false;
      };
      excludePackages = [ pkgs.xterm ];
      # QEMU screenshots only show the pointer if X draws it itself.
      deviceSection = ''
        Driver "modesetting"
        Option "SWcursor" "true"
      '';
    };
    displayManager.autoLogin = {
      enable = true;
      user = "demo";
    };
    # Not needed for the recording.
    gvfs.enable = lib.mkForce false;
    orca.enable = false;
    pipewire.enable = false;
    pulseaudio.enable = false;
    speechd.enable = false;
  };

  fonts = {
    packages = [
      pkgs.atkinson-hyperlegible-next
      pkgs.atkinson-hyperlegible-mono
    ];
    fontconfig.defaultFonts = {
      sansSerif = [ "Atkinson Hyperlegible Next" ];
      monospace = [ "Atkinson Hyperlegible Mono" ];
    };
  };

  programs = {
    bash.promptInit = ''PS1='\[\e[1;38;2;244;182;44m\]demo\[\e[0m\] $ ' '';
    dconf = {
      enable = true;
      profiles.user.databases = [
        {
          settings = {
            "org/gnome/desktop/interface" = {
              cursor-theme = "Adwaita";
              cursor-size = lib.gvariant.mkInt32 96;
              font-name = "Atkinson Hyperlegible Next 12";
            };
          };
        }
      ];
    };
  };

  environment = {
    sessionVariables = {
      # The VM has no GPU. Without this, GTK 4 apps show an empty window for
      # seconds while the software OpenGL driver starts.
      GSK_RENDERER = "cairo";
      XCURSOR_THEME = "Adwaita";
      XCURSOR_SIZE = "96";
    };
    systemPackages = [
      (pkgs.xfce4-whiskermenu-plugin or pkgs.xfce.xfce4-whiskermenu-plugin)
      (pkgs.mousepad or pkgs.xfce.mousepad)
      frame
      pkgs.adw-gtk3
      pkgs.papirus-icon-theme
      pkgs.wmctrl
    ];
    # A short menu: without this, it is mostly the settings dialogs of Xfce.
    extraSetup = ''
      for entry in "$out"/share/applications/*.desktop; do
        case ''${entry##*/} in
          xfce4-terminal.desktop | thunar.desktop | org.xfce.mousepad.desktop) ;;
          gtk3-*.desktop | org.pulseaudio.*.desktop | xfce*.desktop | thunar-*.desktop | xfwm*.desktop | org.xfce.*.desktop | nixos-manual.desktop | xdg-desktop-portal*.desktop) rm "$entry" ;;
        esac
      done
    '';
    etc = lib.mapAttrs' (
      name: _:
      lib.nameValuePair "xdg/xfce4/xfconf/xfce-perchannel-xml/${name}" { source = ./xfce + "/${name}"; }
    ) (builtins.readDir ./xfce);
  };

  virtualisation = {
    memorySize = 3072;
    cores = 4;
    diskSize = 6144;
    # Downloads go to the disk image, not to the memory of the VM.
    writableStoreUseTmpfs = false;
    resolution = {
      x = 2560;
      y = 1216;
    };
  };
  system.stateVersion = lib.trivial.release;
}
