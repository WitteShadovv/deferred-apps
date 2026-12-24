# keepCompressed: evaluation, and the service script with a real Nix, on binary caches
# in directories. ./wrapper.nix tests the launchers, ./vm/keep-compressed.nix all of it
# together.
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
  source = "file:///var/lib/deferred-apps-compressed";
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
    pkgs.gawk
    pkgs.gnused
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
      && lib.elem "R /nix/var/nix/gcroots/deferred-apps-compressed" off.systemd.tmpfiles.rules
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
          echo 'TABLE="$PWD/table" DIR="$PWD/kept" ROOTS_DIR="$PWD/roots" SYSTEM="$PWD/system"'
          echo 'STORE=${builtins.storeDir} RETRY_AFTER=1'
          echo 'sleep() { echo "would try again"; ATTEMPTS=$((''${ATTEMPTS:-1} - 1)); [ "$ATTEMPTS" -gt 0 ] || exit 0; }'
          cat ${../wrappers/keep-compressed.sh}
        } > run
        attempt() {
          # With no other programs than the service has
          PATH=${lib.makeBinPath servicePackages} "$BASH" run > output 2>&1 || fail "the script must not fail"
          # In every state: an app that is ready has all its archives and roots
          for marker in kept/ready/*; do
            [ -e "$marker" ] || continue
            while read -r kind value; do
              case "$kind" in
                nar) [ -f "kept/$value.narinfo" ] && [ -f "kept/nar/$value.nar" ] || fail "$marker lacks $value" ;;
                root) [ "$(readlink "roots/$(basename "$value")")" = "$value" ] || fail "$marker lacks $value" ;;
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

        # Without a trusted signature, the launcher could not use it
        configure "file://$PWD/unsigned"
        attempt
        said "not signed with a key that this system trusts" || fail "unsigned"
        ! said "would try again" && ! ready ${app} || fail "unsigned archives were kept"
        [ -z "$(ls kept/*.narinfo kept/nar 2>/dev/null)" ] || fail "unsigned archives were kept"

        # A damaged file is noticed now and not at the launch
        configure "file://$PWD/signed"
        nar=$(sed -n 's/^URL: //p' "signed/$(hash ${library}).narinfo")
        printf X | dd of="signed/$nar" bs=1 seek=200000 conv=notrunc status=none
        attempt
        said "a downloaded file is damaged" && said "would try again" || fail "damaged"
        ! ready ${app} && ! has ${library} || fail "a damaged archive was kept"

        # An interrupted download goes on: the start of the file is not read again, so it
        # does not matter that it is damaged now
        cp "good/$nar" "signed/$nar"
        printf X | dd of="signed/$nar" bs=1 seek=0 conv=notrunc status=none
        head -c 100000 "good/$nar" > "kept/work/nar/$(hash ${library}).nar"
        echo "file://$PWD/signed/$nar" > "kept/work/$(hash ${library}).source"
        attempt
        ready ${app} && has ${app} && has ${library} || fail "should be ready"
        cmp "good/$nar" "kept/nar/$(hash ${library}).nar" || fail "should be the same file"
        cp "good/$nar" "signed/$nar"

        # What the system contains is not stored again, but protected
        ! has ${base} || fail "base is part of the system"
        [ "$(readlink roots/${baseNameOf base})" = ${base} ] || fail "base is not protected"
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
        [ -z "$(ls roots)" ] || fail "base needs no protection any more"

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
        rm -rf kept roots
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
        rm -rf kept roots
        mkdir -p kept/work/nar
        for info in good/*.narinfo; do
          name=$(basename "$info" .narinfo)
          sed "s|^URL: .*|URL: nar/$name.nar|" "$info" > "kept/work/$name.narinfo"
          echo "file://$PWD/lan/nar/$name.nar" > "kept/work/$name.source"
        done
        ATTEMPTS=2 attempt
        ready ${app} || fail "still tied to the cache that is gone"

        # The first cache has it without a signature, the second one with it
        rm -rf kept roots
        configure "file://$PWD/unsigned" "file://$PWD/signed"
        attempt
        ready ${app} || fail "the signed cache was not used"

        # A crash left empty metadata
        rm -rf kept roots
        configure "file://$PWD/signed"
        mkdir -p kept/work
        : > "kept/work/$(hash ${library}).narinfo"
        attempt
        ready ${app} && ! said "would try again" || fail "empty metadata"

        # A cache states a wrong size
        for size in 5 99999999; do
          rm -rf kept roots wrong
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
        rm -rf kept roots
        cp -r signed broken
        printf X | dd of="broken/$nar" bs=1 seek=200000 conv=notrunc status=none
        configure "file://$PWD/broken"
        ATTEMPTS=9 attempt
        [ "$(grep -c "app: downloading" output)" = 3 ] && ! ready ${app} || fail "should stop after three downloads"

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
        [ -L roots/${baseNameOf base} ] && ready ${app} || fail "the old version should be there"
        ln -sfn ${later} system
        want app ${system}
        attempt
        ! ready ${app} && ! has ${app} && [ -z "$(ls roots)" ] || fail "the old version is still there"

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
