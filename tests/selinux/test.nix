# The system fetch service for confined logins and the directory of the app search,
# SELinux in enforcing mode: bob is user_u, carol is staff_u (nixos-selinux's
# tests/lab-vm.nix). Neither may connect to the Nix daemon.
{
  pkgs,
  lab,
  nixos-selinux,
  deferred-apps,
}:

let
  inherit (pkgs) lib;

  mkDemo =
    pname:
    let
      dependency = pkgs.writeText "${pname}-message" "message from ${pname}\n";
    in
    pkgs.runCommand "${pname}-1.0"
      {
        inherit pname;
        meta.mainProgram = pname;
      }
      ''
        mkdir -p "$out/bin"
        cat > "$out/bin/${pname}" <<'SCRIPT'
        #!/bin/sh
        while read -r line; do echo "$line"; done < ${dependency}
        read -r context < /proc/self/attr/current
        echo "context=$context"
        SCRIPT
        chmod +x "$out/bin/${pname}"
      '';
  demo = mkDemo "vm-demo";
  staff = mkDemo "vm-staff";
  unlisted = mkDemo "vm-unlisted";
  # nixos-selinux exports the closure of /etc and the profile. This fails if one of
  # them refers to the .drv file of an app that nobody has built.
  unfree =
    let
      app = mkDemo "vm-unfree";
    in
    app
    // {
      meta = app.meta // {
        license = lib.licenses.unfree;
      };
    };

  cache = pkgs.mkBinaryCache {
    rootPaths = [
      demo
      staff
      unlisted
    ];
  };

  plain = builtins.unsafeDiscardStringContext;

  # What the search does in its directory, with its own code. Nix keeps SQLite
  # databases there, with a journal or a write-ahead log.
  useSearchDirectory = pkgs.writeText "use-search-directory.py" ''
    import os
    import sqlite3
    import sys

    sys.path.insert(0, "${deferred-apps}/search")
    import run
    import sandbox

    directory = sandbox.directory()
    assert directory == f"/var/lib/deferred-apps-search/{os.getuid()}", directory
    # Twice, since the second time replaces the file
    for number in range(2):
        run.write_json(os.path.join(directory, "accepted", "app.json"), {"number": number})
    assert run.read_json(os.path.join(directory, "accepted", "app.json")) == {"number": 1}

    cache = os.path.join(sandbox.environment()["HOME"], ".cache", "nix")
    os.makedirs(cache, exist_ok=True)
    for mode in ["truncate", "delete", "wal"]:
        database = sqlite3.connect(os.path.join(cache, f"{mode}.sqlite"))
        assert database.execute(f"pragma journal_mode={mode}").fetchone() == (mode,)
        database.execute("create table cache (key text)")
        database.execute("insert into cache values ('key')")
        database.commit()
        database.close()
    os.symlink("wal.sqlite", os.path.join(cache, "link"))
    os.remove(os.path.join(cache, "link"))
    print(directory)
  '';
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-selinux";
  globalTimeout = 1500;

  nodes.machine = {
    imports = [
      nixos-selinux.nixosModules.default
      "${nixos-selinux}/tests/test-system.nix"
      "${nixos-selinux}/tests/lab-vm.nix"
      "${deferred-apps}/modules/nixos.nix"
      "${deferred-apps}/modules/system-fetch.nix"
      "${deferred-apps}/modules/confined-logins.nix"
      # The search has this directory only with flatnix
      ((import "${deferred-apps}/tests/flatnix-stub.nix" { inherit pkgs lib; }).bootableModule "nixos")
    ];

    # The machine has a disk of its own, without what only the test script names
    system.extraDependencies = [ useSearchDirectory ];

    security = {
      selinux.mode = "enforcing";
      polkit.enable = true;
      flatnix.enable = true;
    };

    nix.settings = {
      substituters = lib.mkForce [ "file:///var/cache/demo?trusted=1" ];
      experimental-features = [ "nix-command" ];
    };

    programs.deferredApps = {
      enable = true;
      iconTheme.enable = false;
      gcRoot = true;
      cliPackages = [
        demo
        staff
        unfree
      ];
      systemFetch.enable = true;
      search.enable = true;
    };
  };

  testScript =
    { nodes, ... }:
    ''
      import os
      import shlex
      import subprocess

      # Labels need a store of the machine's own, see nixos-selinux's tests/lib.nix
      os.makedirs(machine.state_dir, exist_ok=True)
      disk = os.path.join(machine.state_dir, os.path.basename("${nodes.machine.virtualisation.diskImage}"))
      subprocess.run(
          ["${pkgs.qemu_test}/bin/qemu-img", "create", "-f", "qcow2",
           "-b", "${lab.mkRootImage nodes.machine.system.build.toplevel}", "-F", "raw", disk, "10G"],
          check=True,
      )

      DEMO = "${plain demo.outPath}"
      STAFF = "${plain staff.outPath}"
      UNLISTED = "${plain unlisted.outPath}"
      SOCKET = "/run/deferred-apps/fetch.sock"
      SOCAT = "${lib.getExe pkgs.socat}"


      def as_user(user: str, command: str) -> str:
          # ssh, since su from root's console would not give the login's context
          return (
              "timeout 120 ssh -n -o StrictHostKeyChecking=no -o BatchMode=yes -o LogLevel=ERROR "
              f"{user}@localhost {shlex.quote(command)} 2>&1"
          )


      machine.start()
      machine.wait_for_unit("multi-user.target", timeout=900)
      machine.wait_for_open_port(22)
      machine.succeed(
          "mkdir -p /root/.ssh && ssh-keygen -q -t ed25519 -N ''' -f /root/.ssh/id_ed25519",
          "for u in bob carol; do mkdir -p /home/$u/.ssh"
          " && cp /root/.ssh/id_ed25519.pub /home/$u/.ssh/authorized_keys"
          " && chown -R $u:users /home/$u/.ssh && chmod 700 /home/$u/.ssh; done",
          "restorecon -R /root/.ssh /home",
      )
      machine.copy_from_host("${cache}", "/var/cache/demo")
      assert machine.succeed("getenforce").strip() == "Enforcing"
      assert "user_t" in machine.succeed(as_user("bob", "cat /proc/self/attr/current"))
      assert "staff_t" in machine.succeed(as_user("carol", "cat /proc/self/attr/current"))

      with subtest("Confined logins may not use the Nix daemon"):
          for user in ["bob", "carol"]:
              status, out = machine.execute(as_user(user, f"nix-store -r {DEMO}"))
              assert status != 0 and "Permission denied" in out, out

      machine.succeed("sleep 1; LC_ALL=C date '+%m/%d/%Y %H:%M:%S' > /run/mark; sleep 1")

      with subtest("They download and start a listed app"):
          for user, app, path, domain in [
              ("bob", "vm-demo", DEMO, "user_t"),
              ("carol", "vm-staff", STAFF, "staff_t"),
          ]:
              machine.fail(f"test -e {path}")
              machine.succeed(as_user(user, f"deferred-apps-fetch {app}"))
              machine.succeed(f"nix-store --check-validity {path}")
              # By store path: today's launcher would try to add a root of the user's
              out = machine.succeed(as_user(user, f"{path}/bin/{app}"))
              assert f"message from {app}" in out and f":{domain}:" in out, out
              # Labelled like anything the daemon adds; nothing was raised
              label = machine.succeed(f"stat -c %C {path}/bin/{app}")
              assert ":nix_store_t:" in label, label
              machine.succeed(f"test -L /var/lib/deferred-apps-fetch/gcroots/{app}")

      with subtest("But nothing else"):
          status, out = machine.execute(as_user("bob", "deferred-apps-fetch vm-unlisted"))
          assert status != 0 and "not on the administrator's list" in out, out
          machine.fail(f"test -e {UNLISTED}")

      with subtest("A directory of the app search from before this policy gets its label"):
          machine.succeed(
              "chcon -t var_lib_t /var/lib/deferred-apps-search",
              "systemd-tmpfiles --create --prefix=/var/lib/deferred-apps-search",
          )
          label = machine.succeed("stat -c %C /var/lib/deferred-apps-search")
          assert ":deferred_apps_search_var_lib_t:" in label, label

      with subtest("The app search can write to its directory, and only there"):
          for user in ["bob", "carol"]:
              directory = machine.succeed(
                  as_user(user, "${pkgs.python3}/bin/python3 ${useSearchDirectory}")
              ).strip()
              labels = machine.succeed(f"find {directory} -exec stat -c %C {{}} + | sort -u")
              assert labels.count("\n") == 1, labels
              assert ":deferred_apps_search_var_lib_t:" in labels, labels
              for private in ["/var/lib/deferred-apps-fetch", "/var/lib"]:
                  machine.fail(as_user(user, f"touch {private}/{user}"))

      with subtest("The service runs in its own domain, without a denial"):
          machine.succeed(f"(sleep 8 | {SOCAT} -t 0 - UNIX-CONNECT:{SOCKET}) >/dev/null 2>&1 &")
          pid = machine.wait_until_succeeds("pgrep -u deferred-apps-fetch -o -f system-fetch").strip()
          context = machine.succeed(f"cat /proc/{pid}/attr/current")
          assert ":deferred_apps_fetch_t:" in context, context
          label = machine.succeed(f"stat -c %C {SOCKET}")
          assert ":deferred_apps_fetch_var_run_t:" in label, label
          denials = machine.succeed(
              "sync; sleep 1; ausearch -i -m AVC,USER_AVC,SELINUX_ERR -ts $(cat /run/mark) 2>/dev/null"
              " | grep denied | grep -E 'deferred|socat|nix-store|vm-demo|vm-staff|fetch|python' || true"
          )
          assert denials.strip() == "", denials

      # Last, since these are denied and logged
      with subtest("No way to root"):
          for command in [
              "systemctl --no-ask-password start deferred-apps-fetch@evil.service",
              "systemd-run --no-ask-password --unit=deferred-apps-fetch@evil.service touch /tmp/escalated",
          ]:
              machine.fail(as_user("bob", command))
          machine.fail("test -e /tmp/escalated")
    '';
}
