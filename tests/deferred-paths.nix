# Folders that download themselves: evaluation, and the service script run against
# a fake nix-store. ./vm/deferred-paths.nix tests the real thing.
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
  failed = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  mentions = text: lib.any (lib.hasInfix text);
  plain = builtins.unsafeDiscardStringContext;

  basic = eval {
    paths = {
      inherit (pkgs) hello;
      "a-b.c" = pkgs.jq.doc or pkgs.jq;
    };
  };
  unit = kind: lib.findFirst (u: u.where == "/deferred/hello") null basic.systemd.${kind};
  service = basic.systemd.services.deferred-path-hello;
  sleep = basic.systemd.services.deferred-paths-sleep;
  link = config: name: config.environment.etc."deferred-apps/paths/${name}".source;
  unfree = pkgs.hello // {
    meta = pkgs.hello.meta // {
      license = lib.licenses.unfree;
    };
  };
in
{
  deferred-paths-off-by-default =
    let
      off = config: config.systemd.automounts == [ ] && !(config.users.users ? deferred-apps-paths);
    in
    mkCheck "deferred-paths-off-by-default" (
      off (eval {
        packages = [ pkgs.hello ];
      })
      && off (eval {
        enable = false;
        paths.hello = pkgs.hello;
      })
    );

  deferred-paths-units = mkCheck "deferred-paths-units" (
    failed basic == [ ]
    && link basic "hello" == plain pkgs.hello.outPath
    && !builtins.hasContext (link basic "hello")
    # What the deferred-apps command reads
    &&
      builtins.fromJSON basic.environment.etc."deferred-apps/paths.json".text == {
        schema = 1;
        parent = "/deferred";
        folders = [
          {
            name = "a-b.c";
            storePath = link basic "a-b.c";
          }
          {
            name = "hello";
            storePath = link basic "hello";
          }
        ];
      }
    && !builtins.hasContext basic.environment.etc."deferred-apps/paths.json".text
    && basic.systemd.services ? "deferred-path-a-b.c"
    # What is mounted is always protected, also in the middle of a switch
    && (unit "mounts").what == "/run/deferred-apps-paths/hello/root"
    && (unit "mounts").mountConfig.LazyUnmount
    # Active, and with its directory, until the computer wakes up
    && sleep.wantedBy == [ "sleep.target" ]
    && sleep.unitConfig.StopWhenUnneeded
    && sleep.serviceConfig.RemainAfterExit
    && sleep.serviceConfig.RuntimeDirectory == "deferred-apps-paths.sleeping"
    && lib.hasInfix "ro" (unit "mounts").options
    && (unit "automounts").wantedBy == [ "multi-user.target" ]
    # The user of the service may use the Nix daemon, and nobody lost that right
    && basic.nix.settings.allowed-users == [ "*" ]
    && lib.hasInfix "extra-allowed-users = deferred-apps-paths" basic.nix.extraOptions
    && service.serviceConfig.User == "deferred-apps-paths"
    && service.serviceConfig.CapabilityBoundingSet == ""
    && service.serviceConfig.TimeoutStartSec == 14400
  );

  # An update may change no unit, or the switch would unmount a folder in use
  deferred-paths-update =
    let
      updated = eval {
        paths = {
          hello = pkgs.tree;
          "a-b.c" = pkgs.jq;
        };
      };
      units =
        config:
        plain (
          builtins.toJSON (
            map (name: config.systemd.units.${name}.text) [
              "deferred-hello.mount"
              "deferred-hello.automount"
              "deferred-path-hello.service"
            ]
          )
        );
    in
    mkCheck "deferred-paths-update" (
      link updated "hello" == plain pkgs.tree.outPath
      && units updated == units basic
      && !service.restartIfChanged
      &&
        updated.systemd.services.deferred-paths-refresh.restartTriggers
        != basic.systemd.services.deferred-paths-refresh.restartTriggers
    );

  deferred-paths-settings =
    let
      config = eval {
        gcRoot = true;
        paths.hello = pkgs.hello;
        pathSettings = {
          parent = "/opt/on-demand";
          timeout = 60;
          idleTimeout = 0;
        };
      };
      mount = lib.head config.systemd.automounts;
    in
    mkCheck "deferred-paths-settings" (
      failed config == [ ]
      && mount.where == "/opt/on-demand/hello"
      && mount.automountConfig.TimeoutIdleSec == 0
      && config.systemd.services.deferred-path-hello.serviceConfig.TimeoutStartSec == 60
      && config.systemd.services.deferred-path-hello.serviceConfig.StateDirectory == "deferred-apps-paths"
      && !(service.serviceConfig ? StateDirectory)
      && lib.elem "/opt/on-demand" config.services.locate.prunePaths
    );

  # Keeps the default of NixOS, and what the user sets wins
  deferred-paths-updatedb =
    let
      default = (eval { }).services.locate.prunePaths;
      own =
        prunePaths:
        (evalModule {
          programs.deferredApps = {
            enable = true;
            paths.hello = pkgs.hello;
          };
          services.locate = {
            enable = true;
            inherit prunePaths;
          };
        }).config;
      warned = config: mentions "updatedb will download" config.warnings;
    in
    mkCheck "deferred-paths-updatedb" (
      default != [ ]
      &&
        lib.sort lib.lessThan basic.services.locate.prunePaths
        == lib.sort lib.lessThan (default ++ [ "/deferred" ])
      && (own [ "/mine" ]).services.locate.prunePaths == [ "/mine" ]
      && warned (own [ "/mine" ])
      && !warned (own [ "/deferred" ])
      && !warned basic
    );

  deferred-paths-refused =
    let
      messages = deferredApps: failed (eval deferredApps);
      folder = name: messages { paths.${name} = pkgs.hello; };
      parent =
        parent:
        messages {
          paths.hello = pkgs.hello;
          pathSettings = { inherit parent; };
        };
    in
    mkCheck "deferred-paths-refused" (
      lib.all (name: mentions "cannot have a folder named" (folder name)) [
        "a b"
        "a/b"
        ".."
        "-x"
        "a%b"
        "a@b"
      ]
      && lib.all (path: mentions "pathSettings.parent must be" (parent path)) [
        "/"
        "relative"
        "/deferred/"
        "/a/../b"
        "/nix/store/x"
        "/a b"
      ]
      && mentions "paths.app is unfree" (messages {
        paths.app = unfree;
        pathSettings.keepDrv = false;
      })
      # As with ca-derivations, before the build
      && mentions "paths.app is content-addressed" (messages {
        paths.app = pkgs.hello // {
          outPath = "/1flkvin5jk3wlymgxdq1g3dv2vygywaza3kz397acjrph065fxj8";
        };
      })
      # By default, the system keeps what is needed to build it
      && messages { paths.app = unfree; } == [ ]
      &&
        messages {
          paths.app = unfree;
          pathSettings.keepDrv = true;
        } == [ ]
    );

  # The system must not contain the packages, or they would be installed after all
  deferred-paths-closure =
    helpers.mkClosureCheck "deferred-paths-closure"
      (pkgs.writeText "units" (
        lib.concatStrings [
          service.serviceConfig.ExecStart
          "${basic.systemd.units."deferred-hello.mount".unit}"
          (link basic "hello")
        ]
      ))
      {
        requiredPatterns = [ "deferred-path$" ];
        forbiddenPatterns = [
          "[-]hello-[0-9.]*$"
          "[.]drv$"
        ];
      };

  # With keepDrv the recipe is part of the system, but still not the package
  deferred-paths-recipe =
    let
      config = eval {
        paths.hello = pkgs.hello;
        pathSettings.keepDrv = true;
      };
      recipe = config.environment.etc."deferred-apps/path-recipes/hello".source;
    in
    mkCheck "deferred-paths-recipe" (
      plain recipe == plain pkgs.hello.drvPath
      # In /etc only as text
      && !(builtins.hasContext recipe)
      &&
        map builtins.getContext config.programs.deferredApps.recipes == [
          { ${plain pkgs.hello.drvPath}.path = true; }
        ]
      && !(builtins.hasContext (link config "hello"))
      && !(basic.environment.etc ? "deferred-apps/path-recipes/hello")
      && (eval { paths.app = unfree; }).environment.etc ? "deferred-apps/path-recipes/app"
    );

  deferred-paths-script =
    pkgs.runCommand "check-deferred-paths-script" { nativeBuildInputs = [ pkgs.shellcheck ]; }
      ''
        shellcheck -s bash -e SC2154 ${../wrappers/deferred-path.sh}

        mkdir -p fake etc recipes run/one run/two roots old new
        # Makes the link, unless "status" says to fail; "during" runs meanwhile
        cat > fake/nix-store <<'FAKE'
        #!${pkgs.runtimeShell}
        echo "$*" >> calls
        [ ! -e during ] || { . ./during; rm during; }
        case "$2" in *.drv) echo 0 > status ;; esac
        [ "$(cat status)" = 0 ] || exit 1
        ln -sfn "$2" "$4"
        FAKE
        cat > fake/umount <<'FAKE'
        #!${pkgs.runtimeShell}
        PATH=${
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.gnused
          ]
        }
        echo "umount $*" >> calls
        [ ! -e busy ] || exit 1
        # "readers" programs mount the old version again at once. After them, systemd
        # ends the service.
        readers=$(cat readers)
        if [ "$readers" -gt 0 ]; then echo $((readers - 1)) > readers; exit 0; fi
        grep -v " $1 .* - ext4 " mountinfo > tmp
        cat tmp > mountinfo
        rm "$PWD/run/''${1##*/}/root"
        FAKE
        chmod +x fake/*
        sed -e "s|^PATH=|PATH=$PWD/fake:|" \
            -e "s|^PATHS=.*|PATHS=$PWD/etc|" \
            -e "s|^RECIPES=.*|RECIPES=$PWD/recipes|" \
            -e "s|^RUNTIME=.*|RUNTIME=$PWD/run|" \
            -e "s|^SLEEPING=.*|SLEEPING=$PWD/sleeping|" \
            -e "s|/proc/self/mountinfo|$PWD/mountinfo|" \
            -e "s|^GC_ROOTS=.*|GC_ROOTS=$PWD/roots|" \
            ${lib.head (lib.splitString " " service.serviceConfig.ExecStart)} > script
        sed 's|^KEEP=.*|KEEP=1|' script > keep
        for name in PATHS RECIPES RUNTIME SLEEPING GC_ROOTS; do grep -q "^$name=$PWD/" script; done
        grep -q '^KEEP=0' script; grep -q '^KEEP=1' keep
        run() { : > calls; bash "$@" 2>log; }
        fail() { echo "FAIL: $1"; cat calls log; exit 1; }

        ln -s "$PWD/old" etc/one
        echo 0 > status
        run script fetch one || fail "fetch"
        [ "$(cat calls)" = "--realise $PWD/old --add-root $PWD/run/one/root" ] || fail "command"
        [ -z "$(ls roots)" ] || fail "root not asked for"
        run keep fetch one || fail "fetch with a root"
        [ "$(readlink roots/one)" = "$PWD/old" ] || fail "no root"

        # A switch during the download asks for another version
        echo "ln -sfn $PWD/new etc/one" > during
        run script fetch one || fail "fetch during a switch"
        [ "$(readlink run/one/root)" = "$PWD/new" ] || fail "old version after a switch"

        # Not in the cache: an error, or a build if there is a recipe
        echo 1 > status
        if run script fetch one; then fail "failure not reported"; fi
        grep -q 'one: the download failed' log || fail "no message"
        [ "$(wc -l < calls)" = 1 ] || fail "tried again"
        ln -s /recipe.drv recipes/one
        run script fetch one || fail "build"
        grep -q -- '--realise /recipe.drv --add-root .*/run/one/build$' calls || fail "recipe not used"

        touch file; ln -s "$PWD/file" etc/two
        if run script fetch two; then fail "a file shown as a folder"; fi
        grep -q 'only directories' log || fail "no message for a file"
        rm -r run/two

        # refresh: nothing to do, in use, not in use
        run keep refresh || fail "refresh"
        [ ! -s calls ] || fail "current folder unmounted"
        [ ! -e roots/one ] || fail "outdated root is still there"
        ln -sfn "$PWD/old" etc/one
        # What the kernel lists once the folder is mounted
        printf '%s\n' "50 1 0:40 / /deferred/one rw shared:1 - autofs systemd-1 rw" \
          "51 50 8:1 /nix/store/old /deferred/one ro shared:2 - ext4 /dev/sda1 rw" > mountinfo
        echo 3 > readers
        touch busy
        run script refresh || fail "refresh of a folder in use"
        grep -q '^umount /deferred/one$' calls || fail "not unmounted"
        grep -q 'in use' log || fail "no message about use"
        rm busy
        run script refresh || fail "refresh of an unused folder"
        [ "$(grep -c ^umount calls)" = 4 ] || fail "should try again while programs read it"
        [ ! -e run/one/root ] || fail "still shows the old version"
        grep -q 'downloads the new version' log || fail "no message about the new version"

        # Before sleep: only what systemctl lists as downloading
        cat > fake/systemctl <<'FAKE'
        #!${pkgs.runtimeShell}
        PATH=${
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.gnugrep
            pkgs.gnused
          ]
        }
        echo "systemctl $*" >> calls
        case "$1" in
          list-units)
            sed 's/$/ loaded activating start Download/' units
            # Nothing is downloading, and right after that a program reads the next folder
            if [ ! -s units ] && [ -e units-after-gap ]; then mv units-after-gap units; fi
            ;;
          # The first time, another access cancels it
          stop)
            sed -i "/^$2$/d" units
            if [ -e units-later ]; then cat units-later >> units; rm units-later; exit 1; fi
            ;;
        esac
        FAKE
        echo deferred-path-one.service > units-later
        echo deferred-path-three.service > units-after-gap
        printf 'deferred-path-%s.service\n' one two > units
        chmod +x fake/systemctl
        run script sleep || fail "sleep"
        grep -q -- '--state=activating' calls || fail "ready folders stopped too"
        [ "$(grep -c "^systemctl stop deferred-path-one.service$" calls)" = 2 ] || fail "should try again"
        grep -q "^systemctl stop deferred-path-two.service$" calls || fail "stopped only one"
        grep -q "^systemctl stop deferred-path-three.service$" calls || fail "stopped too early"

        # Until the computer wakes up, no download starts
        mkdir sleeping
        ln -sfn "$PWD/missing" etc/one
        : > calls
        if run script fetch one; then fail "download while going to sleep"; fi
        [ ! -s calls ] && grep -q "going to sleep" log || fail "started a download"
        ln -sfn "$PWD/old" etc/one
        run script fetch one || fail "what is there needs no download"
        rmdir sleeping

        # Roots stay only for what the configuration keeps
        ln -s "$PWD/old" roots/one; ln -s "$PWD/old" roots/gone
        run keep refresh || fail "refresh with roots"
        [ "$(ls roots)" = one ] || fail "wrong roots removed"
        run script refresh || fail "refresh without roots"
        [ -z "$(ls roots)" ] || fail "roots left"
        touch $out
      '';
}
