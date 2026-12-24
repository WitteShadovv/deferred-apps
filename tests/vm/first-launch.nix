# End-to-end test of package mode: boot without the app, fetch it from a binary
# cache on first launch, run it, and run it again with the cache switched off.
#
# How the app is kept out of the machine:
#   The VM sees the store of the build sandbox, which holds the closure of this
#   test. A binary cache names the store paths it serves, so Nix would normally
#   count the app as a reference of the cache and pull it into that closure.
#   `unsafeDiscardReferences` on the cache prevents this. The first subtest
#   asserts the result, so a leak fails the test instead of weakening it.
#   (An interactive driver run outside the sandbox sees the host's whole store,
#   so that subtest can fail there if the app was built on the host.)
{ pkgs, self }:

let
  inherit (pkgs) lib;

  cachePort = 8080;

  # A tiny app with a private runtime dependency, so that a launch only succeeds
  # if the closure was fetched and not just the top-level path.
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
        while read -r line; do echo "$line"; done < ${message}
        echo "uid=$UID args=$*"
        SCRIPT
        chmod +x "$out/bin/${pname}"
      '';

  # No GC root: also the control showing that the garbage collection is real.
  demo = mkDemo "vm-demo";
  # gcRoot = true: must survive the garbage collection.
  rooted = mkDemo "vm-rooted";

  binaryCache =
    (pkgs.mkBinaryCache {
      rootPaths = [
        demo
        rooted
      ];
    }).overrideAttrs
      { unsafeDiscardReferences.out = true; };

  # Stands in for Papirus (about 1 GB), which this test does not need.
  iconTheme = pkgs.runCommand "stub-icon-theme" { } ''
    mkdir -p "$out/share/icons/Papirus-Dark/64x64/apps"
    echo '<svg xmlns="http://www.w3.org/2000/svg"/>' \
      > "$out/share/icons/Papirus-Dark/64x64/apps/vm-demo.svg"
  '';

  # Without the context, naming a path here does not add it to the closure.
  plain = builtins.unsafeDiscardStringContext;
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-first-launch";

  nodes.machine = { config, ... }: {
    imports = [ self.nixosModules.default ];

    programs.deferredApps = {
      enable = true;
      packages = [ demo ];
      extraApps.vm-rooted = {
        package = rooted;
        gcRoot = true;
      };
      iconTheme.package = iconTheme;
      cli.enable = true;
    };

    users.users.alice.isNormalUser = true;

    # As in docs/options.md, but the test starts it
    systemd.user.services.demo-at-login = {
      path = [ "/run/current-system/sw" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lib.getExe config.programs.deferredApps.launchers.vm-demo} at login";
      };
    };

    virtualisation.writableStore = true;

    nix.settings = {
      # `trusted=1` waives signatures for this cache only.
      substituters = lib.mkForce [ "http://127.0.0.1:${toString cachePort}?trusted=1" ];
      # Fail fast while the cache is switched off.
      connect-timeout = 2;
      download-attempts = 1;
    };

    # Not started at boot: the test switches it on and off.
    systemd.services.binary-cache.serviceConfig.ExecStart =
      "${lib.getExe pkgs.darkhttpd} ${binaryCache} --addr 127.0.0.1 --port ${toString cachePort}";

    documentation.enable = false;
  };

  testScript = ''
    import json

    DEMO = "${plain demo.outPath}"
    DEMO_DRV = "${plain demo.drvPath}"
    ROOTED = "${plain rooted.outPath}"
    ROOTED_DRV = "${plain rooted.drvPath}"
    GC_ROOT = "/home/alice/.local/share/deferred-apps/gcroots/vm-rooted"


    def as_alice(command: str) -> str:
        return f"su - alice -c '{command}' 2>&1"


    def launch(app: str) -> None:
        # Typed into alice's login shell, as a user would.
        out = machine.succeed(as_alice(f"{app} one two"))
        assert f"message from {app}" in out, out
        assert "uid=1000 args=one two" in out, out


    def launch_must_fail(app: str, path: str) -> None:
        status, out = machine.execute(as_alice(app))
        assert status == 1, f"expected exit status 1, got {status}: {out}"
        assert f"Could not download {app}" in out, out
        assert path in out, out
        assert "message from" not in out, out


    def app_states() -> dict:
        out = machine.succeed("su - alice -c 'deferred-apps status --json'")
        return {app["name"]: app for app in json.loads(out)["apps"]}


    def cache_on() -> None:
        machine.succeed("systemctl start binary-cache.service")
        machine.wait_for_open_port(${toString cachePort}, "127.0.0.1")


    def cache_off() -> None:
        machine.succeed("systemctl stop binary-cache.service")
        machine.wait_for_closed_port(${toString cachePort}, "127.0.0.1")


    def assert_absent(path: str) -> None:
        machine.fail(f"test -e {path}")
        machine.fail(f"nix-store --check-validity {path}")


    machine.wait_for_unit("multi-user.target")
    machine.succeed("test $(id -u alice) = 1000")

    with subtest("Apps are absent from the store and the system closure"):
        closure = machine.succeed("nix-store -qR /run/current-system").split()
        # The wrappers are in the closure, so the query sees what it should.
        assert any(p.endswith("-deferred-vm-demo-1.0") for p in closure), closure
        assert any(p.endswith("-deferred-vm-rooted-1.0") for p in closure), closure
        for path in [DEMO, DEMO_DRV, ROOTED, ROOTED_DRV]:
            assert path not in closure, path
            assert_absent(path)

    with subtest("Launch fails clearly while the cache is unreachable"):
        launch_must_fail("vm-demo", DEMO)
        assert_absent(DEMO)

    with subtest("The deferred-apps command finds the apps"):
        apps = app_states()
        assert set(apps) == {"vm-demo", "vm-rooted"}, apps
        assert all(app["state"] == "not-downloaded" for app in apps.values()), apps
        assert not any(app["protected"] for app in apps.values()), apps
        out = machine.succeed(as_alice("deferred-apps doctor"))
        assert "2 app(s) found" in out, out
        assert "the Nix store answers" in out, out

    with subtest("First launch as an unprivileged user fetches and runs the app"):
        cache_on()
        launch("vm-demo")
        machine.succeed(f"nix-store --check-validity {DEMO}")
        launch("vm-rooted")
        machine.succeed(f"nix-store --check-validity {ROOTED}")
        # Only the launched apps were fetched, not built: no .drv appeared.
        assert_absent(DEMO_DRV)
        apps = app_states()
        assert all(app["state"] == "downloaded" for app in apps.values()), apps
        assert not apps["vm-demo"]["protected"], apps
        assert apps["vm-rooted"]["protected"], apps
        machine.succeed(as_alice("deferred-apps doctor"))

    with subtest("Second launch works with the cache switched off"):
        cache_off()
        launch("vm-demo")
        launch("vm-rooted")

    with subtest("Direct execve of the wrapper"):
        # systemd calls execve without the shell fallback that execvp and
        # interactive shells apply to files without a valid "#!" line.
        status, out = machine.execute(
            "systemd-run --wait --pipe --quiet --uid=alice "
            "--setenv=HOME=/home/alice --setenv=PATH=/run/current-system/sw/bin "
            "/run/current-system/sw/bin/vm-demo one two 2>&1"
        )
        assert status == 0, f"exit status {status}: {out}"
        assert "uid=1000 args=one two" in out, out

    with subtest("gcRoot = true survives garbage collection"):
        target = machine.succeed(f"readlink {GC_ROOT}").strip()
        assert target == ROOTED, target
        machine.succeed("nix-collect-garbage")
        # The app without a GC root is gone, so the collection was effective.
        assert_absent(DEMO)
        machine.succeed(f"nix-store --check-validity {ROOTED}")
        launch("vm-rooted")
        launch_must_fail("vm-demo", DEMO)

    with subtest("A collected app is fetched again on the next launch"):
        cache_on()
        # Here by a user service, like an app that starts at login
        machine.succeed("loginctl enable-linger alice")
        machine.wait_for_unit("user@1000.service")
        machine.succeed("systemctl --user -M alice@ start demo-at-login.service")
        machine.succeed("journalctl -b | grep 'uid=1000 args=at login'")
        machine.succeed(f"nix-store --check-validity {DEMO}")
        launch("vm-demo")
  '';
}
