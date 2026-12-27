# keepCompressed: evaluation, and the service script with a real Nix, on binary caches
# in directories. ./wrapper/archives.nix tests the launchers, ./vm/keep-compressed.nix all
# of it together.
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) evalModule mkCheck;

  eval =
    deferredApps:
    (evalModule {
      programs.deferredApps = {
        enable = true;
      }
      // deferredApps;
    }).config;
  service = "deferred-apps-compressed";
  source = "file:///run/deferred-apps-compressed";
  basic = eval {
    packages = [
      pkgs.hello
      pkgs.jq
    ];
    keepCompressed = [
      "jq"
      "jq"
    ];
    extraApps.jq.minFreeSpaceMb = 5;
  };
  launcher =
    config: name:
    lib.findFirst (p: p.pname or "" == "deferred-${name}") null config.environment.systemPackages;
  fails =
    settings:
    !(builtins.tryEval (
      toString (map (app: app.path) (eval settings).programs.deferredApps.compressedCopies.apps)
    )).success;

  # app needs library and base, and the running system contains base
  mkPart =
    name: needs:
    pkgs.runCommand name { inherit needs; } ''
      mkdir "$out"
      echo "$needs" > "$out/needs"
      # Something that takes space also when it is compressed
      head -c 300000 /dev/urandom > "$out/data"
    '';
  base = mkPart "base" "";
  library = mkPart "library" base;
  app = mkPart "app" library;
  update = mkPart "update" library;
  system = mkPart "system" base;
  later = mkPart "later" "";
  # Those of ../modules/keep-compressed.nix, except for systemd-notify
  servicePackages = [
    pkgs.nix
    pkgs.coreutils
    pkgs.curl
  ];

  installed = lib.head (
    lib.splitString " " basic.systemd.services.${service}.serviceConfig.ExecStart
  );
