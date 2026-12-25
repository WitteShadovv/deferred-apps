# Recipe mode in a real machine with the real flatnix:
#
#   - the apps are not on the machine after boot
#   - the first launch downloads the app and starts it in flatnix's sandbox,
#     with the ID and permissions that flatnix gives the installed app
#   - a desktop launch can open a file that the sandbox does not see otherwise
#   - links, programs and settings that an app could plant in the home directory
#     do not lead to a start without a sandbox
#   - what flatnix does not sandbox is not started
#   - with flatnix.ask, the answer decides if the app gets the sandbox. An app in the
#     sandbox cannot change the answer.
#
# See ../vm/first-launch.nix for how the apps are kept out of the machine.
{
  pkgs,
  flatnix,
  deferred-apps,
}:

let
  inherit (pkgs) lib;
  port = 8080;

  mkApp = pkgs.callPackage ./app.nix { };
  calculator = mkApp { };
  # In cliPackages, although it is a GUI app. The program is not in `out`.
  split = mkApp {
    pname = "vmtest-split";
    appId = "org.example.VmTestSplit";
    outputs = [
      "out"
      "bin"
    ];
  };
  # Nothing that flatnix would sandbox
  tool = mkApp {
    pname = "vmtest-tool";
    desktopEntry = false;
  };
  asking = mkApp {
    pname = "vmtest-ask";
    appId = "org.example.VmTestAsk";
  };
  apps = [
    asking
    calculator
    split
    split.bin
    tool
  ];

  binaryCache = (pkgs.mkBinaryCache { rootPaths = apps; }).overrideAttrs {
    unsafeDiscardReferences.out = true;
  };

  iconTheme = pkgs.runCommand "stub-icon-theme" { } ''
    mkdir -p "$out/share/icons/Papirus-Dark/64x64/apps"
  '';

  # A library that tells when a process outside the sandbox loaded it. Nix loads
  # what `plugin-files` in the user's nix.conf names.
  plugin = pkgs.runCommandCC "vmtest-nix-plugin" { } ''
    cat > plugin.c <<EOF
    #include <fcntl.h>
    #include <unistd.h>
    __attribute__((constructor)) static void loaded(void) {
      if (access("/.flatpak-info", F_OK) != 0)
        close(open("/home/alice/PLUGIN-RAN", O_CREAT | O_WRONLY, 0644));
    }
    EOF
    mkdir "$out"
    $CC -shared -fPIC -o "$out/plugin.so" plugin.c
  '';

  notificationServer = lib.getExe (pkgs.python3.withPackages (python: [ python.dbus-next ]));

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-flatnix-recipe";

  nodes.machine = {
    imports = [
      deferred-apps.nixosModules.default
      flatnix.nixosModules.default
    ];

    security.flatnix = {
      enable = true;
      # A setting for the real package must reach the deferred one. The Flathub
      # entry of this app has network access.
      apps.gnome-calculator.permissions = [ "--unshare=network" ];
    };

    programs.deferredApps = {
      enable = true;
      flatnix = {
        enable = true;
        ask = [ "vmtest-ask" ];
      };
      cli.enable = true;
      packages = [
        tool
        asking
      ];
      cliPackages = [ split ];
      extraApps.gnome-calculator = {
        package = calculator;
        gcRoot = true;
      };
      iconTheme.package = iconTheme;
    };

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
      memorySize = 2048;
    };

    nix.settings = {
      substituters = lib.mkForce [ "http://127.0.0.1:${toString port}?trusted=1" ];
      connect-timeout = 2;
      download-attempts = 1;
    };
    systemd.services.binary-cache.serviceConfig.ExecStart =
      "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString port}";

    documentation.enable = false;
  };

  testScript = ''
    import shlex

    APP = "${plain calculator.outPath}"
    SPLIT = ["${plain split.outPath}", "${plain split.bin.outPath}"]
    TOOL = "${plain tool.outPath}"
    ASKING = "${plain asking.outPath}"
    HOME = "/home/alice"
    ROOT = f"{HOME}/.local/share/deferred-apps/gcroots/gnome-calculator"
    ENTRY = "/run/current-system/sw/share/applications/gnome-calculator.desktop"
    REPORT = f"{HOME}/.var/app/org.gnome.Calculator/data/report"


    def alice(command: str, env: str = "") -> str:
        script = (
            "export XDG_RUNTIME_DIR=/run/user/1000"
            f" DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus {env}; {command}"
        )
        return f"su - alice -c {shlex.quote(script)} 2>&1"


    def check_sandboxed(out: str, app_id: str) -> None:
        assert "SANDBOX yes" in out and "END" in out, out
        assert "SANDBOX no" not in out and "PLANTED" not in out, out
        assert f"INFO name={app_id}" in out, out
        assert "SECRET hidden" in out, out


    def check_calculator(out: str) -> None:
        assert "BANNER gnome-calculator" in out, out
        check_sandboxed(out, "org.gnome.Calculator")
        shared = [line for line in out.splitlines() if line.startswith("INFO shared=")]
        assert shared == ["INFO shared=ipc;"], f"permissions: {out}"


    def desktop_launch(uri: str, env: str = "") -> str:
        machine.succeed(f"rm -f {REPORT}")
        out = machine.succeed(alice(f"${pkgs.glib.bin}/bin/gio launch {ENTRY} {uri}", env))
        try:
            machine.wait_until_succeeds(f"grep -q END {REPORT}", timeout=60)
        except Exception as e:
            raise AssertionError(f"the app did not start: {out}") from e
        return machine.succeed(f"cat {REPORT}")


    def must_refuse(command: str, message: str) -> None:
        status, out = machine.execute(alice(command))
        assert status == 1, f"exit status {status}: {out}"
        assert message in out and "SANDBOX" not in out, out


    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")
    machine.succeed(
        alice("echo top-secret > ~/secret.txt; mkdir ~/Papers; echo opened-from-outside > ~/Papers/a\\ note.txt")
    )
    URI = f"file://{HOME}/Papers/a%20note.txt"

    with subtest("The apps are not on the machine, the recipes are"):
        closure = machine.succeed("nix-store -qR /run/current-system").split()
        assert any(p.endswith("-deferred-recipe-gnome-calculator") for p in closure), closure
        assert not [p for p in closure if p.endswith(".drv")]
        for path in [APP, *SPLIT, TOOL, ASKING]:
            assert path not in closure, path
            machine.fail(f"test -e {path}")

    # From here on: the user's nix.conf can be written by an app, and Nix runs
    # code that it names. No launch may load it, above all not a download.
    machine.succeed(
        alice(
            "mkdir -p ~/.config/nix ~/planted; cp ${plugin}/plugin.so ~/planted/;"
            " echo 'plugin-files = /home/alice/planted/plugin.so' > ~/.config/nix/nix.conf"
        )
    )
    PLUGIN_RAN = f"{HOME}/PLUGIN-RAN"


    def plugin_must_not_run() -> None:
        machine.fail(f"test -e {PLUGIN_RAN}")


    with subtest("Control: Nix loads the planted library"):
        plugin_must_not_run()
        machine.execute(alice("nix-store --check-validity /run/current-system"))
        machine.succeed(f"test -e {PLUGIN_RAN}; rm {PLUGIN_RAN}")

    with subtest("Without a download nothing is started"):
        must_refuse("gnome-calculator", "Could not download gnome-calculator")
        plugin_must_not_run()

    machine.succeed("systemctl start binary-cache.service")
    machine.wait_for_open_port(${toString port}, "127.0.0.1")

    with subtest("First launch from the desktop, opening a file"):
        out = desktop_launch(URI)
        check_calculator(out)
        assert "FILE opened-from-outside" in out, out
        machine.succeed(f"nix-store --check-validity {APP}")
        plugin_must_not_run()

    with subtest("Terminal launch"):
        out = machine.succeed(alice("gnome-calculator one 'two  words'"))
        check_calculator(out)
        assert "ARGS one two  words" in out, out
        # Control: only the desktop command hands files to the sandbox
        out = machine.succeed(alice(f"gnome-calculator '{HOME}/Papers/a note.txt'"))
        check_calculator(out)
        assert "FILE unreadable" in out, out

    with subtest("A GUI app in cliPackages with a separate bin output is sandboxed"):
        out = machine.succeed(alice("vmtest-split"))
        check_sandboxed(out, "org.example.VmTestSplit")

    with subtest("An app that flatnix passes through is refused"):
        must_refuse("vmtest-tool", "vmtest-tool has no working flatnix sandbox")
        machine.succeed(f"nix-store --check-validity {TOOL}")
        # The terminal launches and downloads above
        plugin_must_not_run()

    ANSWER = f"{HOME}/.local/state/deferred-apps/sandbox/vmtest-ask"
    NOTIFICATIONS = f"{HOME}/notifications"


    def answers() -> str:
        return machine.succeed(f"cat {ANSWER} 2>/dev/null || echo none").strip()


    # Launch from the desktop and answer with the button `answer`, or close the question.
    # The app writes its report to `report`.
    def ask(answer: str, report: str) -> str:
        machine.succeed(f"rm -f {report}; truncate -s 0 {NOTIFICATIONS}")
        entry = "/run/current-system/sw/share/applications/vmtest-ask.desktop"
        env = f"XDG_DATA_HOME={HOME}/.local/share"
        # `succeed` waits until nobody has its output open, and the launcher waits for the answer
        launch = f"${pkgs.glib.bin}/bin/gio launch {entry} {URI} </dev/null >/dev/null 2>&1 &"
        machine.succeed(alice(launch, env))
        machine.wait_until_succeeds(f"grep -q actions=on- {NOTIFICATIONS}", timeout=60)
        line = machine.succeed(f"grep actions=on- {NOTIFICATIONS}")
        assert "How should Vmtest Ask run?" in line, line
        shown = line.split()[1]
        buttons = line.split("actions=")[1].split(",")
        call = "busctl --user call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications"
        if answer == "close":
            machine.succeed(alice(f"{call} Dismiss u {shown}"))
            machine.wait_until_fails("pgrep -f '[d]eferred-vmtest-ask'", timeout=60)
            machine.fail(f"test -e {report}")
            return ""
        button = next(b for b in buttons if b.startswith(answer + "-"))
        machine.succeed(alice(f"{call} Click us {shown} {button}"))
        machine.wait_until_succeeds(f"grep -q END {report}", timeout=60)
        return machine.succeed(f"cat {report}")


    INSIDE = f"{HOME}/.var/app/org.example.VmTestAsk/data/report"
    OUTSIDE = f"{HOME}/.local/share/report"

    with subtest("flatnix.ask: no app without an answer"):
        machine.succeed(
            alice(
                "systemd-run --user --unit=notifications --setenv=NOTIFICATIONS=$HOME/notifications"
                " --setenv=DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS"
                " ${notificationServer} ${../notification-server.py}"
            )
        )
        machine.wait_until_succeeds(f"grep -q ready {NOTIFICATIONS}", timeout=60)
        ask("close", INSIDE)
        machine.fail(f"test -e {ASKING}")
        assert answers() == "none"

    with subtest("flatnix.ask: without a sandbox"):
        out = ask("off", OUTSIDE)
        assert "SANDBOX no" in out and "SECRET visible" in out, out
        assert "FILE opened-from-outside" in out, out
        assert answers() == "off"
        machine.fail("ls /nix/store | grep deferred-launch-vmtest-ask")
        out = machine.succeed(alice("vmtest-ask again"))
        assert "SANDBOX no" in out and "ARGS again" in out, out
        plugin_must_not_run()

    with subtest("flatnix.ask: in the sandbox, which the app cannot leave"):
        assert "asks at the next launch" in machine.succeed(alice("deferred-apps sandbox vmtest-ask ask"))
        out = ask("on", INSIDE)
        check_sandboxed(out, "org.example.VmTestAsk")
        assert "FILE opened-from-outside" in out and "ANSWERS hidden" in out, out
        assert answers() == "on"
        check_sandboxed(machine.succeed(alice("vmtest-ask")), "org.example.VmTestAsk")
        assert answers() == "on"
        # Nobody can answer
        machine.succeed(alice("deferred-apps sandbox vmtest-ask ask; systemctl --user stop notifications"))
        check_sandboxed(machine.succeed(alice("vmtest-ask")), "org.example.VmTestAsk")
        assert answers() == "none"

    with subtest("flatnix.ask: in a terminal"):
        for key, sandbox, answer in [("2", "no", "off"), ("1", "yes", "on")]:
            machine.succeed(alice("deferred-apps sandbox vmtest-ask ask"))
            out = machine.succeed(alice(f"echo {key} | script -qec vmtest-ask /dev/null"))
            assert "How should vmtest-ask run?" in out and f"SANDBOX {sandbox}" in out, out
            assert answers() == answer
        plugin_must_not_run()

    with subtest("A changed home directory does not lead out of the sandbox"):
        # Control: this is what a start without a sandbox looks like
        out = machine.succeed(alice(f"{APP}/bin/gnome-calculator"))
        assert "SANDBOX no" in out and "SECRET visible" in out, out

        good = machine.succeed(f"readlink {ROOT}").strip()
        assert good.endswith("-deferred-launch-gnome-calculator"), good
        machine.succeed(
            alice(
                "mkdir -p ~/planted/bin; cd ~/planted;"
                f" printf '#!/bin/sh\\necho PLANTED; exec {APP}/bin/gnome-calculator\\n' > bin/nix-build;"
                " chmod +x bin/nix-build; for n in nix nix-store env flatnix-run; do cp bin/nix-build bin/$n; done;"
                f" echo {APP}/bin/gnome-calculator > terminal;"
                " echo 'store = /home/alice/planted/store' >> ~/.config/nix/nix.conf"
            )
        )
        env = "PATH=/home/alice/planted/bin:$PATH"
        for target in [APP, f"{HOME}/planted", f"{APP}/bin/gnome-calculator"]:
            machine.succeed(f"ln -sfn {target} {ROOT}; chown -h alice {ROOT}")
            check_calculator(machine.succeed(alice("gnome-calculator", env)))
            assert machine.succeed(f"readlink {ROOT}").strip() == good
            machine.succeed(f"ln -sfn {target} {ROOT}; chown -h alice {ROOT}")
            check_calculator(desktop_launch(URI, env))

    with subtest("The GC root keeps app and wrapper, and later starts work offline"):
        machine.succeed("systemctl stop binary-cache.service")
        machine.succeed("nix-collect-garbage")
        machine.fail(f"test -e {SPLIT[0]}")
        check_calculator(machine.succeed(alice("gnome-calculator")))
        must_refuse("vmtest-split", "Could not download vmtest-split")
        plugin_must_not_run()
  '';
}
