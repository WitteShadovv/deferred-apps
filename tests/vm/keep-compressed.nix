# End-to-end test of keepCompressed: archives from a signed binary cache, a first launch
# without a network, garbage collection, and systems that contain other paths.
#
# How the apps are kept out of the machine: see ./first-launch.nix.
{ pkgs, self }:

let
  inherit (pkgs) lib;

  cachePort = 8080;

  # The system contains this as well, so it is not archived with the app
  shared = pkgs.writeText "vm-shared" "from the system\n";
  library = pkgs.writeText "vm-library" "from the library\n";

  mkApp =
    pname:
    pkgs.runCommand "${pname}-1.0"
      {
        inherit pname;
        meta.mainProgram = pname;
      }
      ''
        mkdir -p "$out/bin"
        # Compresses well
        head -c 5000000 /dev/zero > "$out/zeros"
        cat > "$out/bin/${pname}" <<'SCRIPT'
        #!${pkgs.runtimeShell}
        read -r a < ${shared}; read -r b < ${library}
        echo "${pname}: $a, $b, uid=$UID args=$*"
        SCRIPT
        chmod +x "$out/bin/${pname}"
      '';
  demo = mkApp "vm-demo";
  other = mkApp "vm-other";
  # No cache has it, like a package that was built on this machine
  localOnly = mkApp "vm-local";

  binaryCache =
    (pkgs.mkBinaryCache {
      rootPaths = [
        demo
        other
      ];
    }).overrideAttrs
      { unsafeDiscardReferences.out = true; };

  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-keep-compressed";

  nodes.machine =
    { config, ... }:
    {
      imports = [ self.nixosModules.default ];

      programs.deferredApps = {
        enable = true;
        packages = [
          demo
          other
          localOnly
        ];
        keepCompressed = [
          "vm-demo"
          "vm-other"
          "vm-local"
        ];
        iconTheme.resolve = false;
        cli.enable = true;
      };

      environment.etc = {
        "vm-shared" = lib.mkIf (config.specialisation != { }) { source = shared; };
        # The cache wants a password, which only root can read
        "nix/netrc" = {
          text = "machine 127.0.0.1 login vm password secret\n";
          mode = "0600";
        };
      };

      # Neither contains the shared file
      specialisation = {
        fewer.configuration.programs.deferredApps.keepCompressed = lib.mkForce [ "vm-demo" ];
        none.configuration.programs.deferredApps.keepCompressed = lib.mkForce [ ];
      };

      users.users.alice.isNormalUser = true;

      virtualisation.writableStore = true;

      nix = {
        settings = {
          # Signatures count here, unlike in the other tests
          substituters = lib.mkForce [ "http://127.0.0.1:${toString cachePort}" ];
          connect-timeout = 2;
          download-attempts = 1;
        };
        # The key is made by the test
        extraOptions = "!include /var/lib/test-key.conf";
      };

      # Not started at boot: the test switches it on and off.
      systemd.services.binary-cache.serviceConfig.ExecStart =
        "${lib.getExe pkgs.darkhttpd} /var/lib/cache --addr 127.0.0.1 --port ${toString cachePort} --auth vm:secret";
      environment.systemPackages = [ pkgs.darkhttpd ];
      system.extraDependencies = [ binaryCache ];

      documentation.enable = false;
    };

  testScript = ''
    import json

    APPS = {
        "vm-demo": "${plain demo.outPath}",
        "vm-other": "${plain other.outPath}",
        "vm-local": "${plain localOnly.outPath}",
    }
    SHARED = "${plain shared}"
    LIBRARY = "${plain library}"
    KEPT = "/var/lib/deferred-apps-compressed"
    ROOTS = f"{KEPT}/roots"
    UNIT = "deferred-apps-compressed.service"
    VIEW = "/run/deferred-apps-compressed"


    def as_alice(command: str) -> str:
        return f"su - alice -c '{command}' 2>&1"


    def launch(app: str) -> str:
        out = machine.succeed(as_alice(f"{app} one two"))
        wanted = f"{app}: from the system, from the library, uid=1000 args=one two"
        assert wanted in out, out
        return out


    def archive(path: str) -> str:
        return f"{KEPT}/nar/{path.split('/')[-1][:32]}.nar"


    def is_file(path: str) -> bool:
        return machine.execute(f"test -e {path}")[0] == 0


    def valid(path: str) -> bool:
        return machine.execute(f"nix-store --check-validity {path}")[0] == 0


    def wait_until_ready(app: str) -> None:
        machine.wait_for_file(f"{KEPT}/ready/{APPS[app].split('/')[-1]}", timeout=600)


    def cache_on() -> None:
        machine.succeed("systemctl start binary-cache.service")
        machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")


    def cache_off() -> None:
        machine.succeed("systemctl stop binary-cache.service")
        machine.wait_for_closed_port(${toString cachePort}, "127.0.0.1")


    def switch(system: str) -> None:
        machine.succeed(f"{system}/bin/switch-to-configuration test >&2")
        machine.succeed("test -z \"$(systemctl --failed --no-legend)\" || { systemctl --failed; false; }")


    def state(app: str) -> dict:
        out = machine.succeed("su - alice -c 'deferred-apps status --json'")
        return next(a for a in json.loads(out)["apps"] if a["name"] == app)


    machine.wait_for_unit("multi-user.target")
    base = machine.succeed("readlink -f /run/current-system").strip()

    with subtest("Without a network, the service waits and nothing fails"):
        machine.wait_until_succeeds(
            f"systemctl status {UNIT} | grep 'Status:.*not every binary cache could be reached.*Trying again later'",
            timeout=300,
        )
        machine.succeed("test -z \"$(systemctl --failed --no-legend)\"")
        for path in APPS.values():
            assert not valid(path), path
        assert not valid(LIBRARY)
        assert state("vm-demo")["compressedCopy"] == "missing"

    with subtest("Its socket can start after it, as in a switch"):
        machine.succeed(f"systemctl stop {UNIT} deferred-apps-compressed.socket")
        machine.succeed(f"systemctl start {UNIT}", f"systemctl is-active {UNIT}")
        machine.succeed("systemctl start deferred-apps-compressed.socket")

    with subtest("The archives arrive by themselves once there is a network"):
        machine.succeed(
            "cp -r --no-preserve=mode ${plain binaryCache} /var/lib/cache",
            "nix key generate-secret --extra-experimental-features nix-command --key-name vm-1 > /root/key",
            "echo extra-trusted-public-keys = "
            "$(nix key convert-secret-to-public --extra-experimental-features nix-command < /root/key)"
            " > /var/lib/test-key.conf",
            "nix store sign --extra-experimental-features nix-command --all --store file:///var/lib/cache --key-file /root/key",
            "systemctl restart nix-daemon.service",
        )
        cache_on()
        wait_until_ready("vm-demo")
        wait_until_ready("vm-other")
        machine.wait_until_fails(f"systemctl is-active {UNIT}", timeout=300)
        out = machine.succeed(f"journalctl -o cat -u {UNIT}")
        assert f"vm-local: no binary cache of this system has {APPS['vm-local']}" in out, out
        # Only as archives, and small ones
        for path in APPS.values():
            assert not valid(path), path
        assert int(machine.succeed(f"stat -c %s {archive(APPS['vm-demo'])}")) < 100000
        assert is_file(archive(LIBRARY)) and not is_file(archive(SHARED))
        machine.succeed(f"test $(readlink {ROOTS}/{SHARED.split('/')[-1]}) = {SHARED}")
        assert state("vm-demo")["compressedCopy"] == "ready"
        # Nothing of the service runs as root, and all of it belongs to its user
        assert machine.succeed(f"systemctl show -P User {UNIT}").strip() == "deferred-apps-compressed"
        machine.succeed(f"test -z \"$(find {KEPT} ! -user deferred-apps-compressed)\"")
        # Other users cannot change them, and other Nix commands do not use them
        machine.fail(as_alice(f"touch {KEPT}/x"), as_alice(f"touch {KEPT}/nar/x"))
        machine.fail("nix config show substituters --extra-experimental-features nix-command | grep file:")

    cache_off()

    with subtest("The first launch of an ordinary user works offline"):
        out = launch("vm-demo")
        assert "Unpacking vm-demo: " in out, out
        assert "ownload" not in out, out
        assert valid(APPS["vm-demo"])
        assert not is_file("${plain demo.drvPath}")

    with subtest("A damaged archive is replaced after a launch that could not use it"):
        machine.succeed("nix-collect-garbage >&2")
        # The size stays the same
        machine.succeed(
            f"printf X | dd of={archive(LIBRARY)} bs=1 seek=20 conv=notrunc",
            f"touch -d '1 hour ago' {KEPT}/checked",
        )
        cache_on()
        machine.succeed(f"cp {archive(LIBRARY)} /root/damaged")
        launch("vm-demo")
        machine.wait_until_succeeds(
            f"journalctl -o cat -u {UNIT} | grep 'The archive of {LIBRARY} is damaged'", timeout=300
        )
        machine.wait_until_succeeds(f"test -e {archive(LIBRARY)} && ! cmp {archive(LIBRARY)} /root/damaged", timeout=300)
        wait_until_ready("vm-demo")
        machine.wait_until_fails(f"systemctl is-active {UNIT}", timeout=300)
        cache_off()

    with subtest("The Nix daemon cannot be made to write, or to follow links"):
        machine.succeed("nix-collect-garbage >&2")
        machine.fail(f"touch {VIEW}/x")
        # Without this file, Nix creates it in a binary cache
        machine.succeed(f"mv {KEPT}/nix-cache-info /root/nix-cache-info", f"find {KEPT} | sort > /root/before")
        machine.fail(as_alice(f"nix-store --realise {APPS['vm-demo']} --option substituters file://{VIEW}"))
        machine.succeed(f"find {KEPT} | sort | diff /root/before - >&2", f"test -z \"$(find {KEPT} -user root)\"")
        machine.succeed(f"mv /root/nix-cache-info {KEPT}/")
        info = archive(APPS["vm-demo"]).replace("/nar/", "/").replace(".nar", ".narinfo")
        machine.succeed(f"mv {info} /var/lib/info", f"ln -s /var/lib/info {info}")
        machine.fail(as_alice(f"nix-store --realise {APPS['vm-demo']} --option substituters file://{VIEW}"))
        machine.succeed(f"rm {info}", f"mv /var/lib/info {info}")
        # A daemon that is already running sees a new view
        machine.succeed("systemctl is-active nix-daemon.service", f"systemctl restart $(systemd-escape --path --suffix=mount {VIEW})")
        launch("vm-demo")

    with subtest("It works again after a garbage collection"):
        machine.succeed("nix-collect-garbage >&2")
        assert not valid(APPS["vm-demo"]) and not valid(LIBRARY)
        launch("vm-demo")

    with subtest("An archive without a valid signature is not used"):
        info = archive(APPS["vm-other"]).replace("/nar/", "/").replace(".nar", ".narinfo")
        machine.succeed(f"cp {info} /root/info", f"sed -i '/^Sig:/d' {info}")
        status, out = machine.execute(as_alice("vm-other"))
        assert status == 1 and "could not be used, so it has to be downloaded" in out, out
        assert not valid(APPS["vm-other"])
        machine.succeed(f"cp /root/info {info}")
        launch("vm-other")

    with subtest("A system without the shared file, offline: the app still starts"):
        switch(f"{base}/specialisation/fewer")
        machine.wait_until_succeeds(
            f"systemctl status {UNIT} | grep 'Status:.*Trying again later'", timeout=300
        )
        # The archive of the app that was removed from the list is gone, also offline
        assert not is_file(archive(APPS["vm-other"])) and is_file(archive(APPS["vm-demo"]))
        # As after a reboot and the removal of the first generation. The test still
        # needs another system from that.
        machine.succeed(f"ln -s $(readlink -f {base}/specialisation/none) /nix/var/nix/gcroots/test-none")
        machine.succeed("ln -sfn $(readlink -f /run/current-system) /run/booted-system")
        assert SHARED not in machine.succeed("nix-store -qR /run/current-system").split()
        machine.succeed("nix-collect-garbage >&2")
        assert not valid(base) and not valid(APPS["vm-demo"])
        # Only the link of the service keeps it now
        assert valid(SHARED)
        launch("vm-demo")

    with subtest("With a network, the shared file is archived too"):
        cache_on()
        machine.wait_for_file(archive(SHARED), timeout=900)
        machine.wait_until_fails(f"test -e {ROOTS}/{SHARED.split('/')[-1]}", timeout=300)
        cache_off()
        machine.succeed("nix-collect-garbage >&2")
        assert not valid(APPS["vm-demo"]) and not valid(SHARED)
        launch("vm-demo")

    with subtest("Every switch looks again"):
        machine.wait_until_fails(f"systemctl is-active {UNIT}", timeout=300)
        before = machine.succeed(f"journalctl -o cat -u {UNIT} | grep -c 'All apps are ready'").strip()
        switch("/run/current-system")
        machine.wait_until_succeeds(
            f"test $(journalctl -o cat -u {UNIT} | grep -c 'All apps are ready') -gt {before}", timeout=300
        )

    with subtest("A flood of requests does no harm"):
        machine.succeed(as_alice(f"for i in $(seq 300); do echo > {VIEW}-check; sleep 0.02; done"))
        machine.succeed("systemctl is-active deferred-apps-compressed.socket")
        machine.succeed("test -z \"$(systemctl --failed --no-legend)\" || { systemctl --failed; false; }")

    with subtest("Without any name, nothing is left, also while a user has the folder open"):
        machine.succeed(f"systemd-run --uid=alice --working-directory={VIEW} /run/current-system/sw/bin/sleep 1000")
        switch("/nix/var/nix/gcroots/test-none")
        machine.wait_until_fails(f"test -e {KEPT} || test -e {VIEW}/ready || test -e {VIEW}-check", timeout=300)
        assert not is_file(f"/etc/systemd/system/{UNIT}")
  '';
}
