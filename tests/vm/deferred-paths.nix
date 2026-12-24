# Folders that download themselves: what triggers a download and what does not, what
# readers see during it and when it fails, garbage collection, and switches while a
# folder is in use. Users may not use the Nix daemon themselves.
#
# See ./first-launch.nix for how the packages are kept out of the machine.
{ pkgs, self }:

let
  inherit (pkgs) lib;

  cachePort = 8080;

  mkDemo =
    name:
    pkgs.runCommand "vm-${name}" { } ''
      mkdir -p "$out/bin" "$out/sub"
      echo "content of ${name}" > "$out/file"
      echo "deep in ${name}" > "$out/sub/deep"
    '';
  docs = mkDemo "docs";
  docsUpdate = mkDemo "docs-update";
  sdk = mkDemo "sdk";

  # In no cache. The recipe has no dependencies, so that the machine can build it
  # without a compiler.
  recipeSource = builtins.toFile "local.nix" ''
    { shell, system }:
    derivation {
      name = "vm-local";
      inherit system;
      builder = shell;
      args = [ "-c" "mkdir $out; echo built here > $out/file" ];
      PATH = "/run/current-system/sw/bin";
    }
  '';
  local = import recipeSource {
    inherit (pkgs.stdenv.hostPlatform) system;
    shell = plain pkgs.runtimeShell;
  };

  binaryCache =
    (pkgs.mkBinaryCache {
      rootPaths = [
        docs
        docsUpdate
        sdk
      ];
    }).overrideAttrs
      { unsafeDiscardReferences.out = true; };

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-deferred-paths";

  nodes.machine = {
    imports = [ self.nixosModules.default ];

    programs.deferredApps = {
      enable = true;
      cli.enable = true;
      iconTheme.enable = false;
      paths = { inherit docs sdk; };
      pathSettings.idleTimeout = 10;
    };

    specialisation = {
      updated.configuration.programs.deferredApps.paths.docs = lib.mkForce docsUpdate;
      kept.configuration.programs.deferredApps.pathSettings = {
        gcRoot = true;
        timeout = 15;
      };
      recipe.configuration = {
        programs.deferredApps = {
          paths = lib.mkForce { inherit local; };
          pathSettings.keepDrv = true;
        };
        # As text only: the test driver would build it for the machine otherwise
        environment.etc."deferred-apps/path-recipes/local".source = lib.mkForce (plain local.drvPath);
      };
      off.configuration.programs.deferredApps.paths = lib.mkForce { };
    };

    # Not collected by the garbage collections of the test
    environment.etc."local.nix".source = recipeSource;

    users.users.alice.isNormalUser = true;
    services.locate.enable = true;

    virtualisation = {
      writableStore = true;
      memorySize = 1536;
      cores = 2;
    };

    nix.settings = {
      allowed-users = [ "root" ];
      # `trusted=1` waives signatures for this cache only.
      substituters = lib.mkForce [ "http://127.0.0.1:${toString cachePort}?trusted=1" ];
      connect-timeout = 2;
      download-attempts = 1;
      # The recipe above uses the shell of the machine
      sandbox = false;
    };

    systemd.services.binary-cache = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString cachePort}";
    };

    documentation.enable = false;
  };

  testScript = ''
    import shlex

    DOCS = "${plain docs.outPath}"
    UPDATE = "${plain docsUpdate.outPath}"
    SDK = "${plain sdk.outPath}"
    LOCAL = "${plain local.outPath}"
    ROOTS = "/var/lib/deferred-apps-paths"


    def as_user(command: str) -> str:
        return f"su - alice -c {shlex.quote(command)} 2>&1"


    def valid(path: str) -> bool:
        return machine.execute(f"nix-store --check-validity {path}")[0] == 0


    def mounted(name: str) -> bool:
        return machine.execute(f"systemctl is-active deferred-{name}.mount")[0] == 0


    def folder_state(name: str) -> str:
        """What `deferred-apps status` says about a folder. It must never hang."""
        out = machine.succeed("timeout 30 deferred-apps status")
        line = next(line for line in out.splitlines() if line.startswith(f"/deferred/{name} "))
        return line.split(maxsplit=1)[1].rsplit("  ", 1)[0].strip()


    def forget() -> None:
        """Unmount the folders and delete their content."""
        machine.succeed("systemctl stop deferred-docs.mount deferred-sdk.mount")
        machine.wait_until_fails("ls -d /run/deferred-apps-paths/*/root")
        machine.succeed(f"nix-store --delete {DOCS} {UPDATE} {SDK} >&2 || true")
        for path in [DOCS, UPDATE, SDK]:
            assert not valid(path), path


    def switch(name: str) -> None:
        machine.succeed(f"{base}{name}/bin/switch-to-configuration test >&2")
        machine.succeed("test -z \"$(systemctl --failed --no-legend)\" || { systemctl --failed; false; }")


    def read_in_background(tag: str) -> None:
        machine.succeed(
            f"(su - alice -c 'cat /deferred/docs/file; echo rc=$?' > /tmp/{tag} 2>&1 &)"
        )
        machine.wait_until_succeeds("pgrep -u deferred-apps-paths -x nix-store")


    def pause_cache() -> None:
        machine.succeed("systemctl kill -s STOP binary-cache.service")


    def resume_cache() -> None:
        machine.succeed("systemctl kill -s CONT binary-cache.service")


    machine.wait_for_unit("multi-user.target")
    machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")
    base = machine.succeed("readlink -f /run/current-system").strip()

    with subtest("Looking at the folders from outside downloads nothing"):
        closure = machine.succeed("nix-store -qR /run/current-system")
        for path in [DOCS, UPDATE, SDK]:
            assert path not in closure, path
        for command in [
            "ls -la /deferred",
            "stat /deferred/docs",
            "test -d /deferred/docs",
            "bash -c 'echo /deferred/*/'",
            "find / -xdev -name nothing",
            "du -shx /deferred",
            "df",
            "tar --exclude=/deferred -cf /dev/null /deferred /etc/hostname",
            "systemctl start update-locatedb.service",
            "deferred-apps status",
            "deferred-apps doctor --json",
        ]:
            machine.succeed(f"{command} >&2")
            assert not valid(DOCS) and not valid(SDK), command

    with subtest("Documented exceptions: these do download"):
        for command in [
            "find /deferred -name nothing",
            "tar --one-file-system -cf /dev/null /deferred",
            "df -a",
        ]:
            machine.succeed(f"{command} >&2")
            assert valid(DOCS) and valid(SDK), command
            forget()

    with subtest("A user outside allowed-users reads a file"):
        machine.fail(as_user(f"nix-store -r {DOCS}"))
        assert not valid(DOCS)
        out = machine.succeed(as_user("cat /deferred/docs/file"))
        assert "content of docs" in out, out
        assert not valid(SDK), "another folder was downloaded too"
        assert folder_state("docs") == "downloaded, protected", folder_state("docs")
        assert folder_state("sdk") == "not downloaded", folder_state("sdk")
        machine.fail("touch /deferred/docs/new")

    with subtest("Garbage collection spares a mounted folder, and takes an idle one"):
        machine.succeed("nix-collect-garbage >&2", "grep -q content /deferred/docs/file")
        machine.wait_until_succeeds("! systemctl is-active deferred-docs.mount", timeout=60)
        machine.wait_until_fails("systemctl is-active deferred-path-docs.service")
        machine.succeed("nix-collect-garbage >&2")
        assert not valid(DOCS)
        machine.succeed(as_user("grep content /deferred/docs/file"))

    with subtest("Readers wait, can be interrupted, and all get the content"):
        forget()
        pause_cache()
        for tag in ["one", "two"]:
            read_in_background(tag)
        # Ctrl+C
        status, _ = machine.execute(as_user("timeout -s INT -k 5 2 cat /deferred/docs/file"))
        assert status == 124, status
        # The kernel also holds who only asks for the attributes of this folder now
        machine.fail("timeout 3 ls -l /deferred")
        machine.succeed("ls /deferred", "stat /deferred/sdk")
        assert folder_state("docs") == "downloading", folder_state("docs")
        machine.succeed("find / -xdev -path /deferred -prune -o -name nothing")
        machine.succeed("systemd-run --wait --pipe -p ProtectSystem=strict -p PrivateTmp=yes true")
        out = machine.succeed(as_user("systemctl status deferred-path-docs.service || true"))
        assert "activating" in out and DOCS in out, out
        out = machine.succeed("journalctl -o cat -u deferred-path-docs.service")
        assert "/deferred/docs: downloading" in out, out
        machine.sleep(30)
        for tag in ["one", "two"]:
            machine.fail(f"grep rc= /tmp/{tag}")
        resume_cache()
        for tag in ["one", "two"]:
            machine.wait_until_succeeds(f"grep -x rc=0 /tmp/{tag}", timeout=60)
            machine.succeed(f"grep 'content of docs' /tmp/{tag}")

    with subtest("Without a network there is an error, and later attempts work without root"):
        forget()
        machine.succeed("systemctl stop binary-cache.service")
        # More often than the start limit of systemd
        for _ in range(8):
            status, out = machine.execute(as_user("timeout 60 cat /deferred/docs/file"))
            assert status == 1 and "No such device" in out, out
        machine.succeed("systemctl is-active deferred-docs.automount")
        machine.succeed("systemctl is-failed deferred-path-docs.service")
        assert folder_state("docs") == "not downloaded, the last download failed", folder_state("docs")
        machine.succeed("deferred-apps doctor | grep '/deferred/docs: the last download failed'")
        out = machine.succeed("journalctl -o cat -u deferred-path-docs.service")
        assert "/deferred/docs: the download failed" in out, out
        machine.succeed("systemctl start binary-cache.service")
        machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")
        machine.succeed(as_user("grep content /deferred/docs/file"))

    with subtest("The computer can go to sleep during a download"):
        forget()
        pause_cache()
        read_in_background("sleep")
        # After the error, programs try the next file, in this folder or another one
        machine.succeed(
            "(su - alice -c 'cat /deferred/docs/file /deferred/docs/sub/deep "
            "/deferred/sdk/file /deferred/sdk/sub/deep' > /tmp/sleep-many 2>&1 &)"
        )
        machine.sleep(1)
        # Freezes all programs for a few seconds, instead of really sleeping
        machine.succeed("echo freezer > /sys/power/pm_test")
        machine.succeed("systemctl start systemd-suspend.service")
        machine.succeed("grep 'No such device' /tmp/sleep")
        machine.fail("dmesg | grep 'refusing to freeze'")
        assert machine.succeed("grep -c 'No such device' /tmp/sleep-many").strip() == "4"
        machine.wait_until_fails("test -e /run/deferred-apps-paths.sleeping")
        machine.succeed("test -z \"$(systemctl --failed --no-legend 'deferred-paths-*')\"")
        resume_cache()
        machine.succeed(as_user("grep content /deferred/docs/file"))

    # In use by a process, and by a service that systemd would stop with the mount
    machine.succeed(
        "systemd-run --unit=user-of-docs --working-directory=/deferred/docs "
        "-p Environment=PATH=/run/current-system/sw/bin "
        "/run/current-system/sw/bin/sh -c 'while sleep 1; do cat sub/deep || exit 1; done'"
    )

    with subtest("An update does not disturb a folder in use"):
        machine.sleep(25)
        assert mounted("docs"), "idle timeout despite use"
        switch("/specialisation/updated")
        machine.succeed("systemctl is-active user-of-docs", "nix-collect-garbage >&2")
        assert "content of docs\n" == machine.succeed("cat /deferred/docs/file")
        out = machine.succeed("journalctl -o cat -u deferred-paths-refresh.service")
        assert "/deferred/docs: in use" in out, out
        assert folder_state("docs") == "update waiting", folder_state("docs")
        machine.sleep(2)
        machine.succeed("systemctl is-active user-of-docs", "systemctl stop user-of-docs")
        machine.wait_until_succeeds("! systemctl is-active deferred-docs.mount", timeout=60)
        assert "content of docs-update\n" == machine.succeed("cat /deferred/docs/file")

    with subtest("An update replaces a folder that is not in use at once"):
        switch("")
        assert "content of docs\n" == machine.succeed("cat /deferred/docs/file")

    with subtest("Switches while a program reads the folder again and again"):
        both = "nix-store --realise " + DOCS + " " + UPDATE + " --add-root /root/both"
        machine.succeed(both + " >&2")
        machine.succeed(
            "systemd-run --unit=reader --uid=alice -p Environment=PATH=/run/current-system/sw/bin "
            "/run/current-system/sw/bin/sh -c "
            "'while :; do cat /deferred/docs/file || echo read-error; sleep 0.01; done'"
        )
        for round in range(8):
            wanted, system = [(UPDATE, "/specialisation/updated"), (DOCS, "")][round % 2]
            switch(system)
            shown = machine.succeed("cat /deferred/docs/file").strip()
            root = machine.succeed("readlink /run/deferred-apps-paths/docs/root").strip()
            assert shown == f"content of {root.split('-vm-')[1]}", (shown, root)
            if root != wanted:
                # The file was open just when the folder should be replaced
                run = machine.succeed("systemctl show -P InvocationID deferred-paths-refresh").strip()
                out = machine.succeed(f"journalctl -o cat _SYSTEMD_INVOCATION_ID={run}")
                assert "/deferred/docs: in use" in out, (root, wanted, out)
        # What is mounted survives a garbage collection
        machine.succeed("rm /root/both*", "nix-collect-garbage >&2")
        machine.succeed("grep 'content of docs' /deferred/docs/file")
        machine.succeed("systemctl stop reader")
        machine.fail("journalctl -o cat -u reader | grep -x read-error")
        machine.succeed("systemctl is-active deferred-docs.automount")

    with subtest("A switch during a download delivers the new version"):
        forget()
        pause_cache()
        read_in_background("switched")
        switch("/specialisation/updated")
        machine.fail("grep rc= /tmp/switched")
        resume_cache()
        machine.wait_until_succeeds("grep -x rc=0 /tmp/switched", timeout=60)
        machine.succeed("grep 'content of docs-update' /tmp/switched")

    with subtest("gcRoot keeps an idle folder, until it is no longer wanted"):
        switch("/specialisation/kept")
        forget()
        machine.succeed(as_user("cat /deferred/docs/file"))
        machine.wait_until_succeeds("! systemctl is-active deferred-docs.mount", timeout=60)
        machine.succeed("nix-collect-garbage >&2")
        assert valid(DOCS)
        assert machine.succeed(f"ls {ROOTS}").split() == ["docs"]
        assert folder_state("docs") == "downloaded, protected", folder_state("docs")

    with subtest("A stalled download ends with the time limit"):
        assert not valid(SDK)
        pause_cache()
        status, out = machine.execute(as_user("timeout 60 cat /deferred/sdk/file"))
        assert status == 1 and "No such device" in out, out
        machine.wait_until_fails("pgrep -u deferred-apps-paths")
        resume_cache()
        machine.succeed(as_user("cat /deferred/sdk/file"))

    with subtest("Switching to other settings removes the GC roots"):
        switch("")
        assert machine.succeed(f"ls {ROOTS}").strip() == ""

    with subtest("Not in a cache: built with keepDrv"):
        machine.succeed(
            "nix-instantiate /etc/local.nix --argstr system ${pkgs.stdenv.hostPlatform.system} "
            "--argstr shell ${plain pkgs.runtimeShell} >&2"
        )
        switch("/specialisation/recipe")
        assert not valid(LOCAL)
        out = machine.succeed(as_user("cat /deferred/local/file"))
        assert "built here" in out, out

    with subtest("Switched off while in use"):
        switch("")
        machine.succeed("cat /deferred/docs/file")
        machine.succeed("(cd /deferred/docs && exec sleep 1000) >/dev/null 2>&1 &")
        read_pid = machine.wait_until_succeeds("pgrep -x -f 'sleep 1000'").strip()
        switch("/specialisation/off")
        machine.succeed(f"cat /proc/{read_pid}/cwd/sub/deep")
        machine.fail("findmnt -n /deferred/docs", "cat /deferred/docs/file")
        machine.fail("systemctl cat deferred-docs.automount", "deferred-apps status | grep /deferred")
        machine.fail("grep -q deferred-apps-paths /etc/nix/nix.conf")
        assert machine.succeed("find /deferred -type f").strip() == ""
  '';
}
