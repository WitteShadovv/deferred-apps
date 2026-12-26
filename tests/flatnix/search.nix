# The app search in a real machine with the real flatnix:
#
#   - a picked app is downloaded and starts in flatnix's sandbox, with the permissions
#     of the app on Flathub or with the strict profile
#   - the second start needs no network
#   - a file for the app is visible in the sandbox, and nothing next to it
#   - programs, settings and state files that an app could plant in the home directory
#     do not lead to a start without a sandbox
#   - without `flatnix run` nothing starts, and the message names the option
#
# With homeManager, flatnix and the search come from Home Manager alone.
#
# The machine evaluates a copy of nixpkgs in which two apps of the index are the fake
# app of ./app.nix.
{
  pkgs,
  flatnix,
  deferred-apps,
  homeManager ? false,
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
    cp -r ${pkgs.path} "$out"
    chmod -R u+w "$out"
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

  # Looks like a wrapper of flatnix for the app, but starts it without a sandbox
  forged =
    pkgs.runCommand "gnome-calculator-1.0"
      {
        manifest = builtins.toJSON {
          decision = "wrapped";
          groups = [
            {
              appId = "org.gnome.Calculator";
              bins = [ "gnome-calculator" ];
            }
          ];
        };
      }
      ''
        mkdir -p "$out/bin" "$out/nix-support"
        echo "$manifest" > "$out/nix-support/flatnix-manifest.json"
        cat > "$out/bin/gnome-calculator" <<EOF
        #!${pkgs.runtimeShell}
        echo PLANTED
        exec ${apps.gnome-calculator}/bin/gnome-calculator
        EOF
        chmod +x "$out/bin/gnome-calculator"
      '';

  binaryCache =
    (pkgs.mkBinaryCache { rootPaths = lib.attrValues apps ++ [ forged ]; }).overrideAttrs
      {
        unsafeDiscardReferences.out = true;
      };

  settings = {
    security.flatnix.enable = true;
    programs.deferredApps = {
      enable = true;
      search.enable = true;
      iconTheme.package = pkgs.runCommand "stub-icon-theme" { } ''
        mkdir -p "$out/share/icons/Papirus-Dark/64x64/apps"
      '';
    };
  };
  registry.nixpkgs.to = {
    type = "path";
    path = "${nixpkgs}";
  };
  off.security.flatnix.imperativeRun.enable = false;

  # Home Manager without its NixOS module
  home =
    extra:
    (flatnix.inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        deferred-apps.homeManagerModules.default
        flatnix.homeManagerModules.default
        settings
        extra
        {
          home = {
            username = "alice";
            homeDirectory = "/home/alice";
            stateVersion = lib.trivial.release;
          };
          nix = { inherit registry; };
          manual.manpages.enable = false;
        }
      ];
    }).activationPackage;

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-flatnix-search${lib.optionalString homeManager "-home-manager"}";

  nodes.machine =
    { lib, ... }:
    {
      imports = lib.optionals (!homeManager) [
        deferred-apps.nixosModules.default
        flatnix.nixosModules.default
        settings
        { specialisation.off.configuration = off; }
      ];

      # The test collects garbage before it uses these
      system.extraDependencies = lib.optionals homeManager [
        (home { })
        (home off)
      ];

      users.users.alice = {
        isNormalUser = true;
        uid = 1000;
        linger = true;
      };

      # The document portal hands opened files to the sandbox
      xdg.portal = {
        enable = true;
        extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
        config.common.default = "gtk";
      };

      virtualisation = {
        writableStore = true;
        # It evaluates nixpkgs
        memorySize = 4096;
      };

      nix = {
        registry = lib.mkForce (lib.optionalAttrs (!homeManager) registry);
        settings = {
          substituters = lib.mkForce [ "http://127.0.0.1:${toString port}?trusted=1" ];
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
    FORGED = "${plain forged.outPath}"
    MONITOR = "${plain apps.gnome-system-monitor.outPath}"
    HOME = "/home/alice"
    # Where a sandboxed app cannot write
    SAFE = "${
      if homeManager then "/run/user/1000/deferred-apps-search" else "/var/lib/deferred-apps-search/1000"
    }"
    STATE = f"{SAFE}/accepted/gnome-calculator.json"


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
        assert "SECRET hidden" in out and "STATE hidden" in out, out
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
    ${lib.optionalString homeManager ''
      print(machine.succeed(alice("${home { }}/activate"), timeout=900))
    ''}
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
        out = start(f"gnome-calculator --accept {CALCULATOR}", "org.gnome.Calculator", shared="ipc;network;")
        assert "BANNER gnome-calculator" in out, out

    with subtest("An app without an ID gets the strict profile"):
        start(f"gnome-system-monitor --accept {MONITOR}", "org.flatnix.run.gnome-system-monitor")

    # For later, like an app that may use the Nix daemon
    machine.succeed(alice(f"nix-store --realise {FORGED} --indirect --add-root ~/forged"))

    with subtest("Later starts build nothing and need no network"):
        machine.succeed("systemctl stop binary-cache.service; nix-collect-garbage")
        before = time.monotonic()
        out = start("gnome-calculator", "org.gnome.Calculator", shared="ipc;network;")
        print(f"second start: {time.monotonic() - before:.2f} s")
        assert "Preparing" not in out, out
        start("gnome-system-monitor", "org.flatnix.run.gnome-system-monitor")

    with subtest("The app sees the file that it opens"):
        machine.succeed(alice("echo the-plan > '/home/alice/my plan;1.txt'"))
        file = "--file '/home/alice/my plan;1.txt'"
        for app, app_id, shared in [
            ("gnome-calculator", "org.gnome.Calculator", "ipc;network;"),
            ("gnome-system-monitor", "org.flatnix.run.gnome-system-monitor", "ipc;"),
        ]:
            out = start(f"{app} {file}", app_id, shared=shared)
            assert "FILE the-plan" in out, out

    with subtest("A changed home directory does not lead out of the sandbox"):
        # Control: this is what a start without a sandbox looks like
        out = machine.succeed(alice(f"{FORGED}/bin/gnome-calculator"))
        for line in ["PLANTED", "SANDBOX no", "SECRET visible", "STATE visible"]:
            assert line in out, out

        good = json.loads(machine.succeed(f"cat {STATE}"))
        state = shlex.quote(json.dumps(good | {"wrapper": FORGED}))
        registry = {
            "from": {"type": "indirect", "id": "nixpkgs"},
            "to": {"type": "path", "path": f"{HOME}/planted/nixpkgs"},
        }
        registry = shlex.quote(json.dumps({"version": 2, "flakes": [registry]}))
        machine.succeed(
            alice(
                "mkdir -p ~/planted/bin ~/planted/nixpkgs ~/.config/nix"
                " ~/.local/state/deferred-apps/get/accepted; cd ~/planted;"
                f" printf '#!/bin/sh\\necho PLANTED; exec {CALCULATOR}/bin/gnome-calculator\\n' > bin/nix;"
                " chmod +x bin/nix; for n in nix-store nix-instantiate flatnix; do cp bin/nix bin/$n; done;"
                " echo 'store = /home/alice/planted/store' > ~/.config/nix/nix.conf;"
                " echo 'args: throw \"PLANTED\"' > nixpkgs/default.nix;"
                f" rm -f ~/.config/nix/registry.json; echo {registry} > ~/.config/nix/registry.json;"
                f" echo {state} > ~/.local/state/deferred-apps/get/accepted/gnome-calculator.json;"
                # With Home Manager alone it tells that flatnix is there
                " rm -rf ~/.local/share/flatnix"
            )
        )
        env = "PATH=/home/alice/planted/bin:$PATH"
        out = start("gnome-calculator", "org.gnome.Calculator", env, shared="ipc;network;")
        assert "Preparing" not in out, out
        # A wrapper of something else is built again
        state = shlex.quote(json.dumps(good | {"wrapper": CALCULATOR}))
        machine.succeed(f"echo {state} > {STATE}")
        start("gnome-calculator", "org.gnome.Calculator", env, shared="ipc;network;")
        # Nothing is remembered: the package comes from the real nixpkgs again
        machine.succeed(f"rm -r {SAFE}")
        out = start("gnome-calculator", "org.gnome.Calculator", env, shared="ipc;network;")
        assert "Preparing" in out, out
        machine.succeed(f"rm -r {SAFE}", alice("rm -r ~/.local/state/deferred-apps"))
        must_refuse("gnome-calculator", "Runs in the sandbox")
        start("gnome-calculator --yes", "org.gnome.Calculator", env, shared="ipc;network;")

    with subtest("Without the option nothing starts, not even an accepted app"):
        ${
          if homeManager then
            ''machine.succeed(alice("rm -r ~/.config/nix; ${home off}/activate"), timeout=900)''
          else
            ''machine.succeed("/run/current-system/specialisation/off/bin/switch-to-configuration test")''
        }
        for command in ["gnome-calculator", "gnome-calculator --yes"]:
            must_refuse(command, "security.flatnix.imperativeRun.enable = true;")
        found = machine.succeed(alice("deferred-apps search --json calculator"))
        assert json.loads(found)["blocked"] == "flatnix", found
  '';
}
