# updates = "background" and keepFor on a running system: an app is updated, the old
# version starts while the new one is downloaded, and both are protected from a real
# garbage collection for as long as they should be.
#
# Notifications go to a stand-in for notify-send. Without it, the real one runs,
# which fails because the user has no desktop session.
#
# See ./first-launch.nix for how the apps are kept out of the machine.
{ pkgs, self }:

let
  inherit (pkgs) lib;

  cachePort = 8080;

  mkDemo =
    pname: version:
    let
      message = pkgs.writeText "${pname}-message" "this is ${pname} ${version}\n";
    in
    pkgs.runCommand "${pname}-${version}"
      {
        inherit pname version;
        meta.mainProgram = pname;
      }
      ''
        mkdir -p "$out/bin"
        cat > "$out/bin/${pname}" <<'SCRIPT'
        #!${pkgs.runtimeShell}
        while read -r line; do echo "$line"; done < ${message}
        SCRIPT
        chmod +x "$out/bin/${pname}"
      '';

  old = mkDemo "vm-demo" "1.0";
  new = mkDemo "vm-demo" "2.0";
  # Started without a way to tell the user anything
  silentOld = mkDemo "vm-silent" "1.0";
  silentNew = mkDemo "vm-silent" "2.0";

  # Asks before it opens, and has no GC root
  asking = mkDemo "vm-asking" "1.0";

  binaryCache =
    (pkgs.mkBinaryCache {
      rootPaths = [
        old
        new
        silentOld
        silentNew
        asking
      ];
    }).overrideAttrs
      { unsafeDiscardReferences.out = true; };

  # Writes the text of each notification into a file. A question stays open until the
  # test creates the file `open`.
  notifySend = pkgs.writeShellScriptBin "notify-send" ''
    line="$*"
    echo "''${line//$'\n'/ | }" >> "$HOME/notifications"
    echo 1
    [[ $line == *--action* ]] || exit 0
    echo 2 >&3
    until [ -e "$HOME/open" ]; do sleep 0.2; done
    printf 'open\n\n' >&3
  '';

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-updates";

  nodes.machine = {
    imports = [ self.nixosModules.default ];

    programs.deferredApps = {
      enable = true;
      cliPackages = lib.mkDefault [
        old
        silentOld
      ];
      updates = "background";
      keepFor = "60d";
      cli.enable = true;
      iconTheme.resolve = false;
      extraApps.vm-asking = {
        package = asking;
        gcRoot = false;
        openAfterDownload = "ask";
      };
    };

    specialisation.updated.configuration.programs.deferredApps.cliPackages = [
      new
      silentNew
    ];

    users.users.alice = {
      isNormalUser = true;
      linger = true;
    };

    virtualisation.writableStore = true;

    nix.settings = {
      # `trusted=1` waives signatures for this cache only.
      substituters = lib.mkForce [ "http://127.0.0.1:${toString cachePort}?trusted=1" ];
      connect-timeout = 2;
      download-attempts = 1;
    };

    # Not started at boot: the test switches it on and off.
    systemd.services.binary-cache.serviceConfig.ExecStart =
      "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString cachePort}";

    documentation.enable = false;

    # Only the test script refers to it, so a garbage collection would delete it
    system.extraDependencies = [ notifySend ];
  };

  testScript = ''
    import shlex

    OLD = "${plain old.outPath}"
    NEW = "${plain new.outPath}"
    SILENT_NEW = "${plain silentNew.outPath}"
    ASKING = "${plain asking.outPath}"
    ROOTS = "/home/alice/.local/share/deferred-apps/gcroots"
    NOTIFICATIONS = "/home/alice/notifications"


    def as_alice(command: str) -> str:
        return f"su - alice -c {shlex.quote(command)} 2>&1"


    def click(app: str, can_tell: bool = True) -> tuple[int, str]:
        # As from the desktop: there is no terminal
        path = "PATH=${notifySend}/bin:$PATH " if can_tell else ""
        machine.execute(f"rm -f {NOTIFICATIONS}")
        return machine.execute(as_alice(path + app))


    def click_starts(app: str, version: str, can_tell: bool = True) -> None:
        status, out = click(app, can_tell)
        assert status == 0, f"exit status {status}: {out}"
        assert f"this is {app} {version}" in out, out


    def wait_for_notification(text: str) -> None:
        machine.wait_until_succeeds(f"grep -F {shlex.quote(text)} {NOTIFICATIONS}", timeout=60)


    def state() -> str:
        out = machine.succeed("su - alice -c 'deferred-apps status vm-demo'")
        return out.splitlines()[1]


    def is_valid(path: str) -> bool:
        return machine.execute(f"nix-store --check-validity {path}")[0] == 0


    def switch(system: str) -> None:
        machine.succeed(f"{system}/bin/switch-to-configuration test >&2")


    def cache(action: str) -> None:
        machine.succeed(f"systemctl {action} binary-cache.service")
        if action == "start":
            machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")


    def user_unit(command: str) -> str:
        return f"systemctl --user --machine=alice@ {command}"


    machine.wait_for_unit("multi-user.target")
    BASE = machine.succeed("readlink -f /run/current-system").strip()

    with subtest("The first launch waits, there is no older version"):
        assert not is_valid(OLD) and not is_valid(NEW)
        cache("start")
        click_starts("vm-demo", "1.0")
        click_starts("vm-silent", "1.0")
        assert is_valid(OLD)

    with subtest("Update without a network: the old version starts and the user is told"):
        switch(f"{BASE}/specialisation/updated")
        cache("stop")
        click_starts("vm-demo", "1.0")
        machine.succeed(
            f"head -n 1 {NOTIFICATIONS} | grep -F -- '--urgency=normal' | "
            "grep -F 'Old version opened: Vm Demo 1.0 The update to 2.0 is downloading. It opens next time.'"
        )
        wait_for_notification("The update of Vm Demo could not be downloaded You are still using 1.0.")
        assert "1.0 in use, update to 2.0 missing, the last download failed" in state(), state()

    with subtest("Nobody can be told: the old version does not start"):
        status, out = click("vm-demo", can_tell=False)
        assert status == 1, f"exit status {status}: {out}"
        assert "this is" not in out, out
        assert "Could not download vm-demo" in out, out
        cache("start")
        click_starts("vm-silent", "2.0", can_tell=False)

    with subtest("Two clicks, one download, and it is killed halfway"):
        # The cache accepts connections, but does not answer
        machine.succeed("systemctl kill --signal=STOP binary-cache.service")
        click_starts("vm-demo", "1.0")
        machine.wait_until_succeeds(f"pgrep -u alice -f 'nix-store --realise {NEW}'", timeout=30)
        assert "1.0 in use, update to 2.0 is downloading" in state(), state()
        click_starts("vm-demo", "1.0")
        wait_for_notification("The update to 2.0 is downloading again. The last attempt failed: ")
        count = machine.succeed(f"pgrep -c -u alice -f 'nix-store --realise {NEW}'").strip()
        assert count == "1", count
        machine.succeed("pkill -KILL -u alice -f 'nix-store --realise|deferred-vm-demo|bin/vm-demo'")
        machine.succeed("systemctl kill --signal=CONT binary-cache.service")
        assert "1.0 in use, update to 2.0 missing" in state(), state()
        assert not is_valid(NEW)

    with subtest("The download survives the end of the app and of its terminal"):
        machine.succeed("systemctl kill --signal=STOP binary-cache.service")
        out = machine.succeed(as_alice("script -qec vm-demo /dev/null"))
        lines = [line.strip() for line in out.splitlines() if line.strip()]
        assert lines == [
            "deferred-apps: Old version opened: vm-demo 1.0. The update to 2.0 is downloading again. "
            "The last attempt failed: Could not download vm-demo: no network connection to the server.",
            "this is vm-demo 1.0",
        ], out
        assert not is_valid(NEW)
        machine.succeed("systemctl kill --signal=CONT binary-cache.service")
        machine.wait_until_succeeds(f"nix-store --check-validity {NEW}", timeout=60)
        machine.wait_until_fails("pgrep -u alice -f bin/vm-demo", timeout=30)

    with subtest("Both versions are protected until the new one has started"):
        machine.succeed("nix-collect-garbage", f"test -L {ROOTS}/.update-vm-demo")
        assert is_valid(OLD) and is_valid(NEW)
        cache("stop")
        click_starts("vm-demo", "2.0")
        machine.fail(f"test -e {NOTIFICATIONS}")
        machine.succeed("nix-collect-garbage")
        assert not is_valid(OLD) and is_valid(NEW)
        machine.fail(f"test -L {ROOTS}/.update-vm-demo")
        assert "downloaded, protected for 59 more days" in state(), state()

    with subtest("Rollback: the newer version does not start in place of the older"):
        switch(BASE)
        status, out = click("vm-demo")
        assert status == 1 and "this is" not in out, out
        cache("start")
        click_starts("vm-demo", "1.0")
        # And back again
        switch(f"{BASE}/specialisation/updated")
        machine.succeed("nix-collect-garbage")
        assert not is_valid(NEW)
        click_starts("vm-demo", "2.0")

    with subtest("keepFor: the protection ends when the app was not used for 60 days"):
        machine.wait_until_succeeds(user_unit("is-active deferred-apps-keep-for.timer"), timeout=30)
        link = f"{ROOTS}/vm-demo"
        # Links from the time before keepFor can have an old date
        machine.succeed(f"rm -f {ROOTS}/../keep-for", f"touch -h -d '61 days ago' {link}")
        machine.succeed(user_unit("start deferred-apps-keep-for.service"))
        machine.succeed(f"test -L {link}")
        machine.succeed(f"touch -h -d '61 days ago' {ROOTS}/vm-silent")
        machine.succeed(f"touch -h -d '61 days ago' {link}")
        # A launch renews it
        click_starts("vm-demo", "2.0")
        machine.succeed(user_unit("start deferred-apps-keep-for.service"))
        machine.succeed(f"test -L {link}")
        machine.fail(f"test -L {ROOTS}/vm-silent")

        machine.succeed(f"touch -h -d '59 days ago' {link}")
        machine.succeed(user_unit("start deferred-apps-keep-for.service"))
        machine.succeed("nix-collect-garbage")
        assert is_valid(NEW) and not is_valid(SILENT_NEW)

        machine.succeed(f"touch -h -d '61 days ago' {link}")
        machine.succeed(user_unit("start deferred-apps-keep-for.service"))
        machine.fail(f"test -L {link}")
        machine.succeed("nix-collect-garbage")
        assert not is_valid(NEW)
        # It is a normal first launch again
        click_starts("vm-demo", "2.0")
        machine.succeed(f"test -L {link}")

    with subtest("openAfterDownload: the app is protected while the question is open"):
        machine.succeed("systemctl kill --signal=STOP binary-cache.service")
        machine.execute(f"rm -f {NOTIFICATIONS}")
        # The launcher, but this short download counts as a long one
        machine.succeed(
            "sed 's/^_deferred_LONG_DOWNLOAD=45 /_deferred_LONG_DOWNLOAD=0 /' "
            "$(readlink -f /run/current-system/sw/bin/vm-asking) > /tmp/vm-asking",
            "grep '^_deferred_LONG_DOWNLOAD=0 ' /tmp/vm-asking",
            "chmod 755 /tmp/vm-asking",
        )
        command = (
            "export XDG_RUNTIME_DIR=/run/user/$(id -u) PATH=${notifySend}/bin:$PATH; "
            "/tmp/vm-asking > asked 2>&1 < /dev/null &"
        )
        machine.succeed(f"su - alice -c {shlex.quote(command)}")
        machine.succeed("sleep 3")
        machine.succeed("systemctl kill --signal=CONT binary-cache.service")
        wait_for_notification("Vm Asking is ready")
        machine.succeed("nix-collect-garbage")
        assert is_valid(ASKING)
        machine.fail("grep 'this is' /home/alice/asked")
        machine.succeed("su - alice -c 'touch open'")
        machine.wait_until_succeeds("grep 'this is vm-asking 1.0' /home/alice/asked", timeout=30)
        machine.succeed("nix-collect-garbage")
        assert not is_valid(ASKING)
  '';
}
