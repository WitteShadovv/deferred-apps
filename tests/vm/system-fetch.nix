# System fetch service: users outside allowed-users download listed apps, and
# nothing else. Includes attempts to become root through the units, with the
# feature never enabled, enabled, and switched off again.
#
# See ./first-launch.nix for how the apps are kept out of the machine.
{ pkgs, self }:

let
  inherit (pkgs) lib;

  cachePort = 8080;

  mkDemo =
    pname:
    let
      message = pkgs.writeText "${pname}-message" "message from ${pname}\n";
    in
    pkgs.runCommand "${pname}-1.0"
      {
        inherit pname;
        meta.mainProgram = pname;
      }
      ''
        mkdir -p "$out/bin"
        cat > "$out/bin/${pname}" <<'SCRIPT'
        #!${pkgs.runtimeShell}
        while read -r line; do echo "$line uid=$UID"; done < ${message}
        SCRIPT
        chmod +x "$out/bin/${pname}"
      '';

  demo = mkDemo "vm-demo";
  rooted = mkDemo "vm-rooted";
  parallel = mkDemo "vm-parallel";
  slow = mkDemo "vm-slow";
  # In the cache, but not on the administrator's list
  unlisted = mkDemo "vm-unlisted";

  binaryCache =
    (pkgs.mkBinaryCache {
      rootPaths = [
        demo
        rooted
        parallel
        slow
        unlisted
      ];
    }).overrideAttrs
      { unsafeDiscardReferences.out = true; };

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-system-fetch";

  nodes.machine = {
    imports = [
      self.nixosModules.default
      # nixosModules.default may import it as well, which does no harm
      ../../modules/system-fetch.nix
    ];

    programs.deferredApps = {
      enable = true;
      iconTheme.enable = false;
      cliPackages = [
        demo
        parallel
        slow
      ];
      extraApps.vm-rooted = {
        package = rooted;
        gcRoot = true;
        cliOnly = true;
      };
    };

    # The machine boots with the feature off
    specialisation = {
      on.configuration.programs.deferredApps.systemFetch = {
        enable = true;
        timeout = 15;
      };
      # A later change by the administrator: one app less, the others
      # with a GC root, members only
      changed.configuration.programs.deferredApps = {
        extraApps = lib.mkForce { };
        gcRoot = true;
        systemFetch = {
          enable = true;
          group = "fetchers";
        };
      };
    };

    users.groups.fetchers = { };
    users.users = {
      alice.isNormalUser = true;
      bob = {
        isNormalUser = true;
        extraGroups = [ "fetchers" ];
      };
    };

    # The way systemd-run would go to get root
    security.polkit.enable = true;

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
    };

    systemd.services.binary-cache = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString cachePort}";
    };

    documentation.enable = false;
  };

  testScript = ''
    import shlex

    DEMO = "${plain demo.outPath}"
    ROOTED = "${plain rooted.outPath}"
    PARALLEL = "${plain parallel.outPath}"
    SLOW = "${plain slow.outPath}"
    UNLISTED = "${plain unlisted.outPath}"
    SOCKET = "/run/deferred-apps/fetch.sock"
    LOCKS = "/var/lib/deferred-apps-fetch/locks"
    ROOTS = "/var/lib/deferred-apps-fetch/gcroots"
    SOCAT = "${lib.getExe pkgs.socat}"


    def as_user(user: str, command: str) -> str:
        return f"su - {user} -c {shlex.quote(command)} 2>&1"


    def fetch(name: str) -> str:
        return f"deferred-apps-fetch {shlex.quote(name)}"


    def refused(user: str, command: str, reason: str) -> None:
        status, out = machine.execute(as_user(user, command))
        assert status != 0, f"{command} succeeded: {out}"
        assert reason in out, out


    def send(user: str, data: str) -> str:
        """Talk to the socket without the client program."""
        return machine.execute(
            as_user(user, f"printf %b {shlex.quote(data)} | {SOCAT} -t 60 - UNIX-CONNECT:{SOCKET}")
        )[1]


    def said_ok(answer: str) -> bool:
        """Whether the service said ok. An error message can contain these letters too, as "Broken pipe" does."""
        return "ok" in answer.splitlines()


    def connect_idle() -> None:
        """Have alice open a connection and send nothing."""
        machine.succeed(
            f"systemd-run --quiet --uid=alice /bin/sh -c '/run/current-system/sw/bin/sleep 60 | {SOCAT} - UNIX-CONNECT:{SOCKET}'"
        )


    def fetch_in_background(name: str) -> None:
        """Have bob request an app while the cache does not answer."""
        machine.succeed(
            "systemctl kill -s STOP binary-cache.service",
            f"rm -f /tmp/{name}.out",
            f"(su - bob -c 'deferred-apps-fetch {name}; echo rc=$?' > /tmp/{name}.out 2>&1 &)",
        )
        machine.wait_until_succeeds("pgrep -u deferred-apps-fetch -x nix-store")


    def valid(path: str) -> bool:
        return machine.execute(f"nix-store --check-validity {path}")[0] == 0


    def switch(system: str) -> None:
        machine.succeed(f"{system}/bin/switch-to-configuration test >&2")
        # Nothing may be left failed, or an administrator's switch would fail
        machine.succeed("test -z \"$(systemctl --failed --no-legend)\" || { systemctl --failed; false; }")


    def attack(state: str) -> None:
        """Try to have root run a command under every unit name of the feature."""
        with subtest(f"No way to root: {state}"):
            for unit in [
                "deferred-apps-fetch@evil.service",
                "deferred-apps-fetch@0-1-1000.service",
                "deferred-apps-fetch.service",
                "deferred-apps-fetch-clean.service",
                "deferred-fetch@evil.service",
            ]:
                for how in ["", "--on-active=1 ", "--uid=deferred-apps-fetch "]:
                    status, out = machine.execute(
                        as_user(
                            "alice",
                            f"systemd-run --no-ask-password {how}--unit={unit} "
                            "/run/current-system/sw/bin/touch /tmp/escalated",
                        )
                    )
                    assert status != 0, f"{state}: systemd-run {how}{unit}: {out}"
                for verb in ["start", "stop", "restart"]:
                    status, out = machine.execute(
                        as_user("alice", f"systemctl --no-ask-password {verb} {unit}")
                    )
                    assert status != 0, f"{state}: systemctl {verb} {unit}: {out}"
            machine.succeed("sleep 2")
            machine.fail("test -e /tmp/escalated")


    machine.wait_for_unit("multi-user.target")
    machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")
    base = machine.succeed("readlink -f /run/current-system").strip()

    with subtest("Without the feature, a user outside allowed-users gets nothing"):
        machine.fail(f"test -e {SOCKET}")
        for path in [DEMO, ROOTED, PARALLEL, SLOW, UNLISTED]:
            assert not valid(path), path
        machine.fail(as_user("alice", "vm-demo"))
        machine.fail(as_user("alice", fetch("vm-demo")))
        assert not valid(DEMO)

    attack("never enabled")

    # Shows that the attack is a real one: it works for those who may do it
    machine.succeed(
        "systemd-run --wait --unit=deferred-apps-fetch@control.service touch /tmp/control",
        "test -e /tmp/control",
    )

    switch(f"{base}/specialisation/on")
    machine.wait_for_unit("deferred-apps-fetch.socket")

    with subtest("Names that are not on the list are refused"):
        unlisted = "not on the administrator's list"
        malformed = "not a valid app name"
        for name, reason in {
            "vm-unlisted": unlisted,
            "vm-dem": unlisted,
            "vm-demo.service": unlisted,
            "../gcroots/vm-demo": malformed,
            "/etc/passwd": malformed,
            UNLISTED: malformed,
            UNLISTED.removeprefix("/nix/store/"): unlisted,
            "--add-root": malformed,
            "-r": malformed,
            "vm-demo vm-unlisted": malformed,
            "$(id)": malformed,
            "*": malformed,
            "": malformed,
            "a" * 129: malformed,
        }.items():
            refused("alice", fetch(name), reason)
        out = send("alice", f"vm-unlisted\\n{UNLISTED}\\n")
        assert not said_ok(out), out
        # Bash drops NUL bytes, what is left is still only a name
        out = send("alice", f"--add-root\\0/tmp/x\\n{UNLISTED}\\n")
        assert not said_ok(out), out
        for path in [DEMO, UNLISTED]:
            assert not valid(path), path

    with subtest("A user outside allowed-users downloads and starts a listed app"):
        machine.fail(as_user("alice", f"nix-store -r {DEMO}"))
        machine.succeed(as_user("alice", fetch("vm-demo")))
        assert valid(DEMO)
        out = machine.succeed(as_user("alice", "vm-demo"))
        assert "message from vm-demo uid=1000" in out, out
        # Still no access to the daemon itself
        machine.fail(as_user("alice", f"nix-store -r {UNLISTED}"))
        assert not valid(UNLISTED)

    with subtest("Other users cannot hold the lock of an app"):
        machine.succeed(f"test -f {LOCKS}/vm-demo")
        for user in ["alice", "nobody"]:
            hold = f"exec 9<{LOCKS}/vm-demo; flock -x 9 && echo held && exec sleep 60"
            machine.succeed(f"(runuser -u {user} -- sh -c {shlex.quote(hold)} > /tmp/hold-{user} 2>&1 &)")
            out = machine.wait_until_succeeds(f"grep . /tmp/hold-{user}")
            assert "Permission denied" in out and "held" not in out, out
        machine.succeed(as_user("bob", fetch("vm-demo")))

    attack("enabled")

    with subtest("The service has no privileges"):
        # A silent connection keeps an instance alive long enough to look at it
        connect_idle()
        pid = machine.wait_until_succeeds("pgrep -u deferred-apps-fetch -o -f system-fetch").strip()
        status = machine.succeed(f"cat /proc/{pid}/status")
        for line in ["CapEff:\t0000000000000000", "CapBnd:\t0000000000000000", "NoNewPrivs:\t1", "Seccomp:\t2"]:
            assert line in status, status

    with subtest("Parallel requests for one app download it once"):
        machine.succeed(
            "pids=; for i in 1 2 3 4; do for u in alice bob; do "
            "su - $u -c 'deferred-apps-fetch vm-parallel' & pids=\"$pids $!\"; done; done; "
            "for p in $pids; do wait $p || exit 1; done"
        )
        assert valid(PARALLEL)
        hash = PARALLEL.removeprefix("/nix/store/").split("-")[0]
        started = machine.succeed("journalctl -o cat -u 'deferred-apps-fetch@*' | grep -c 'fetching vm-parallel'")
        assert int(started) == 8, started
        url = machine.succeed(
            f"${lib.getExe pkgs.curl} -s http://127.0.0.1:${toString cachePort}/{hash}.narinfo | sed -n 's/^URL: //p'"
        ).strip()
        assert url.startswith("nar/"), url
        served = machine.succeed(f"journalctl -o cat -u binary-cache | grep -c 'GET /{url}'")
        assert int(served) == 1, served

    with subtest("One user cannot take all the places, and idle requests end"):
        machine.wait_until_fails("pgrep -u deferred-apps-fetch -f system-fetch")
        for _ in range(4):
            connect_idle()
        machine.wait_until_succeeds("test $(pgrep -u deferred-apps-fetch -c -f system-fetch) = 4")
        # The fifth connection is closed without an answer
        out = send("alice", "vm-demo\\n")
        assert not said_ok(out), f"a fifth request of one user was served: {out}"
        # Another user still gets an answer, and the check above would notice one
        out = send("bob", "vm-demo\\n")
        assert said_ok(out), out
        machine.succeed(as_user("bob", fetch("vm-demo")))
        # alice's client tries again until her idle requests have timed out
        machine.succeed(as_user("alice", fetch("vm-demo")))

    with subtest("A stalled download is given up, and the next one works"):
        machine.succeed("systemctl kill -s STOP binary-cache.service")
        refused("alice", fetch("vm-slow"), "the download failed")
        machine.succeed("systemctl kill -s CONT binary-cache.service")
        machine.succeed(as_user("alice", fetch("vm-slow")))
        assert valid(SLOW)

    with subtest("GC roots as the administrator chose"):
        machine.succeed(as_user("alice", fetch("vm-rooted")))
        assert machine.succeed(f"ls {ROOTS}").split() == ["vm-rooted"]
        assert machine.succeed(f"readlink {ROOTS}/vm-rooted").strip() == ROOTED
        machine.succeed("nix-collect-garbage >&2")
        assert valid(ROOTED)
        assert not valid(DEMO)
        assert "message from vm-rooted" in machine.succeed(as_user("bob", "vm-rooted"))

    with subtest("A changed list and group take effect with the switch"):
        switch(f"{base}/specialisation/changed")
        assert machine.succeed(f"ls {ROOTS}").strip() == ""
        refused("alice", fetch("vm-demo"), "You may not use the fetch service")
        assert "Permission denied" in send("alice", "vm-demo\\n")
        refused("bob", fetch("vm-rooted"), "not on the administrator's list")
        machine.succeed(as_user("bob", fetch("vm-demo")))

    with subtest("A running download survives a switch, but leaves no unwanted GC root"):
        # vm-parallel has a root in this configuration and none in the next
        assert not valid(PARALLEL)
        fetch_in_background("vm-parallel")
        switch(f"{base}/specialisation/on")
        machine.succeed("pgrep -u deferred-apps-fetch -x nix-store")
        machine.succeed("systemctl kill -s CONT binary-cache.service")
        machine.wait_until_succeeds("grep -qx rc=0 /tmp/vm-parallel.out", timeout=60)
        assert valid(PARALLEL)
        roots = machine.succeed(f"ls {ROOTS}").split()
        assert roots == [], roots

    with subtest("Switched off, nothing is left to talk to"):
        assert not valid(SLOW)
        fetch_in_background("vm-slow")
        switch(base)
        machine.fail("pgrep -u deferred-apps-fetch")
        machine.succeed("systemctl kill -s CONT binary-cache.service")
        machine.wait_until_succeeds("grep -q rc= /tmp/vm-slow.out", timeout=60)
        # Stopped with the service, not by the time limit
        out = machine.succeed("cat /tmp/vm-slow.out")
        assert "rc=1" in out and "the download failed" not in out, out
        machine.fail(f"test -e {SOCKET}")
        machine.fail("systemctl cat deferred-apps-fetch@.service")
        machine.fail("grep -q deferred-apps-fetch /etc/nix/nix.conf")

    attack("switched off again")
  '';
}