in
{
  # Without the option there is no service, no other setting, and the same launcher
  keep-compressed-off-by-default =
    let
      off = eval { packages = [ pkgs.jq ]; };
    in
    mkCheck "keep-compressed-off-by-default" (
      !(off.systemd.services ? ${service})
      && !lib.elem source (off.nix.settings.trusted-substituters or [ ])
      && !((launcher off "jq").deferred ? compressedCopy)
      && !lib.hasInfix "unpack_archives()" (builtins.readFile (launcher off "jq").wrapperScript)
      # The last name was removed: nothing stays behind
      && lib.elem "R /var/lib/deferred-apps-compressed" off.systemd.tmpfiles.rules
      && !(off.users.users ? deferred-apps-compressed)
    );

  keep-compressed-module =
    let
      inherit (basic.programs.deferredApps.compressedCopies) apps;
      unit = basic.systemd.services.${service};
    in
    mkCheck "keep-compressed-module" (
      apps == [
        {
          name = "jq";
          path = (lib.getBin pkgs.jq).outPath;
          minFreeSpaceMb = 5;
        }
      ]
      && !builtins.hasContext (lib.head apps).path
      && basic.nix.settings.trusted-substituters == [ source ]
      # Nix does not ask the archives by itself, so other commands do not change
      && !lib.elem source basic.nix.settings.substituters
      && !lib.elem "R /var/lib/deferred-apps-compressed" basic.systemd.tmpfiles.rules
      # Nothing of it runs as root
      && unit.serviceConfig.User == "deferred-apps-compressed"
      && !lib.any (name: lib.hasPrefix "ExecStart" name && name != "ExecStart") (
        lib.attrNames unit.serviceConfig
      )
      && lib.hasPrefix "/nix/store/" unit.serviceConfig.ExecStart
      && lib.hasInfix "extra-allowed-users = deferred-apps-compressed" basic.nix.extraOptions
      # The Nix daemon runs as root and must not write to the folder of another user, or
      # follow links in it
      && lib.any (
        mount:
        mount.what == "/var/lib/deferred-apps-compressed"
        # A user who has it open cannot keep it mounted
        && mount.mountConfig.LazyUnmount or false
        && mount.where == "/run/deferred-apps-compressed"
        && lib.all (option: lib.elem option (lib.splitString "," mount.options)) [
          "bind"
          "ro"
          "nosymfollow"
        ]
      ) basic.systemd.mounts
      # One bad archive must not stop it
      && unit.serviceConfig.OOMPolicy == "continue"
      # A switch must start it again, and not wait for it
      && unit.serviceConfig.Type == "exec"
      && !(unit.serviceConfig.RemainAfterExit or false)
      && (launcher basic "jq").deferred ? compressedCopy
      && !((launcher basic "hello").deferred ? compressedCopy)
      && !lib.hasInfix "unpack_archives()" (builtins.readFile (launcher basic "hello").wrapperScript)
    );

  keep-compressed-errors = mkCheck "keep-compressed-errors" (
    !fails {
      packages = [ pkgs.hello ];
      keepCompressed = [ "hello" ];
    }
    # Only by name, and unknown
    && fails {
      apps = [ "hello" ];
      keepCompressed = [ "hello" ];
    }
    && fails {
      packages = [ pkgs.hello ];
      keepCompressed = [ "jq" ];
    }
  );

  keep-compressed-shellcheck =
    pkgs.runCommand "check-keep-compressed-shellcheck"
      { nativeBuildInputs = [ pkgs.shellcheck-minimal ]; }
      ''
        shellcheck ${installed}
        touch $out
      '';

  keep-compressed-service =
    pkgs.runCommand "check-keep-compressed-service"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.curl
          pkgs.python3Minimal
        ];
        cache = pkgs.mkBinaryCache {
          rootPaths = [
            app
            update
            later
          ];
        };
      }
      ''
        export HOME="$PWD/home" NIX_STATE_DIR="$PWD/state" NIX_LOG_DIR="$PWD/log" NIX_CONF_DIR="$PWD/conf"
        mkdir -p "$HOME" "$NIX_CONF_DIR" bin
        nix-store --load-db < ${
          pkgs.closureInfo {
            rootPaths = [
              system
              later
            ];
          }
        }/registration

        fail() {
          echo "FAIL: $1"
          cat output || true
          ls -lR kept || true
          exit 1
        }
        hash() { basename "$1" | cut -c 1-32; }
        has() { [ -f "kept/$(hash "$1").narinfo" ] && [ -f "kept/nar/$(hash "$1").nar" ]; }
        ready() { [ -f "kept/ready/$(basename "$1")" ]; }
        said() { grep -qF -- "$1" output; }

        # A cache with signatures, one without, and one that is a login page
        new_cache() {
          cp -r "$cache" "$1"
          chmod -R u+w "$1"
        }
        nix() { command nix --extra-experimental-features nix-command "$@"; }
        nix key generate-secret --key-name test-1 > key
        new_cache unsigned
        new_cache signed
        nix store sign --all --store "file://$PWD/signed" --key-file key
        mkdir login
        for info in signed/*.narinfo; do echo "<html>" > "login/$(basename "$info")"; done
        cp -r signed good

        configure() {
          echo "substituters = $*" > conf/nix.conf
          echo "trusted-public-keys = $(nix key convert-secret-to-public < key)" >> conf/nix.conf
        }
        want() { printf '%s\t%s\t0\n' "$@" > table; }

        # The script, with an end instead of the pause before another attempt
        {
          echo 'TABLE="$PWD/table" DIR="$PWD/kept" SYSTEM="$PWD/system"'
          echo 'STORE=${builtins.storeDir} RETRY_AFTER=1 PATIENCE="''${PATIENCE:-60}"'
          echo 'sleep() { echo "would try again"; ATTEMPTS=$((''${ATTEMPTS:-1} - 1)); [ "$ATTEMPTS" -gt 0 ] || exit 0; }'
          cat ${../wrappers/keep-compressed.sh}
        } > run
        # Stands in for programs, controlled by files
        mkdir fake
        cat > fake/nix <<EOF
        #!$BASH
        # The kernel kills it for its memory, or it does not end
        if [[ "\$*" == *"store verify"* && "\$*" != *--no-contents* ]]; then
          [ ! -e dies ] || [[ "\$*" != *"\$(cat dies)"* ]] || kill -9 \$\$
          [ ! -e hangs ] || [[ "\$*" != *"\$(cat hangs)"* ]] || exec sleep 1000
        fi
        exec ${pkgs.nix}/bin/nix "\$@"
        EOF
        cat > fake/df <<EOF
        #!$BASH
        [ -e free ] || exec ${pkgs.coreutils}/bin/df "\$@"
        printf ' Avail\n%s\n' "\$(cat free)"
        EOF
        chmod +x fake/*
        attempt() {
          # With no other programs than the service has
          PATH="$PWD/fake:${lib.makeBinPath servicePackages}" "$BASH" run > output 2>&1 || fail "the script must not fail"
          # In every state: an app that is ready has all its archives and roots
          for marker in kept/ready/*; do
            [ -e "$marker" ] || continue
            while read -r kind value; do
              case "$kind" in
                nar) [ -f "kept/$value.narinfo" ] && [ -f "kept/nar/$value.nar" ] || fail "$marker lacks $value" ;;
                root) [ "$(readlink "kept/roots/$(basename "$value")")" = "$value" ] || fail "$marker lacks $value" ;;
              esac
            done < "$marker"
          done
        }
        ln -s ${system} system
        want app ${app}

        # Nobody answers, or something else does: not the same as "no cache has it"
        configure "file://$PWD/login"
        attempt
        said "app: not every binary cache could be reached. Trying again later." || fail "login page"
        said "would try again" || fail "should try again"
        ! ready ${app} || fail "ready without archives"

        # A signature does not cover a line that Nix does not read. The name in this one
        # once ended up in a program for sed, which runs commands.
        cp -r signed evil
        name='|;eid>PWNED;#'
        chmod u+w "evil/$(hash ${app}).narinfo"
        echo " References: $name" >> "evil/$(hash ${app}).narinfo"
        printf 'StorePath: ${builtins.storeDir}/%s\nURL: nar/x\nNarSize: 1\n' "$name" > "evil/$name.narinfo"
        nix store verify --no-contents --store "file://$PWD/evil" ${app} \
          --trusted-public-keys "$(nix key convert-secret-to-public < key)" || fail "this should test a valid signature"
        configure "file://$PWD/evil"
        attempt
        [ ! -e PWNED ] || fail "a cache can run commands"
        ! ready ${app} || fail "forged metadata was used"
        for line in "FileSize: 09" "FileSize: 1x" 'FileSize: PATH[$(touch PWNED)]'  "NarSize: 5" "StorePath: ${app}" \
          "References: ../../x" "URL: nar/../../x" "no colon" "Sig: a b"; do
          cp "signed/$(hash ${app}).narinfo" "evil/$(hash ${app}).narinfo"
          case "$line" in FileSize*) sed -i '/^FileSize:/d' "evil/$(hash ${app}).narinfo" ;; esac
          echo "$line" >> "evil/$(hash ${app}).narinfo"
          rm -rf kept
          attempt
          ! ready ${app} || fail "should refuse: $line"
          [ ! -e PWNED ] || fail "runs a command: $line"
        done
        rm -rf kept

        # Without a trusted signature, the launcher could not use it
        configure "file://$PWD/unsigned"
        attempt
        said "not signed with a key that this system trusts" || fail "unsigned"
        ! said "would try again" && ! ready ${app} || fail "unsigned archives were kept"
        [ -z "$(ls kept/*.narinfo kept/nar 2>/dev/null)" ] || fail "unsigned archives were kept"

        # A damaged file is noticed now and not at the launch
        configure "file://$PWD/signed"
        nar=$(sed -n 's/^URL: //p' "signed/$(hash ${library}).narinfo")
        printf DAMAGED! | dd of="signed/$nar" bs=1 seek=200000 conv=notrunc status=none
        attempt
        said "a downloaded file is damaged" && said "would try again" || fail "damaged"
        ! ready ${app} && ! has ${library} || fail "a damaged archive was kept"

        # An interrupted download goes on: the start of the file is not read again, so it
        # does not matter that it is damaged now
        cp "good/$nar" "signed/$nar"
        printf DAMAGED! | dd of="signed/$nar" bs=1 seek=0 conv=notrunc status=none
        head -c 100000 "good/$nar" > "kept/work/nar/$(hash ${library}).nar"
        echo "file://$PWD/signed/$nar" > "kept/work/$(hash ${library}).source"
        attempt
        ready ${app} && has ${app} && has ${library} || fail "should be ready"
        cmp "good/$nar" "kept/nar/$(hash ${library}).nar" || fail "should be the same file"
        cp "good/$nar" "signed/$nar"

        # What the system contains is not stored again, but protected
        ! has ${base} || fail "base is part of the system"
        [ "$(readlink kept/roots/${baseNameOf base})" = ${base} ] || fail "base is not protected"
        # The archives have the signature
        nix store verify --no-contents --store "file://$PWD/kept" ${app} ${library} || fail "signature"

        # Everything is there: no cache is needed, and nothing is left over
        configure "file://$PWD/gone"
        attempt
        said "All apps are ready" || fail "should need no cache"
        [ -z "$(find kept/work -type f ! -name nix-cache-info)" ] || fail "leftovers"

        # Another system without base: it stays protected until it is archived
        ln -sfn ${later} system
        attempt
        said "would try again" || fail "base is missing"
        ready ${app} || fail "the app could still be unpacked"
        configure "file://$PWD/signed"
        attempt
        has ${base} && ready ${app} || fail "base should be archived"
        [ -z "$(ls kept/roots)" ] || fail "base needs no protection any more"

        # An update: the old archives stay until the new ones are there
        want app ${update}
        configure "file://$PWD/gone"
        attempt
        ready ${app} && ! ready ${update} || fail "the old version is gone"
        configure "file://$PWD/signed"
        attempt
        ! has ${app} && ! ready ${app} && ready ${update} && has ${library} || fail "update"

        # Two apps share an archive, a removed one takes only its own. No network needed
        want app ${app} other ${update}
        attempt
        ready ${app} && ready ${update} || fail "two apps"
        configure "file://$PWD/gone"
        want other ${update}
        attempt
        ! has ${app} && has ${update} && has ${library} && has ${base} || fail "removal"

        # An archive that lost its end is replaced
        configure "file://$PWD/signed"
        echo > "kept/nar/$(hash ${update}).nar"
        attempt
        said "an archive on this computer is damaged" && ! ready ${update} && said "would try again" || fail "damaged archive"
        attempt
        ready ${update} && cmp "kept/nar/$(hash ${update}).nar" "good/$(sed -n 's/^URL: //p' "good/$(hash ${update}).narinfo")" ||
          fail "should be repaired"

        # A cache disappears during the download: another one has everything
        rm -rf kept
        want app ${app}
        cp -r signed lan
        configure "file://$PWD/lan" "file://$PWD/signed"
        rm -r lan/nar
        attempt
        said "the download was interrupted" && ! ready ${app} || fail "lan should lack the files"
        cp "kept/work/$(hash ${library}).source" source
        head -c 100000 "good/$nar" > "kept/work/nar/$(hash ${library}).nar"
        rm -r lan
        ATTEMPTS=2 attempt
        ready ${app} && has ${library} || fail "the other cache was not used"
        grep -qF "/lan/" source || fail "the download should have started at lan"

        # The same with metadata left over from an interrupted run
        rm -rf kept
        mkdir -p kept/work/nar
        for info in good/*.narinfo; do
          name=$(basename "$info" .narinfo)
          sed "s|^URL: .*|URL: nar/$name.nar|" "$info" > "kept/work/$name.narinfo"
          echo "file://$PWD/lan/nar/$name.nar" > "kept/work/$name.source"
        done
        ATTEMPTS=2 attempt
        ready ${app} || fail "still tied to the cache that is gone"

        # The first cache has it without a signature, the second one with it
        rm -rf kept
        configure "file://$PWD/unsigned" "file://$PWD/signed"
        attempt
        ready ${app} || fail "the signed cache was not used"

        # A crash left empty metadata
        rm -rf kept
        configure "file://$PWD/signed"
        mkdir -p kept/work
        : > "kept/work/$(hash ${library}).narinfo"
        attempt
        ready ${app} && ! said "would try again" || fail "empty metadata"

        # A cache states a wrong size
        for size in 5 99999999; do
          rm -rf kept wrong
          cp -r signed wrong
          sed -i "s/^FileSize: .*/FileSize: $size/" "wrong/$(hash ${library}).narinfo"
          configure "file://$PWD/wrong"
          attempt
          ready ${app} && ! said "would try again" || fail "wrong size $size"
          configure "file://$PWD/gone"
          attempt
          said "All apps are ready" || fail "the wrong size $size was kept"
        done

        # A file that stays damaged is not downloaded without end
        rm -rf kept
        cp -r signed broken
        printf DAMAGED! | dd of="broken/$nar" bs=1 seek=200000 conv=notrunc status=none
        configure "file://$PWD/broken"
        ATTEMPTS=9 attempt
        [ "$(grep -c "app: downloading" output)" = 3 ] && ! ready ${app} || fail "should stop after three downloads"
        # Everybody can start the service again with a request. That is no reason to try
        # again, but the start after a rebuild and the weekly one are.
        mkfifo requests
        exec 3<>requests
        export LISTEN_FDS=1
        echo >&3
        attempt
        said "app: a downloaded file is damaged" && ! said "app: downloading" && ! said "would try again" ||
          fail "a user can let it download a damaged file again and again"
        read -r -u 3
        ATTEMPTS=9 attempt
        [ "$(grep -c "app: downloading" output)" = 3 ] || fail "should try again without a request"
        echo >&3
        touch -d "25 hours ago" kept/work/*.damaged
        configure "file://$PWD/signed"
        attempt
        ready ${app} && [ -z "$(find kept/work -name "*.damaged")" ] || fail "should try again a day later"
        read -r -u 3
        exec 3>&-
        unset LISTEN_FDS

        # Servers that send without end and do not say how much
        cat > server.py <<'EOF'
        import http.server, os, time
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_GET(self):
                path = self.path.lstrip("/")
                kind, _, name = path.partition("/")
                self.send_response(200)
                self.end_headers()
                try:
                    if name.endswith(kind):
                        while True: self.wfile.write(b"x" * 65536)
                    while kind == "slow":
                        self.wfile.write(b"x")
                        time.sleep(0.3)
                    file = (kind if os.path.isdir(kind) else "good") + "/" + name
                    if os.path.exists(file):
                        self.wfile.write(open(file, "rb").read())
                except OSError: pass
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        print(server.server_port, file=open("port.new", "w"), flush=True)
        os.rename("port.new", "port")
        server.serve_forever()
        EOF
        python3 server.py &
        server=$!
        until [ -e port ]; do sleep 0.1; done
        rm -rf kept
        want app ${app}
        configure "http://127.0.0.1:$(cat port)/narinfo"
        attempt
        said "not every binary cache could be reached" || fail "endless metadata"
        configure "http://127.0.0.1:$(cat port)/''${nar##*.}"
        ATTEMPTS=9 attempt
        said "a file is larger than it should be" && ! ready ${app} || fail "endless archive"
        [ "$(grep -c "app: downloading" output)" = 3 ] || fail "should stop after three endless downloads"
        # One that sends a byte now and then
        rm -rf kept
        configure "http://127.0.0.1:$(cat port)/slow"
        SECONDS=0
        PATIENCE=2 attempt
        said "not every binary cache could be reached" && [ "$SECONDS" -lt 40 ] || fail "waits for a slow cache"
        # One that states a size that is too small. That does not matter while there is
        # enough space, but it must not use what has to stay free.
        cp -r signed small
        sed -i "s/^FileSize: .*/FileSize: 5/" "small/$(hash ${library}).narinfo"
        # KiB, for three archives of 300 kB
        echo 950 > free
        configure "http://127.0.0.1:$(cat port)/small"
        attempt
        said "larger than" && ! ready ${app} || fail "used space that has to stay free"
        rm -rf kept
        configure "http://127.0.0.1:$(cat port)/signed"
        attempt
        ready ${app} || fail "there is enough space"
        rm free
        # Also with a question mark, which is a pattern for the shell
        configure "http://127.0.0.1:$(cat port)/none?priority=10"
        attempt
        ready ${app} || fail "a cache with options was left out"
        kill "$server"

        # An archive that needs too much memory or time to unpack only affects its app, and
        # is not tried without end, also if another app is
        for problem in dies hangs; do
          rm -rf kept
          echo ${library} > "$problem"
          configure "file://$PWD/signed" "file://$PWD/gone"
          want app ${app} other ${later} missing ${system}
          PATIENCE=2 ATTEMPTS=5 attempt
          ready ${later} && ! ready ${app} || fail "$problem: should only affect one app"
          [ "$(grep -c "app: downloading" output)" = 3 ] || fail "$problem: should stop after three times"
          rm "$problem"
        done
        want app ${app}
        attempt

        # Damage that keeps the size: found after a launcher asked, but not at every run
        damage() { printf DAMAGED! | dd of="kept/nar/$(hash ${library}).nar" bs=1 seek=200000 conv=notrunc status=none; }
        configure "file://$PWD/signed"
        damage
        touch -d "1 hour ago" kept/checked
        # As systemd opens it
        exec 3<>requests
        export LISTEN_FDS=1
        attempt
        ! said "Checking the archives" || fail "should not check at every run"
        echo >&3
        attempt
        said "The archive of ${library} is damaged" && ready ${app} || fail "should be replaced"
        cmp "good/$nar" "kept/nar/$(hash ${library}).nar" || fail "still damaged"
        # Not too often
        echo >&3
        attempt
        ! said "Checking the archives" || fail "a user can keep it busy"
        # By itself after a week, also without a network
        damage
        touch -d "8 days ago" kept/checked
        configure "file://$PWD/gone"
        attempt
        said "The archive of ${library} is damaged" && ! ready ${app} || fail "weekly check"
        configure "file://$PWD/signed"
        attempt

        # No answer in time, for example because the computer is busy: that is no damage
        for problem in dies hangs; do
          echo ${library} > "$problem"
          touch -d "8 days ago" kept/checked
          configure "file://$PWD/gone"
          PATIENCE=2 attempt
          said "Checking the archives" && has ${library} && ready ${app} || fail "$problem: a good archive was deleted"
          rm "$problem"
        done

        # A crash cut off the file that says what the app needs: the archives are good
        inode=$(stat -c %i "kept/nar/$(hash ${library}).nar")
        for content in "" "app app" "app app
        nar $(hash ${app})"; do
          echo "$content" > "kept/ready/${baseNameOf app}"
          configure "file://$PWD/gone"
          attempt
          ready ${app} && [ "$(tail -n 1 "kept/ready/${baseNameOf app}")" = end ] || fail "should be written again"
          [ "$(stat -c %i "kept/nar/$(hash ${library}).nar")" = "$inode" ] || fail "good archives were deleted"
        done
        # Nothing can be written: no success, and no failure of the unit
        mv kept/ready ready
        : > kept/ready
        attempt
        said "Cannot write to" || fail "write errors"
        rm kept/ready
        mv ready kept/ready
        configure "file://$PWD/signed"

        # An unfinished download that nobody wants goes, also if another app stays without
        # a copy. That of an app that can still get ready stays.
        configure "file://$PWD/signed"
        want app ${app} other ${system}
        mkdir -p kept/work/nar
        echo > "kept/work/nar/$(hash ${update}).nar"
        attempt
        ready ${app} && [ ! -e "kept/work/nar/$(hash ${update}).nar" ] || fail "old unfinished download"
        want app ${update}
        configure "file://$PWD/login"
        echo > "kept/work/nar/$(hash ${update}).nar"
        attempt
        [ -e "kept/work/nar/$(hash ${update}).nar" ] || fail "the unfinished download is gone"

        # No cache has the new version: the old one and its protected paths go
        configure "file://$PWD/signed"
        ln -sfn ${system} system
        want app ${app}
        attempt
        [ -L kept/roots/${baseNameOf base} ] && ready ${app} || fail "the old version should be there"
        ln -sfn ${later} system
        want app ${system}
        attempt
        ! ready ${app} && ! has ${app} && [ -z "$(ls kept/roots)" ] || fail "the old version is still there"

        # In no cache, for example because it was built here
        attempt
        said "app: no binary cache of this system has ${system}" || fail "not in a cache"
        ! said "would try again" || fail "trying again does not help"

        # Free space
        printf 'app\t%s\t999999999\n' ${later} > table
        ln -sfn ${system} system
        attempt
        said "not enough free disk space" && ! ready ${later} || fail "free space"
        touch $out
      '';
}
