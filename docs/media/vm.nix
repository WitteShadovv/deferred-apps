# The desktop that docs/media/record.sh records. See docs/media/README.md.
{
  # Defaults to the nixpkgs pinned in this repository's flake.lock.
  nixpkgs ? (
    let
      inherit ((builtins.fromJSON (builtins.readFile ../../flake.lock)).nodes.nixpkgs) locked;
    in
    fetchTarball {
      url = "https://github.com/NixOS/nixpkgs/archive/${locked.rev}.tar.gz";
      sha256 = locked.narHash;
    }
  ),
  # Checkout of deferred-apps to demonstrate.
  deferredApps ? ../..,
  # nixpkgs attribute of the app to launch.
  app ? "pinta",
}:
let
  nixos = import "${toString nixpkgs}/nixos" {
    system = "x86_64-linux";
    configuration =
      {
        lib,
        pkgs,
        modulesPath,
        ...
      }:
      let
        appPackage = lib.getBin pkgs.${app};
        appPath = builtins.unsafeDiscardStringContext appPackage.outPath;
        whiskerMenu = pkgs.xfce4-whiskermenu-plugin or pkgs.xfce.xfce4-whiskermenu-plugin;

        observer = pkgs.writeShellScript "demo-observer" ''
          out=/tmp/xchg
          until ${lib.getExe pkgs.curl} -sfI https://cache.nixos.org/nix-cache-info >/dev/null; do
            sleep 0.5
          done
          touch $out/online
          while sleep 0.1; do
            {
              if [ -e ${appPath} ]; then echo "store-path present"; else echo "store-path absent"; fi
              ${pkgs.wmctrl}/bin/wmctrl -lx
            } >$out/state.new 2>/dev/null
            mv $out/state.new $out/state
          done
        '';
      in
      {
        imports = [
          "${modulesPath}/virtualisation/qemu-vm.nix"
          "${modulesPath}/profiles/minimal.nix"
          "${toString deferredApps}/modules/nixos.nix"
        ];

        # What the recording is about. Everything else is just a desktop.
        programs.deferredApps = {
          enable = true;
          packages = [ pkgs.${app} ];
        };

        networking.hostName = "demo";
        time.timeZone = "UTC";
        users.users.demo = {
          isNormalUser = true;
          uid = 1000;
          password = "demo";
        };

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
        fonts.packages = [ pkgs.dejavu_fonts ];

        environment = {
          # The VM has no GPU. Without this, GTK 4 apps show an empty window for
          # seconds while the software OpenGL driver starts.
          sessionVariables.GSK_RENDERER = "cairo";
          systemPackages = [
            whiskerMenu
            pkgs.wmctrl
          ];
          etc =
            lib.mapAttrs' (
              name: _:
              lib.nameValuePair "xdg/xfce4/xfconf/xfce-perchannel-xml/${name}" { source = ./xfce + "/${name}"; }
            ) (builtins.readDir ./xfce)
            // {
              # Tells record.py what happens inside the VM. It only observes: it
              # does not start, download or prepare anything.
              "xdg/autostart/demo-observer.desktop".text = ''
                [Desktop Entry]
                Type=Application
                Name=Demo observer
                Exec=${observer}
              '';
            };
        };

        virtualisation = {
          memorySize = 2048;
          cores = 4;
          diskSize = 4096;
          # Downloads go to the disk image, not to the memory of the VM.
          writableStoreUseTmpfs = false;
          resolution = {
            x = 1120;
            y = 700;
          };
          qemu.options = [ "-vga none -device virtio-vga,xres=1120,yres=700" ];
        };
        system.stateVersion = lib.trivial.release;
      };
  };
in
{
  inherit (nixos.config.system.build) vm;
  # Read by record.py. Contains no reference to the app, only its path.
  info = nixos.pkgs.writeText "demo-info.json" (
    builtins.toJSON {
      inherit app;
      appPath = builtins.unsafeDiscardStringContext (nixos.pkgs.lib.getBin nixos.pkgs.${app}).outPath;
      nixpkgs = nixos.config.system.nixos.version;
    }
  );
  tools = nixos.pkgs.symlinkJoin {
    name = "demo-tools";
    paths = [
      (nixos.pkgs.lib.getBin nixos.pkgs.ffmpeg-headless)
      nixos.pkgs.python3Minimal
    ];
  };
}
