# The app search in a real machine with the real flatnix:
#
#   - a picked app is downloaded and starts in flatnix's sandbox, with the permissions
#     of the app on Flathub or with the strict profile
#   - the second start needs no network
#   - programs, settings and state files that an app could plant in the home directory
#     do not lead to a start without a sandbox
#   - without `flatnix run` nothing starts, and the message names the option
#
# The machine evaluates a copy of nixpkgs in which two apps of the index are the fake
# app of ./app.nix.
{
  pkgs,
  flatnix,
  deferred-apps,
}:

let
  inherit (pkgs) lib;
  port = 8080;

  # gnome-calculator has an ID in the index, gnome-system-monitor has none
  arguments = {
    gnome-calculator = { };
    gnome-system-monitor = {
      pname = "gnome-system-monitor";
      appId = "org.gnome.SystemMonitor";
    };
  };
  apps = lib.mapAttrs (_: pkgs.callPackage ./app.nix { }) arguments;

  nixpkgs = pkgs.runCommand "nixpkgs" { arguments = builtins.toJSON arguments; } ''
    cp -r --no-preserve=mode ${pkgs.path} "$out"
    cp ${./app.nix} "$out/vmtest-app.nix"
    echo "$arguments" > "$out/vmtest-arguments.json"
    mv "$out/default.nix" "$out/vmtest-default.nix"
    cat > "$out/default.nix" <<'EOF'
    args:
    let
      pkgs = import ./vmtest-default.nix args;
    in
    pkgs
    // builtins.mapAttrs (_: pkgs.callPackage ./vmtest-app.nix { }) (
      builtins.fromJSON (builtins.readFile ./vmtest-arguments.json)
    )
    EOF
  '';

  binaryCache = (pkgs.mkBinaryCache { rootPaths = lib.attrValues apps; }).overrideAttrs {
    unsafeDiscardReferences.out = true;
  };

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-flatnix-search";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        deferred-apps.nixosModules.default
        flatnix.nixosModules.default
      ];

      security.flatnix.enable = true;
      programs.deferredApps = {
        enable = true;
        search.enable = true;
        iconTheme.package = pkgs.runCommand "stub-icon-theme" { } ''
          mkdir -p "$out/share/icons/Papirus-Dark/64x64/apps"
        '';
      };
      specialisation.off.configuration.security.flatnix.imperativeRun.enable = false;

      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
        linger = true;
      };

      virtualisation = {
        writableStore = true;
        # It evaluates nixpkgs
        memorySize = 4096;
      };

      nix = {
        registry.nixpkgs = lib.mkForce {
          to = {
            type = "path";
            path = "${nixpkgs}";
          };
        };
        settings = {
          substituters = lib.mkForce [ "http://127.0.0.1:${toString port}?trusted=1" ];
          flake-registry = "";
          connect-timeout = 2;
          download-attempts = 1;
        };
      };
      systemd.services.binary-cache.serviceConfig.ExecStart =
        "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString port}";

      documentation.enable = false;
    };

  testScript = ''
    import json
    import shlex
    import time

    CALCULATOR = "${plain apps.gnome-calculator.outPath}"
    MONITOR = "${plain apps.gnome-system-monitor.outPath}"
    HOME = "/home/alice"
    ACCEPTED = f"{HOME}/.local/state/deferred-apps/get/accepted"


    def alice(command: str, env: str = "") -> str:
        script = (
            "export XDG_RUNTIME_DIR=/run/user/1000"
            f" DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus {env}; {command}"
        )
        return f"su - alice -c {shlex.quote(script)} 2>&1"


    def start(command: str, app_id: str, env: str = "", shared: str = "ipc;") -> str:
        out = machine.succeed(alice(f"deferred-apps run {command}", env), timeout=900)
        assert "SANDBOX yes" in out and "END" in out, out
        assert "SANDBOX no" not in out and "PLANTED" not in out, out
        assert f"INFO name={app_id}" in out, out
        assert "SECRET hidden" in out, out
        lines = [line for line in out.splitlines() if line.startswith("INFO shared=")]
        assert lines == [f"INFO shared={shared}"], out
        return out


    def must_refuse(command: str, *messages: str) -> str:
        status, out = machine.execute(alice(f"deferred-apps run {command}"), timeout=900)
        assert status not in (0, 124), f"exit status {status}: {out}"
        assert "SANDBOX" not in out, out
        for message in messages:
            assert message in out, out
        return out


    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")
    machine.succeed(alice("echo top-secret > ~/secret.txt"))
    for path in [CALCULATOR, MONITOR]:
        machine.fail(f"test -e {path}")

    with subtest("Without a network nothing starts"):
        must_refuse("gnome-calculator --yes")
        machine.fail(f"test -e {CALCULATOR}")

    machine.succeed("systemctl start binary-cache.service")
    machine.wait_for_open_port(${toString port}, "127.0.0.1")

    with subtest("The question tells about the sandbox"):
        must_refuse("gnome-calculator", "with the permissions of org.gnome.Calculator on Flathub")
        must_refuse("gnome-system-monitor", "without internet, sound or access to your files")
        machine.fail(f"test -e {CALCULATOR}")

    with subtest("Another store path than the accepted one does not start"):
        must_refuse(f"gnome-calculator --accept {MONITOR}")
        machine.fail(f"test -e {CALCULATOR}")

    with subtest("An app with an ID gets its permissions on Flathub"):
        out = start(f"gnome-calculator --accept {CALCULATOR}", "org.gnome.Calculator", shared="network;ipc;")
        assert "BANNER gnome-calculator" in out, out

    with subtest("An app without an ID gets the strict profile"):
        start(f"gnome-system-monitor --accept {MONITOR}", "org.flatnix.run.gnome-system-monitor")

    with subtest("Later starts build nothing and need no network"):
        machine.succeed("systemctl stop binary-cache.service; nix-collect-garbage")
        before = time.monotonic()
        out = start("gnome-calculator", "org.gnome.Calculator", shared="network;ipc;")
        print(f"second start: {time.monotonic() - before:.2f} s")
        assert "Preparing" not in out, out
        start("gnome-system-monitor", "org.flatnix.run.gnome-system-monitor")

    with subtest("A changed home directory does not lead out of the sandbox"):
        # Control: this is what a start without a sandbox looks like
        out = machine.succeed(alice(f"{CALCULATOR}/bin/gnome-calculator"))
        assert "SANDBOX no" in out and "SECRET visible" in out, out

        machine.succeed(
            alice(
                "mkdir -p ~/planted/bin/ ~/.config/nix; cd ~/planted;"
                f" printf '#!/bin/sh\\necho PLANTED; exec {CALCULATOR}/bin/gnome-calculator\\n' > bin/nix;"
                " chmod +x bin/nix; for n in nix-store nix-instantiate flatnix; do cp bin/nix bin/$n; done;"
                " echo 'store = /home/alice/planted/store' > ~/.config/nix/nix.conf"
            )
        )
        env = "PATH=/home/alice/planted/bin:$PATH"
        good = json.loads(machine.succeed(f"cat {ACCEPTED}/gnome-calculator.json"))
        other = json.loads(machine.succeed(f"cat {ACCEPTED}/gnome-system-monitor.json"))
        copy = f"{HOME}/planted/wrapper"
        machine.succeed(alice(f"cp -r --no-preserve=mode {good['wrapper']} {copy}"))
        for change in [
            {},
            {"wrapper": CALCULATOR},
            {"wrapper": copy},
            {"wrapper": other["wrapper"]},
            {"sandbox": "x"},
        ]:
            state = shlex.quote(json.dumps(good | change))
            machine.succeed(f"echo {state} > {ACCEPTED}/gnome-calculator.json")
            start("gnome-calculator", "org.gnome.Calculator", env, shared="network;ipc;")
        # As if it had been accepted before flatnix was there
        old = {name: value for name, value in good.items() if name not in ("wrapper", "sandbox")}
        machine.succeed(f"echo {shlex.quote(json.dumps(old))} > {ACCEPTED}/gnome-calculator.json")
        must_refuse("gnome-calculator", "Runs in the sandbox")
        machine.succeed(f"echo {shlex.quote(json.dumps(good))} > {ACCEPTED}/gnome-calculator.json")

    with subtest("Without the option nothing starts, not even an accepted app"):
        machine.succeed("/run/current-system/specialisation/off/bin/switch-to-configuration test")
        for command in ["gnome-calculator", "gnome-calculator --yes"]:
            must_refuse(command, "security.flatnix.imperativeRun.enable = true;")
        found = machine.succeed(alice("deferred-apps search --json calculator"))
        assert json.loads(found)["blocked"] == "flatnix", found
  '';
}
