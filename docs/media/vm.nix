# The VM that docs/media/record.sh records. See docs/media/README.md.
#
# It starts with an empty list of apps. The recording fills the list in and runs
# nixos-rebuild. The result of that rebuild is built here before, with the same
# files, so the VM only has to evaluate its configuration and to switch to it.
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
}:
let
  pkgs = import nixpkgs { system = "x86_64-linux"; };
  inherit (pkgs) lib;

  # Only the files that the module needs, so that other changes do not rebuild.
  source = builtins.path {
    path = deferredApps;
    name = "deferred-apps";
    filter =
      path: _:
      let
        top = lib.head (
          lib.splitString "/" (lib.removePrefix "${toString (/. + deferredApps)}/" (toString path))
        );
      in
      lib.elem top [
        "cli"
        "lib"
        "modules"
        "package.nix"
        "wrappers"
      ];
  };

  evaluate =
    modules:
    (import "${toString nixpkgs}/nixos/lib/eval-config.nix" {
      system = null;
      modules = [
        { nixpkgs.hostPlatform = "x86_64-linux"; }
        ./desktop/desktop.nix
        "${source}/modules/nixos.nix"
      ]
      ++ modules;
    }).config;

  # /etc/nixos in the VM. apps.nix starts without the names of the apps.
  configuration = pkgs.writeText "configuration.nix" ''
    {
      nixpkgs.hostPlatform = "x86_64-linux";
      imports = [
        ./desktop.nix
        ${source}/modules/nixos.nix
        ./apps.nix
      ];
    }
  '';
  appLines = lib.splitString "\n" (builtins.readFile ./desktop/apps.nix);
  isName = line: builtins.match "      [a-z0-9_-]+" line != null;
  names = map lib.trim (lib.filter isName appLines);
  firstName = "      ${lib.head names}";
  emptyList = pkgs.writeText "apps.nix" (
    lib.concatMapStringsSep "\n" (line: if line == firstName then "      " else line) (
      lib.filter (line: line == firstName || !isName line) appLines
    )
  );

  after = evaluate [ ./desktop/apps.nix ];
  appPath = name: builtins.unsafeDiscardStringContext (lib.getBin pkgs.${name}).outPath;

  # Tells record.py what happens inside the VM, and runs the preparations that
  # are not recorded. It does not download or start any of the apps.
  observer = pkgs.writeShellScript "demo-observer" ''
    out=/tmp/xchg
    until ${lib.getExe pkgs.curl} -sfI https://cache.nixos.org/nix-cache-info >/dev/null; do
      sleep 0.5
    done
    touch $out/online
    while sleep 0.05; do
      {
        ${lib.concatMapStringsSep "\n        " (
          name: "[ -e ${appPath name} ] && echo 'present ${name}' || echo 'absent ${name}'"
        ) names}
        ${pkgs.wmctrl}/bin/wmctrl -lGx
      } >$out/state.new 2>/dev/null
      mv $out/state.new $out/state
      if [ -e $out/run ]; then
        mv $out/run $out/running
        . $out/running >$out/run.log 2>&1 </dev/null
        rm $out/running
      fi
    done
  '';

  autostart = pkgs.writeText "demo-observer.desktop" ''
    [Desktop Entry]
    Type=Application
    Name=Demo observer
    Exec=${observer}
  '';
  # Entries of Xfce itself that the menu does not need to show.
  hidden = pkgs.runCommand "hidden-entries" { } ''
    mkdir $out
    for name in panel-desktop-handler panel-preferences xfce-session-settings xfce4-session-logout; do
      printf '[Desktop Entry]\nHidden=true\n' >$out/$name.desktop
    done
  '';

  # Only qemu-vm.nix and the observer may differ here: nixos-rebuild replaces the rest.
  before = evaluate [
    ./desktop/apps.nix
    {
      programs.deferredApps.packages = lib.mkForce [ ];
      virtualisation = {
        # So that nixos-rebuild finds everything already built.
        additionalPaths = [
          after.system.build.toplevel
          source
        ];
        qemu.options = [ "-vga none -device virtio-vga,xres=2560,yres=1216" ];
      };
      systemd.tmpfiles.rules = [
        "d /etc/nixos 0755 demo users -"
        "C /etc/nixos/configuration.nix 0644 demo users - ${configuration}"
        "C /etc/nixos/desktop.nix 0644 demo users - ${./desktop/desktop.nix}"
        "C /etc/nixos/xfce 0755 demo users - ${./desktop/xfce}"
        "C /etc/nixos/apps.nix 0644 demo users - ${emptyList}"
        "d /home/demo/.local 0755 demo users -"
        "d /home/demo/.local/share 0755 demo users -"
        "C /home/demo/.local/share/applications 0755 demo users - ${hidden}"
        "d /home/demo/.config 0755 demo users -"
        "d /home/demo/.config/autostart 0755 demo users -"
        "C /home/demo/.config/autostart/demo-observer.desktop 0644 demo users - ${autostart}"
        "d /home/demo/.config/gtk-3.0 0755 demo users -"
        "C /home/demo/.config/gtk-3.0/gtk.css 0644 demo users - ${./desktop/gtk.css}"
        "d /home/demo/.config/Mousepad 0755 demo users -"
        "C /home/demo/.config/Mousepad/settings.conf 0644 demo users - ${./desktop/mousepad.conf}"
        # The size of its window, two colours and a wide brush.
        "d /home/demo/.config/Pinta 0755 demo users -"
        "C /home/demo/.config/Pinta/settings.xml 0644 demo users - ${./desktop/pinta.xml}"
      ];
    }
  ];
in
{
  inherit (before.system.build) vm;
  # Read by record.py. Contains no reference to the apps, only their paths.
  info = pkgs.writeText "demo-info.json" (
    builtins.toJSON {
      apps = map (name: {
        inherit name;
        path = appPath name;
      }) names;
    }
  );
  tools = pkgs.symlinkJoin {
    name = "demo-tools";
    paths = [
      (lib.getBin pkgs.ffmpeg-headless)
      pkgs.resvg
      (pkgs.python3.withPackages (python: [ python.pillow ]))
    ];
  };
  font = pkgs.atkinson-hyperlegible-next;
}
