# What the tests on real desktops share: a user who is logged in, a real app that is not
# in the machine, and a binary cache that delivers it slowly enough to click around.
#
# See ../first-launch.nix for how the app is kept out of the machine.
{
  pkgs,
  self,
  app,
}:

let
  inherit (pkgs) lib;
  port = 8080;
  plain = builtins.unsafeDiscardStringContext;
  name = lib.getName app;

  binaryCache = (pkgs.mkBinaryCache { rootPaths = [ app ]; }).overrideAttrs {
    unsafeDiscardReferences.out = true;
  };

  # Stands in for Papirus, which this test does not need
  iconTheme = pkgs.runCommand "stub-icon-theme" { } ''
    mkdir -p "$out/share/icons/Papirus-Dark/64x64/apps"
    echo '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="64" height="64" fill="#c50"/></svg>' \
      > "$out/share/icons/Papirus-Dark/64x64/apps/${name}.svg"
  '';
in
{
  module = {
    imports = [ self.nixosModules.default ];

    programs.deferredApps = {
      enable = true;
      packages = [ app ];
      iconTheme.package = iconTheme;
      cli.enable = true;
    };

    users.users.alice = {
      isNormalUser = true;
      uid = 1000;
      password = "alice";
    };
    services.displayManager.autoLogin = {
      enable = true;
      user = "alice";
    };

    virtualisation = {
      writableStore = true;
      memorySize = 3072;
      cores = 4;
      resolution = {
        x = 1280;
        y = 800;
      };
    };

    nix.settings = {
      substituters = lib.mkForce [ "http://127.0.0.1:${toString port}?trusted=1" ];
      # Nix lets a second download wait for the first one, and that counts, too. A server
      # that is off refuses at once.
      connect-timeout = 300;
      download-attempts = 1;
    };

    systemd.services.slow-cache = {
      wantedBy = [ "multi-user.target" ];
      preStart = "echo 100000000 > /run/cache-rate";
      serviceConfig.ExecStart = "${lib.getExe pkgs.python3Minimal} ${./slow-cache.py} ${binaryCache} ${toString port} /run/cache-rate";
    };

    documentation.enable = false;
  };

  # Python for the test script
  helpers = ''
    import shlex

    APP = "${name}"
    APP_PATH = "${plain (lib.getBin app).outPath}"


    def as_alice(command: str) -> str:
        """A command in the session of the desktop."""
        environment = "XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus"
        return f"su - alice -c {shlex.quote(f'{environment} {command}')}"


    def set_rate(bytes_per_second: int) -> None:
        machine.succeed(f"echo {bytes_per_second} > /run/cache-rate.new && mv /run/cache-rate.new /run/cache-rate")


    def is_downloaded() -> bool:
        return machine.execute(f"nix-store --check-validity {APP_PATH}")[0] == 0
  '';
}
