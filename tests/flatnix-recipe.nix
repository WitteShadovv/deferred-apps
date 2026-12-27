# flatnix integration tests that need neither flatnix nor a Nix daemon:
#
#   - lib/flatnix-check.py: what counts as sandboxed
#   - lib/flatnix-recipe.nix: what is refused at evaluation, what the closure holds
#   - wrappers/flatnix.sh against fake Nix commands
#   - modules/flatnix.nix with a stub of flatnix (./flatnix-stub.nix)
#
# The real flatnix, and a real sandbox, are tested in ./flatnix (its own flake).
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    deferredAppsLib
    evalModule
    evalHomeModule
    mkCheck
    mkClosureCheck
    ;
  recipes = import ../lib/flatnix-recipe.nix { inherit pkgs lib; };
  stub = import ./flatnix-stub.nix { inherit pkgs lib; };

  # Never built: a test that builds it fails
  mkApp =
    pname: args:
    pkgs.runCommand "${pname}-1.0" (
      {
        inherit pname;
        meta.mainProgram = pname;
      }
      // args
    ) "echo 'the app was built'; exit 1";
  app = mkApp "guiapp" { };
  # Profiles also install the "man" output, so flatnix wraps both
  appWithMan = mkApp "manapp" {
    outputs = [
      "out"
      "man"
    ];
  };

  # ===========================================================================
  # Recipes
  # ===========================================================================

  mkRecipe =
    args:
    recipes.mkRecipe (
      {
        name = "guiapp";
        package = app;
        wrapped = stub.wrap { } app;
        exe = "guiapp";
      }
      // args
    );
  withSpec = spec: mkRecipe { wrapped = stub.wrap { inherit spec; } app; };
  evaluates = drv: (builtins.tryEval (builtins.seq drv.drvPath true)).success;

  launcher = deferredAppsLib.mkDeferredApp {
    package = app;
    cliOnly = true;
  };

  # ===========================================================================
  # Modules
  # ===========================================================================

  nixos =
    config:
    (evalModule {
      imports = [
        (stub.module "nixos")
        config
      ];
      security.flatnix.enable = true;
      programs.deferredApps = {
        enable = true;
        iconTheme.enable = false;
      };
    }).config;
  home =
    config:
    (evalHomeModule {
      imports = [
        (stub.module "home-manager")
        config
      ];
      options = {
        warnings = lib.mkOption { type = lib.types.listOf lib.types.str; };
        assertions = lib.mkOption { type = lib.types.listOf lib.types.raw; };
      };
      config = {
        security.flatnix.enable = true;
        programs.deferredApps = {
          enable = true;
          iconTheme.enable = false;
        };
      };
    }).config;

  packagesOf = c: c.environment.systemPackages or c.home.packages;
  find = c: name: lib.findFirst (p: lib.getName p == "deferred-${name}") null (packagesOf c);
  hasRecipe = c: name: (find c name) ? deferredFlatnixRecipe;
  ourWarnings = c: lib.filter (lib.hasInfix "deferredApps: flatnix") c.warnings;
  ourFailures = c: lib.filter (a: !a.assertion && lib.hasInfix "deferredApps" a.message) c.assertions;
  installs = c: name: (builtins.tryEval (builtins.seq (find c name).drvPath true)).success;

  # One launcher in every list that takes a package
  everyList = {
    programs.deferredApps = {
      packages = [ app ];
      cliPackages = [ (mkApp "clipkg" { }) ];
      extraApps = {
        extra.package = mkApp "extrapkg" { };
        extracli = {
          package = mkApp "extraclipkg" { };
          cliOnly = true;
        };
        "2048-in-terminal".package = mkApp "digits" { };
      };
    };
  };
  everyName = [
    "guiapp"
    "clipkg"
    "extra"
    "extracli"
    "2048-in-terminal"
  ];
  recipeOn.programs.deferredApps.flatnix.enable = true;

  recipeModeWorks =
    eval:
    let
      c = eval {
        imports = [
          everyList
          recipeOn
        ];
      };
    in
    lib.all (hasRecipe c) everyName
    && lib.all (installs c) everyName
    && lib.all (n: c.programs.deferredApps.launchers.${n} ? deferredFlatnixRecipe) everyName
    && lib.all (n: !((find c n).flatnixWrapped or false)) everyName
    &&
      lib.sort lib.lessThan c.security.flatnix.exclude
      == lib.sort lib.lessThan (map (n: "deferred-${n}") everyName)
    && ourWarnings c == [ ]
    && ourFailures c == [ ];

  # ===========================================================================
  # Launcher script against fake Nix commands
  # ===========================================================================

  # NIX_BIN, RECIPE and the store of the script are rewritten to directories of
  # the test, everything else is what gets installed
  mkRuntimeLauncher =
    args:
    recipes.useRecipe (
      {
        name = "guiapp";
        package = app;
        options = {
          gcRoot = true;
          showNotification = false;
        };
        recipe = {
          outPath = "/@test@/recipe";
          appPaths = [ "/@test@/store/app" ];
          nixBin = "/@test@/nix";
        };
        launcher =
          (import ../package.nix {
            inherit pkgs lib;
            iconThemePackage = pkgs.emptyDirectory;
          }).mkDeferredApp
            { package = args.package or app; };
      }
      // args
    );
  runtimeLauncher = mkRuntimeLauncher { };

  mkRuntimeCheck = mkLauncherCheck runtimeLauncher;
  mkLauncherCheck =
    runtimeLauncher: name: script:
    pkgs.runCommand "check-${name}" { nativeBuildInputs = [ pkgs.python3 ]; } ''
      export HOME="$PWD/home" CALLS="$PWD/calls" T="$PWD"
      ROOTS="$HOME/.local/share/deferred-apps/gcroots"
      mkdir -p home nix store/launch evil
      touch calls

      for launch in "" -desktop; do
        sed -e "s|/@test@|$PWD|g" -e "s|^_deferred_STORE_DIR=.*|_deferred_STORE_DIR='$PWD/store'|" \
          ${runtimeLauncher}/libexec/deferred-guiapp$launch > "launcher$launch"
        chmod +x "launcher$launch"
      done

      # Every Nix command must ignore the settings of the user
      cat > no-user-settings <<'FAKE'
      if [ "''${NIX_USER_CONF_FILES-}" != /dev/null ] || [ -n "''${NIX_CONFIG-}''${NIX_PATH-}" ]; then
        echo "user settings reach: $0 $*" | tee -a "$CALLS" >&2
        exit 1
      fi
      FAKE

      # -p: these stand for programs that do not read $BASH_ENV
      cat > nix/nix-store <<'FAKE'
      #!${pkgs.runtimeShell} -p
      echo "nix-store $*" >> "$CALLS"
      . "$T/no-user-settings"
      case "$1" in
        --check-validity) [ -e "$T/store/app" ] ;;
        --add-root) [ ! -L "$2" ] && ln -sfn "''${@: -1}" "$2" ;;
        -r)
          [ -z "''${FAKE_OFFLINE-}" ] || exit 1
          [ -z "''${FAKE_UNCACHED-}" ] || [[ "$2" != *store/app ]] || exit 1
          touch "$T/store/app"
          ;;
      esac
      FAKE
      cat > nix/nix-build <<'FAKE'
      #!${pkgs.runtimeShell} -p
      echo "nix-build $*" >> "$CALLS"
      . "$T/no-user-settings"
      echo "building" >&2
      [ -z "''${FAKE_REFUSED-}" ] || exit 1
      printf '%s\n' "''${FAKE_RESULT-$T/store/launch}"
      FAKE
      # The commands of a checked wrapper: print how they were started
      cat > sandboxed <<'FAKE'
      #!${pkgs.runtimeShell} -p
      # flatnix's launcher runs nix-store
      [ "''${NIX_USER_CONF_FILES-}" = /dev/null ] || printf 'USER-SETTINGS '
      # In one write, because several of these can run at the same time
      printf -v args '<%s>' "$@"; printf 'SANDBOXED%s\n' "$args"
      FAKE
      # What an attacker wants to run
      printf '#!${pkgs.runtimeShell}\necho UNSANDBOXED\n' > evil/app
      cp evil/app evil/nix-store; cp evil/app evil/nix-build; cp evil/app evil/env
      cp evil/app evil/readlink; cp evil/app evil/mkdir; cp evil/app evil/notify-send
      chmod +x nix/* sandboxed evil/*
      printf '%s' "$T/sandboxed" > store/launch/terminal
      printf '%s\0' "=$T/sandboxed" =--file-forwarding =-- =app =@@u U =@@ > store/launch/desktop

      fail() { echo "FAIL: $1"; cat calls out err; exit 1; }
      # expect <output> <launcher> <arguments>...
      expect() {
        local want="$1"
        shift
        "$@" > out 2> err || fail "exit status $?"
        [ "$(cat out)" = "$want" ] || fail "wanted $want"
      }
      # refuse <message> <launcher> <arguments>...
      refuse() {
        local want="$1" status=0
        shift
        "$@" > out 2> err || status=$?
        [ "$status" = 1 ] || fail "exit status $status"
        [ ! -s out ] || fail "something was started"
        grep -qF -- "$want" err || fail "wanted the message: $want"
      }

      ${script}
      touch "$out"
    '';

  # ===========================================================================
  # flatnix.ask
  # ===========================================================================

  askingApp = mkApp "guiapp" {
    desktopItem = pkgs.makeDesktopItem {
      name = "guiapp";
      desktopName = "Gui & App";
      exec = ''guiapp --name "a b" %F'';
    };
    outputs = [
      "out"
      "man"
    ];
  };
  # What the launcher contains, before the tests replace the paths
  askingLauncher =
    options:
    mkRuntimeLauncher {
      ask = true;
      package = askingApp;
      inherit options;
      recipe = {
        outPath = "/@test@/recipe";
        appPaths = map builtins.unsafeDiscardStringContext [
          "${askingApp.man}"
          "${askingApp}"
        ];
        nixBin = "/@test@/nix";
      };
    };
  notificationServer = lib.getExe (pkgs.python3.withPackages (python: [ python.dbus-next ]));

  # The real notify-send, and a stand-in for the notification server on a D-Bus of its own
  mkAskCheck =
    name: options: script:
    mkLauncherCheck (askingLauncher options) name ''
      export NOTIFICATIONS="$PWD/notifications" XDG_RUNTIME_DIR="$PWD/run"
      ANSWERS="$HOME/.local/state/deferred-apps/sandbox" ANSWER="$HOME/.local/state/deferred-apps/sandbox/guiapp"
      mkdir -m 700 run
      # Starts without a sandbox
      cat > program <<'FAKE'
      #!${pkgs.runtimeShell} -p
      printf -v args '<%s>' "$@"; printf 'DIRECT%s\n' "$args"
      ${pkgs.coreutils}/bin/env > "$T/seen"
      children=""
      read -r children < "/proc/$$/task/$$/children" || true
      printf '%s' "$children" > "$T/children"
      FAKE
      chmod +x program
      sed -i -e "s|^declare -a _deferred_APP_PATHS=.*|_deferred_APP_PATHS=('$PWD/store/app')|" \
        -e "s|^_deferred_PROGRAM=.*|_deferred_PROGRAM='$PWD/program'|" launcher launcher-desktop

      eventually() {
        for ((try = 0; try < 400; try++)); do
          "$@" && return
          sleep 0.05
        done
        cat server-errors "$NOTIFICATIONS" 2>/dev/null || true
        fail "waited too long for: $*"
      }
      # Usage: start_server [<variable>=<value>...]
      start_server() {
        : > "$NOTIFICATIONS"
        DBUS_SESSION_BUS_ADDRESS=$(${pkgs.dbus}/bin/dbus-daemon \
          --config-file=${pkgs.dbus}/share/dbus-1/session.conf --fork --print-address)
        export DBUS_SESSION_BUS_ADDRESS
        env "$@" ${notificationServer} ${./notification-server.py} 2> server-errors &
        server=$!
        eventually grep -qx ready "$NOTIFICATIONS"
      }
      # Usage: user Click|Dismiss <id> [<action>]
      user() {
        ${pkgs.dbus}/bin/dbus-send --session --print-reply --dest=org.freedesktop.Notifications \
          /org/freedesktop/Notifications "org.freedesktop.Notifications.$1" \
          "uint32:$2" ''${3:+string:"$3"} > /dev/null
      }
      # Start in the background, as from the desktop
      click() {
        : > out
        "$@" > out 2> err < /dev/null &
        launcher=$!
      }
      questions() { grep -c "actions=on-" "$NOTIFICATIONS" || true; }
      has_questions() { [ "$(questions)" = "$1" ]; }
      # Wait for question number $1. Results: its ID and the names of the buttons
      question() {
        eventually has_questions "$1"
        line=$(grep "actions=on-" "$NOTIFICATIONS" | tail -n 1)
        id=$(sed 's/^notify \([0-9]*\) .*/\1/' <<< "$line")
        on=$(sed 's/.*actions=\([^,]*\),.*/\1/' <<< "$line")
        off=$(sed 's/.*,\(off-[^,]*\),.*/\1/' <<< "$line")
      }
      # started <output of the launcher>
      started() {
        local status=0
        wait "$launcher" || status=$?
        [ "$status" = 0 ] || fail "exit status $status"
        [ "$(cat out)" = "$1" ] || fail "wanted $1"
      }
      not_started() {
        local status=0
        wait "$launcher" || status=$?
        [ "$status" = 1 ] || fail "exit status $status"
        [ ! -s out ] || fail "something was started"
      }
      nothing_stored() {
        [ -z "$(find "$ANSWERS" -mindepth 1 2>/dev/null)" ] || fail "stored: $(find "$ANSWERS" -mindepth 1 -ls)"
      }
      no_notify_send() { ! grep -qz notify-send /proc/[0-9]*/cmdline 2>/dev/null; }
      quick() { sed -i "s/^_deferred_QUESTION_TIMEOUT=.*/_deferred_QUESTION_TIMEOUT=2/" launcher launcher-desktop; }
      # Usage: terminal <input> <launcher> <arguments>...  The output of all is in `out`
      terminal() {
        status=0
        printf '%s' "$1" | TERM=xterm timeout 60 ${pkgs.util-linux}/bin/script -qec "''${*:2}" /dev/null > out 2> err || status=$?
      }

      ${script}
    '';
in
{
  flatnix-check-unit = pkgs.runCommand "check-flatnix-check-unit" { } ''
    ${pkgs.python3}/bin/python3 -I ${./flatnix-check-test.py} ${../lib/flatnix-check.py}
    touch $out
  '';

  # ===========================================================================
  # RECIPES
  # ===========================================================================

  flatnix-recipe-accepts-supported = mkCheck "flatnix-recipe-accepts-supported" (
    evaluates (mkRecipe { })
  );
  flatnix-recipe-refuses-unknown-spec = mkCheck "flatnix-recipe-refuses-unknown-spec" (
    !evaluates (withSpec {
      specVersion = 2;
    })
    && !evaluates (withSpec {
      specVersion = null;
    })
  );
  flatnix-recipe-refuses-fhs = mkCheck "flatnix-recipe-refuses-fhs" (
    !evaluates (withSpec {
      fhsEnv.rootfs = "/nix/store/x";
    })
  );
  flatnix-recipe-refuses-propagated = mkCheck "flatnix-recipe-refuses-propagated" (
    !evaluates (withSpec {
      propagated = [ { original = "/nix/store/x"; } ];
    })
  );
  flatnix-recipe-refuses-unwrapped = mkCheck "flatnix-recipe-refuses-unwrapped" (
    !evaluates (mkRecipe {
      wrapped = app;
    })
  );
  # The package only claims to be wrapped
  flatnix-recipe-refuses-inconsistent-wrapper =
    mkCheck "flatnix-recipe-refuses-inconsistent-wrapper"
      (
        !evaluates (mkRecipe {
          wrapped = stub.wrap {
            extra.drvAttrs =
              (derivation {
                name = "x";
                system = "x";
                builder = "x";
              }).drvAttrs;
          } app;
        })
        && !evaluates (mkRecipe {
          wrapped = stub.wrap {
            extra.flatnixSpec = (stub.wrap { } app).flatnixSpec // {
              launcher = "/evil";
            };
          } app;
        })
      );
  flatnix-recipe-refuses-wrapper-as-package = mkCheck "flatnix-recipe-refuses-wrapper-as-package" (
    !evaluates (mkRecipe {
      package = stub.wrap { } app;
    })
  );
  flatnix-recipe-refuses-other-output = mkCheck "flatnix-recipe-refuses-other-output" (
    let
      package = mkApp "multi" {
        outputs = [
          "out"
          "dev"
        ];
      };
    in
    !evaluates (mkRecipe {
      inherit package;
      wrapped = stub.wrap { spec.overrides.multi.environment.X = "${package.dev}/x"; } package;
    })
  );

  # A string that mentions the app and another package keeps the other one
  flatnix-recipe-keeps-dependencies = mkCheck "flatnix-recipe-keeps-dependencies" (
    let
      recipe = mkRecipe {
        wrapped = stub.wrap {
          spec.environment.XDG_DATA_DIRS = "${app}/share:${pkgs.hello}/share";
        } app;
      };
      context = builtins.getContext recipe.recipe;
      plain = builtins.unsafeDiscardStringContext;
    in
    context ? ${plain pkgs.hello.drvPath}
    && !(context ? ${plain app.drvPath})
    && lib.hasInfix (plain "${app}/share:${pkgs.hello}/share") (plain recipe.recipe)
  );

  # The program can be named by a path of the app
  flatnix-recipe-exe-without-context = mkCheck "flatnix-recipe-exe-without-context" (
    let
      inherit (mkRecipe { exe = baseNameOf "${app}/bin/guiapp"; }) recipe;
    in
    !(builtins.getContext recipe ? ${builtins.unsafeDiscardStringContext app.drvPath})
  );

  # Neither the app nor any .drv, but flatnix's tools
  flatnix-recipe-closure =
    mkClosureCheck "flatnix-recipe-closure"
      (recipes.useRecipe {
        name = "guiapp";
        package = app;
        recipe = mkRecipe { };
        inherit launcher;
      })
      {
        forbiddenPatterns = [
          "/[0-9a-z]+-guiapp-1[.]0"
          "[.]drv$"
        ];
        requiredPatterns = [
          "deferred-recipe-guiapp"
          "bash-"
        ];
      };

  # ===========================================================================
  # MODULES, RECIPE MODE ON
  # ===========================================================================

  # Exclusion and recipe come together, for every list
  flatnix-module-recipe-nixos = mkCheck "flatnix-module-recipe-nixos" (recipeModeWorks nixos);
  flatnix-module-recipe-home = mkCheck "flatnix-module-recipe-home" (recipeModeWorks home);

  # A launcher needs all outputs that flatnix wraps. The deferred-apps command has to
  # know them, or an app that it has downloaded cannot start offline.
  flatnix-module-recipe-all-outputs = mkCheck "flatnix-module-recipe-all-outputs" (
    let
      plain = builtins.unsafeDiscardStringContext;
      c = nixos {
        imports = [ recipeOn ];
        programs.deferredApps.packages = [ appWithMan ];
      };
      launcher = find c "manapp";
      wanted = lib.sort lib.lessThan [
        (plain appWithMan.out.outPath)
        (plain appWithMan.man.outPath)
      ];
      sorted = lib.sort lib.lessThan;
      manifest = builtins.fromJSON (plain launcher.manifestJson);
    in
    sorted launcher.deferredFlatnixRecipe.appPaths == wanted
    && sorted manifest.outPaths == wanted
    && sorted launcher.deferred.outPaths == wanted
    && manifest.outPath == plain appWithMan.out.outPath
  );

  # The build of all apps has to contain them too
  flatnix-module-recipe-build-all = mkCheck "flatnix-module-recipe-build-all" (
    let
      c = nixos {
        imports = [ recipeOn ];
        programs.deferredApps = {
          packages = [ appWithMan ];
          # A folder can have the name of an app
          paths.manapp = app;
        };
      };
    in
    lib.mapAttrs (_: toString) c.system.build.deferredApps.entries == {
      "apps/manapp" = toString appWithMan.out;
      "apps/manapp^man" = toString appWithMan.man;
      "folders/manapp" = toString app;
    }
  );

  # Only the app would be archived, not what flatnix makes of it
  flatnix-module-recipe-refuses-copies =
    let
      paths =
        name:
        builtins.tryEval (
          lib.concatMapStrings (app: app.path)
            (nixos {
              imports = [ recipeOn ];
              programs.deferredApps = {
                packages = [ appWithMan ];
                keepCompressed = [ "manapp" ];
                flatnix.ignore = [ name ];
              };
            }).programs.deferredApps.compressedCopies.apps
        );
    in
    mkCheck "flatnix-module-recipe-refuses-copies" (
      !(paths "other").success && (paths "manapp").success
    );

  flatnix-module-recipe-refuses-names = mkCheck "flatnix-module-recipe-refuses-names" (
    lib.all
      (
        apps:
        !installs (nixos {
          imports = [ recipeOn ];
          programs.deferredApps = apps;
        }) "hello"
      )
      [
        { apps = [ "hello" ]; }
        { cliApps = [ "hello" ]; }
        { extraApps.hello.exe = "hello"; }
      ]
  );

  flatnix-module-recipe-needs-flatnix = mkCheck "flatnix-module-recipe-needs-flatnix" (
    let
      off = nixos {
        imports = [ recipeOn ];
        security.flatnix.enable = lib.mkForce false;
        programs.deferredApps.packages = [ app ];
      };
      absent =
        (evalModule {
          programs.deferredApps = {
            enable = true;
            packages = [ app ];
            flatnix.enable = true;
          };
        }).config;
    in
    !installs off "guiapp" && !installs absent "guiapp"
  );

  # An app that the flatnix configuration leaves out has no sandbox to start in
  flatnix-module-recipe-refuses-excluded-app = mkCheck "flatnix-module-recipe-refuses-excluded-app" (
    !installs (nixos {
      imports = [ recipeOn ];
      security.flatnix.exclude = [ "guiapp" ];
      programs.deferredApps.packages = [ app ];
    }) "guiapp"
  );

  # A launcher made by hand must not profit from the exclusion
  flatnix-module-recipe-catches-foreign-launcher =
    mkCheck "flatnix-module-recipe-catches-foreign-launcher"
      (
        ourFailures (nixos {
          imports = [ recipeOn ];
          programs.deferredApps.packages = [ app ];
          environment.systemPackages = [ launcher ];
        }) != [ ]
      );

  flatnix-module-recipe-ignore = mkCheck "flatnix-module-recipe-ignore" (
    let
      c = nixos {
        imports = [
          everyList
          recipeOn
        ];
        programs.deferredApps.flatnix.ignore = [ "clipkg" ];
      };
    in
    !hasRecipe c "clipkg"
    && !(lib.elem "deferred-clipkg" c.security.flatnix.exclude)
    && hasRecipe c "guiapp"
    && ourFailures c == [ ]
  );

  # ===========================================================================
  # MODULES, RECIPE MODE OFF
  # ===========================================================================

  flatnix-module-guard = mkCheck "flatnix-module-guard" (
    lib.all
      (
        eval:
        let
          c = eval {
            imports = [ everyList ];
            programs.deferredApps = {
              apps = [ "hello" ];
              cliApps = [ "cowsay" ];
            };
          };
          warning = lib.head (ourWarnings c);
          parts = lib.splitString "WITHOUT A SANDBOX" warning;
          broken = lib.elemAt parts 0;
          unsandboxed = lib.elemAt parts 1;
          names = text: ns: lib.all (n: lib.hasInfix "- ${n}\n" text) ns;
        in
        lib.length (ourWarnings c) == 1
        && names broken [
          "hello"
          "guiapp"
          "extra"
          "2048-in-terminal"
        ]
        && names unsandboxed [
          "clipkg"
          "cowsay"
          "extracli"
        ]
        && !names broken [ "clipkg" ]
        && !names unsandboxed [ "guiapp" ]
        # flatnix does not see the launchers that other parts of the configuration use
        && (find c "guiapp").flatnixWrapped or false
        && !(c.programs.deferredApps.launchers.guiapp.flatnixWrapped or false)
        && lib.hasInfix "Started through programs.deferredApps.launchers" broken
        # The guard only warns
        && c.security.flatnix.exclude == [ ]
        && !hasRecipe c "guiapp"
      )
      [
        nixos
        home
      ]
  );

  # flatnix wraps installed packages and launchers. Only the first are the app itself.
  flatnix-module-installed-twice = mkCheck "flatnix-module-installed-twice" (
    lib.all
      (
        module:
        let
          twice =
            installed:
            lib.filter (lib.hasInfix "also installed normally")
              (nixos {
                imports = [ module ];
                programs.deferredApps.packages = [ app ];
                environment.systemPackages = installed;
              }).warnings;
        in
        twice [ ] == [ ] && lib.length (twice [ app ]) == 1
      )
      [
        { }
        recipeOn
      ]
  );

  # A launcher that the user took out of flatnix runs without a sandbox
  flatnix-module-guard-excluded = mkCheck "flatnix-module-guard-excluded" (
    let
      c = nixos {
        security.flatnix.exclude = [ "deferred-guiapp" ];
        programs.deferredApps.packages = [ app ];
      };
    in
    lib.hasInfix "WITHOUT A SANDBOX" (lib.head (ourWarnings c))
    && !lib.hasInfix "NOT START" (lib.head (ourWarnings c))
  );

  flatnix-module-guard-silent = mkCheck "flatnix-module-guard-silent" (
    lib.all (c: ourWarnings (nixos c) == [ ]) [
      {
        imports = [ everyList ];
        security.flatnix.enable = lib.mkForce false;
      }
      {
        imports = [ everyList ];
        programs.deferredApps.flatnix.ignore = everyName;
      }
      { }
    ]
  );

  # Nobody can download a wrapper that flatnix built
  flatnix-module-refuses-wrapper = mkCheck "flatnix-module-refuses-wrapper" (
    let
      c = nixos { programs.deferredApps.extraApps.x.package = stub.wrap { } app; };
    in
    !installs c "x"
  );

  # ===========================================================================
  # LAUNCHER
  # ===========================================================================

  flatnix-launcher-structure =
    pkgs.runCommand "check-flatnix-launcher-structure"
      {
        nativeBuildInputs = [
          pkgs.shellcheck-minimal
          pkgs.desktop-file-utils
        ];
      }
      ''
        cd ${runtimeLauncher}
        # SC2016: option values are data in single quotes
        shellcheck -e SC2016 libexec/*
        desktop-file-validate share/applications/guiapp.desktop
        grep -qx "Exec=$PWD/libexec/deferred-guiapp-desktop %U" share/applications/guiapp.desktop
        [ "$(readlink bin/guiapp)" = "$PWD/libexec/deferred-guiapp" ]
        touch $out
      '';

  flatnix-launcher-starts = mkRuntimeCheck "flatnix-launcher-starts" ''
    expect 'SANDBOXED<a  b><>' ./launcher 'a  b' ""
    grep -q "nix-store -r $T/store/app" calls || fail "no download"
    grep -q "nix-build .*$T/recipe/launch.nix" calls || fail "no wrapper build"
    [ "$(readlink "$ROOTS/guiapp")" = "$T/store/launch" ] || fail "no GC root"

    # Later starts download nothing, but ask Nix again
    : > calls
    FAKE_OFFLINE=1 expect 'SANDBOXED<x>' ./launcher x
    ! grep -q -e "-r $T/store/app" calls || fail "downloaded again"
    grep -q nix-build calls || fail "did not ask Nix"
    ! grep -q add-root calls || fail "GC root registered again"

    # The link is there, but the app was garbage collected, so Nix does not know the link
    rm store/app
    : > calls
    expect 'SANDBOXED<x>' ./launcher x
    grep -q "add-root $ROOTS/guiapp" calls || fail "GC root not registered again"
    [ "$(readlink "$ROOTS/guiapp")" = "$T/store/launch" ] || fail "no GC root after another download"

    # keepFor: every start renews the date of the root
    touch -h -d "50 days ago" "$ROOTS/guiapp"
    ./launcher > out 2> err || fail "start"
    [ -n "$(find "$ROOTS/guiapp" -mmin +60)" ] || fail "changed the date without keepFor"
    sed "s|^_deferred_KEEP_FOR=.*|_deferred_KEEP_FOR=1|" launcher > keeping
    chmod +x keeping
    ./keeping > out 2> err || fail "start"
    [ -z "$(find "$ROOTS/guiapp" -mmin +60)" ] || fail "the date was not renewed"

    [ "$(grep -c '^check' calls)" = 0 ] || fail "check without a download"

    # No place for a GC root, so it must not end up in /.local
    : > calls
    expect 'SANDBOXED<x>' env -u HOME ./launcher x
    grep -q "No GC root for guiapp: neither HOME nor XDG_DATA_HOME is set" err || fail "no message"
    ! grep -q "mkdir\|Could not create" err || fail "tried to create a GC root"
    ! grep -q add-root calls || fail "added a GC root"
    XDG_DATA_HOME="$PWD/data" expect 'SANDBOXED<x>' env -u HOME ./launcher x
    [ "$(readlink data/deferred-apps/gcroots/guiapp)" = "$T/store/launch" ] || fail "no GC root in XDG_DATA_HOME"
  '';

  flatnix-launcher-notifications = mkRuntimeCheck "flatnix-launcher-notifications" ''
    mkdir tools
    printf '%s\n' '#!${pkgs.runtimeShell} -p' 'echo "notify-send $*" >> "$CALLS"' > tools/notify-send
    chmod +x tools/notify-send
    # Usage: use [<sed expression>]
    use() {
      sed -e "s|^_deferred_TOOLS_PATH='\{0,1\}|&$T/tools:|" -e "s|^_deferred_SHOW_NOTIFICATION=.*|_deferred_SHOW_NOTIFICATION=1|" \
        -e "''${1:-}" launcher > notifying
      chmod +x notifying
      rm -f store/app
      : > calls
    }
    # The launcher does not wait for the notification
    notified() {
      for _ in $(seq 100); do grep -q "^notify-send .*$1" calls && return; sleep 0.1; done
      fail "no notification: $1"
    }

    # GNOME shows no popup for low urgency
    use
    expect 'SANDBOXED<>' ./notifying
    notified "--urgency=normal .*Starting Guiapp"
    use
    ${pkgs.util-linux}/bin/script -qec ./notifying /dev/null > out < /dev/null || fail "start in a terminal"
    notified "--urgency=low .*Starting Guiapp"

    # A variable of the user with the name of one in the launcher
    use
    cp sandboxed plain
    echo 'printf %s "''${urgency-}" > "$T/seen"' >> sandboxed
    urgency=mine expect 'SANDBOXED<>' ./notifying
    [ "$(cat seen)" = mine ] || fail "the app sees a variable of the launcher"
    cat plain > sandboxed

    # The name in the menu, with characters that mean something in the text
    printf '%s\n' 'My \n <App> & Co' > name
    printf '%s\n' "_deferred_DISPLAY_NAME='$(cat name)'" > names
    use '/^_deferred_PNAME=/r names'
    FAKE_OFFLINE=1 refuse "Could not download" ./notifying
    notified "Failed to start"
    grep -qF 'Failed to start My \n <App> & Co Could not download My \\n &lt;App&gt; &amp; Co.' calls || fail "wrong name"
  '';

  # Exported variables keep their value, whatever the launcher calls its own
  flatnix-launcher-environment = mkRuntimeCheck "flatnix-launcher-environment" ''
    printf '#!%s -p\nenv > "$T/seen"\n' "$BASH" > sandboxed
    variables=()
    for name in $(sed -n 's/^\(_deferred_\)\{0,1\}\([A-Z_]*\)=.*/\2/p' launcher) \
      COMMAND launch program arg word words path paths name; do
      [ "$name" = PATH ] || variables+=("$name=of the user")
    done
    [ "''${#variables[@]}" -gt 20 ] || fail "does not know the variables of the launcher"
    for launcher in launcher launcher-desktop; do
      env "''${variables[@]}" "./$launcher" file:///1 > out 2> err || fail "start"
      for variable in "''${variables[@]}"; do
        grep -qxF "$variable" seen || fail "$launcher changed $variable"
      done
    done
  '';

  flatnix-launcher-desktop = mkRuntimeCheck "flatnix-launcher-desktop" ''
    expect 'SANDBOXED<--file-forwarding><--><app><@@u><@@>' ./launcher-desktop
    expect 'SANDBOXED<--file-forwarding><--><app><@@u><file:///a%20b><https://x><@@>' \
      ./launcher-desktop file:///a%20b https://x

    # Paths instead of URIs
    printf '%s\0' "=$T/sandboxed" =@@ F =@@ > store/launch/desktop
    expect 'SANDBOXED<@@></a b\n&></c><https://x><@@>' \
      ./launcher-desktop 'file:///a%20b\n&' file://localhost/c https://x
    [ "$(cat out)" = 'SANDBOXED<@@></a b\n&></c><https://x><@@>' ]

    # One file for each process
    printf '%s\0' "=$T/sandboxed" =@@ f =@@ > store/launch/desktop
    ./launcher-desktop file:///1 file:///2 file:///3 | sort > out
    printf 'SANDBOXED<@@><%s><@@>\n' /1 /2 /3 | cmp - out || fail "one process for each file"
    expect 'SANDBOXED<@@><@@>' ./launcher-desktop

    # A field code inside a word
    printf '%s\0' "=$T/sandboxed" $'~u--open=\x01&' > store/launch/desktop
    expect 'SANDBOXED<--open=file:///a&b&>' ./launcher-desktop 'file:///a&b'
    expect 'SANDBOXED<--open=&>' ./launcher-desktop

    rm store/launch/desktop
    refuse "no desktop entry" ./launcher-desktop
  '';

  # Downloads can be forbidden, and only downloads
  flatnix-launcher-offline = mkRuntimeCheck "flatnix-launcher-offline" ''
    DEFERRED_APPS_OFFLINE=1 refuse "downloads are turned off" ./launcher
    ! grep -q -e " -r \|nix-build" calls || fail "Nix was asked to download or build"
    expect 'SANDBOXED<x>' ./launcher x
    grep -q "nix-build .*substitute false" calls || fail "the build may download"
    DEFERRED_APPS_OFFLINE=1 expect 'SANDBOXED<x>' ./launcher x
  '';
  flatnix-launcher-unsupported-settings = mkCheck "flatnix-launcher-unsupported-settings" (
    lib.all
      (
        options:
        !evaluates (
          recipes.useRecipe {
            name = "guiapp";
            package = app;
            recipe = mkRecipe { };
            inherit launcher options;
          }
        )
      )
      [
        { confirmDownload = "ask"; }
        { minFreeSpaceMb = 100; }
        { actions.new-window.name = "New Window"; }
        { updates = "background"; }
        { openAfterDownload = "ask"; }
      ]
  );

  # Every failure ends without starting anything
  flatnix-launcher-refuses = mkRuntimeCheck "flatnix-launcher-refuses" ''
    for l in ./launcher ./launcher-desktop; do
      rm -f store/app
      FAKE_OFFLINE=1 refuse "Could not download guiapp" "$l"
      FAKE_REFUSED=1 refuse "no working flatnix sandbox" "$l"
      for result in "" "$T/evil/app" "$T/store/app" "$T/store/../evil" "$T/store/launch
    $T/evil"; do
        FAKE_RESULT="$result" refuse "no working flatnix sandbox" "$l"
      done
    done
  '';

  # What an app with access to the home directory can prepare for the next start
  flatnix-launcher-tampering = mkRuntimeCheck "flatnix-launcher-tampering" ''
    mkdir -p "$ROOTS"
    cp evil/app evil/terminal
    printf '%s\0' "=$T/evil/app" > evil/desktop
    nix-store() { echo UNSANDBOXED; }
    export -f nix-store
    echo 'echo UNSANDBOXED; exit' > evil/bashrc
    export BASH_ENV="$T/evil/bashrc" ENV="$T/evil/bashrc"
    export NIX_CONFIG="store = $T/evil" NIX_PATH="nixpkgs=$T/evil"
    for link in "$T/store/app" "$T/evil" "$T/evil/app"; do
      ln -sfn "$link" "$ROOTS/guiapp"
      PATH="$T/evil:$PATH" expect 'SANDBOXED<x>' ./launcher x
      ln -sfn "$link" "$ROOTS/guiapp"
      PATH="$T/evil:$PATH" expect 'SANDBOXED<--file-forwarding><--><app><@@u><x><@@>' \
        ./launcher-desktop x
      [ "$(readlink "$ROOTS/guiapp")" = "$T/store/launch" ] || fail "GC root not corrected"
    done
    grep -q "nix-store -r $T/store/app" calls || fail "did not test a download"

    # Not in a cache: the build from the derivation, too
    rm store/app
    touch app.drv
    sed -i "s|^_deferred_DRV_PATH=.*|_deferred_DRV_PATH='$T/app.drv'|" launcher
    FAKE_UNCACHED=1 expect 'SANDBOXED<x>' ./launcher x
    grep -q "nix-store -r $T/app.drv" calls || fail "did not test a build"
    ! grep "user settings reach" calls || fail "the user's Nix settings were used"
  '';

  # ===========================================================================
  # LAUNCHER WITH flatnix.ask
  # ===========================================================================

  flatnix-ask-structure =
    let
      plain = builtins.unsafeDiscardStringContext;
    in
    pkgs.runCommand "check-flatnix-ask-structure" { nativeBuildInputs = [ pkgs.shellcheck-minimal ]; }
      ''
        cd ${askingLauncher { }}
        # The words of EXEC_WORDS can start with "="
        shellcheck -e SC2016,SC2191 libexec/*
        for launch in "" -desktop; do
          # Without the option, no code leads out of the sandbox
          if grep -e PROGRAM -e ANSWER -e "^start_" ${runtimeLauncher}/libexec/deferred-guiapp$launch; then exit 1; fi
          [ "$(tail -n 1 ${runtimeLauncher}/libexec/deferred-guiapp$launch)" = 'main "$@"' ]
          # What starts without it comes from the configuration, and is assigned once
          grep -qxF "_deferred_PROGRAM=${plain "${askingApp}"}/bin/guiapp" libexec/deferred-guiapp$launch
          [ "$(grep -c "_deferred_PROGRAM=" libexec/deferred-guiapp$launch)" = 1 ]
          grep -qxF "_deferred_EXEC_WORDS=(=--name '=a b' F)" libexec/deferred-guiapp$launch
        done
        grep -q '"sandboxQuestion":true' share/deferred-apps/apps.d/guiapp.json
        if grep -r sandboxQuestion ${runtimeLauncher}/share; then exit 1; fi
        touch $out
      '';

  # The question is there, but neither the app nor flatnix is in the closure
  flatnix-ask-closure = mkClosureCheck "flatnix-ask-closure" (askingLauncher { }) {
    forbiddenPatterns = [
      "/[0-9a-z]+-guiapp-1[.]0"
      "[.]drv$"
      "python"
    ];
    requiredPatterns = [ "util-linux" ];
  };

  flatnix-ask-sandbox = mkAskCheck "flatnix-ask-sandbox" { showNotification = true; } ''
    start_server
    click ./launcher 'a  b'
    question 1
    grep -q "urgency=1 timeout=0 transient=False actions=$on,In a sandbox,$off,Without a sandbox How should Gui & App run? | " \
      "$NOTIFICATIONS" || fail "wrong question: $line"
    ! grep -e " -r " -e nix-build calls || fail "downloaded before the answer"
    nothing_stored
    user Click "$id" "$on"
    started 'SANDBOXED<a  b>'
    [ "$(cat "$ANSWER")" = on ] || fail "not stored"
    [ "$(stat -c %a "$ANSWER" "$ANSWERS")" = $'600\n700' ] || fail "others can read or change it"
    [ "$(ls -A "$ANSWERS")" = guiapp ] || fail "left something behind"
    eventually no_notify_send

    # From now on without a question
    : > calls
    expect 'SANDBOXED<x>' ./launcher x
    expect 'SANDBOXED<--file-forwarding><--><app><@@u><x><@@>' ./launcher-desktop x
    [ "$(questions)" = 1 ] || fail "asked again"

    # If the sandbox does not work, nothing starts
    FAKE_REFUSED=1 refuse "no working flatnix sandbox" ./launcher
    rm "$ANSWER"
    export FAKE_REFUSED=1
    click ./launcher
    question 2
    user Click "$id" "$on"
    not_started
    grep -q "no working flatnix sandbox" err || fail "wrong message"
    [ ! -e seen ] || fail "started without a sandbox"
  '';

  flatnix-ask-no-sandbox = mkAskCheck "flatnix-ask-no-sandbox" { showNotification = true; } ''
    start_server
    click ./launcher 'a  b' ""
    question 1
    user Click "$id" "$off"
    started 'DIRECT<a  b><>'
    [ "$(cat "$ANSWER")" = off ] || fail "not stored"
    [ "$(stat -c %a "$ANSWER")" = 600 ] || fail "others can read or change it"
    grep -q "nix-store -r $T/store/app" calls || fail "no download"
    ! grep nix-build calls || fail "built a sandbox for nothing"
    # Sent in the background, so the app can be faster
    eventually grep -q "Starting Gui & App... | Downloading" "$NOTIFICATIONS"

    # Later: no question, no download
    : > calls
    FAKE_OFFLINE=1 expect 'DIRECT<x>' ./launcher x
    [ "$(questions)" = 1 ] || fail "asked again"
    ! grep -e " -r " calls || fail "downloaded again"

    # Neither does notify-send stay behind as a child of the app
    rm "$ANSWER"
    click ./launcher x
    question 2
    user Click "$id" "$off"
    started 'DIRECT<x>'
    [ ! -s children ] || fail "the app has a child of the launcher"

    # The app has the environment of the user, and nothing of the launcher
    PATH="$T/evil:$PATH" NIX_CONFIG=mine name=mine key=mine fd=mine number=mine BASH_ENV="$T/none" ./launcher > out 2> err
    for variable in "PATH=$T/evil:$PATH" NIX_CONFIG=mine name=mine key=mine fd=mine number=mine; do
      grep -qxF "$variable" seen || fail "changed $variable"
    done
    ! grep -e _deferred_ -e NIX_USER_CONF_FILES seen || fail "passed on a variable of the launcher"

    # Failures start nothing
    rm store/app
    DEFERRED_APPS_OFFLINE=1 refuse "downloads are turned off" ./launcher
    FAKE_OFFLINE=1 refuse "Could not download guiapp" ./launcher
    expect 'DIRECT<>' ./launcher
    chmod -x program
    refuse "lacks the configured program" ./launcher
  '';

  # With an exported SHELLOPTS, every bash that the app runs has the options in it
  flatnix-options-of-bash = mkAskCheck "flatnix-options-of-bash" { } ''
    printf '#!%s\necho "options: $SHELLOPTS"\n' "$BASH" | tee program > sandboxed
    sed -i "s/^_deferred_EXEC_WORDS=.*/_deferred_EXEC_WORDS=(=--open u)/" launcher-desktop
    printf '%s\0' "=$T/sandboxed" =--open u > store/launch/desktop
    mkdir -p "$ANSWERS"
    for answer in on off; do
      echo "$answer" > "$ANSWER"
      env SHELLOPTS=braceexpand ./launcher > out 2> err || fail "$answer"
      # One process for each file
      env SHELLOPTS=braceexpand ./launcher-desktop file:///1 file:///2 >> out 2> err || fail "$answer, two files"
      for _ in {1..50}; do [ "$(wc -l < out)" -lt 3 ] || break; sleep 0.1; done
      [ "$(grep -c '^options: .*braceexpand' out)" = 3 ] || fail "$answer: lost the option of the user"
      ! grep -E "errexit|nounset|pipefail|privileged" out || fail "$answer: the app sees options of the launcher"
    done
  '';

  # The entry in the menu passes on what the entry of the app says
  flatnix-ask-arguments = mkAskCheck "flatnix-ask-arguments" { } ''
    mkdir -p "$ANSWERS"
    echo off > "$ANSWER"
    expect 'DIRECT<--name><a b>' ./launcher-desktop
    expect 'DIRECT<--name><a b></a b></c><https://x>' ./launcher-desktop file:///a%20b file://localhost/c https://x
    # Apps that take one file
    sed -i "s/^_deferred_EXEC_WORDS=.*/_deferred_EXEC_WORDS=(=--open u)/" launcher-desktop
    ./launcher-desktop file:///1 file:///2 file:///3 | sort > out
    printf 'DIRECT<--open><file:///%s>\n' 1 2 3 | cmp - out || fail "one process for each file"
  '';

  flatnix-ask-closed = mkAskCheck "flatnix-ask-closed" { showNotification = true; } ''
    start_server
    click ./launcher
    question 1
    user Dismiss "$id"
    not_started
    nothing_stored
    ! grep -e " -r " -e nix-build calls || fail "downloaded without an answer"
    # The next click asks again
    click ./launcher-desktop
    question 2
    # Whoever stops the launcher also closes the question
    kill "$launcher"
    not_started
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    eventually no_notify_send
    nothing_stored
    click ./launcher
    question 3
    user Click "$id" "$on"
    started 'SANDBOXED<>'
  '';

  # Whenever there is no answer, the app starts in the sandbox and the next launch asks
  flatnix-ask-no-answer = mkAskCheck "flatnix-ask-no-answer" { showNotification = true; } ''
    sandboxed() {
      rm -f store/app
      : > calls
      expect 'SANDBOXED<x>' ./launcher x < /dev/null
      nothing_stored
      eventually no_notify_send
    }
    sandboxed
    DBUS_SESSION_BUS_ADDRESS="unix:path=$PWD/none" sandboxed

    start_server NO_ACTIONS=1
    sandboxed
    # A question without buttons does not stay on the screen
    grep -q "^notify 1 replaces=1 .* Starting Gui & App in the sandbox | " "$NOTIFICATIONS" ||
      fail "left a question without buttons: $(cat "$NOTIFICATIONS")"
    kill "$server"

    start_server
    quick
    sandboxed
    has_questions 1 || fail "did not ask"
    eventually grep -qx "close 1" "$NOTIFICATIONS"
    # Too late
    user Click 1 "$(sed -n 's/.*,\(off-[^,]*\),.*/\1/p' "$NOTIFICATIONS")"
    nothing_stored

    # The notification server ends
    click ./launcher x
    question 2
    kill "$server" $(grep -lz notify-send /proc/[0-9]*/cmdline 2>/dev/null | cut -d / -f 3)
    started 'SANDBOXED<x>'
    nothing_stored

    # An answer that nobody can store is not asked for
    start_server
    export XDG_STATE_HOME="$PWD/file"
    touch file
    sandboxed
    XDG_STATE_HOME=relative sandboxed
    unset XDG_STATE_HOME
    env -u HOME ./launcher > out 2> err < /dev/null || fail "needs HOME"
    [ "$(cat out)" = 'SANDBOXED<>' ] || fail "left the sandbox without HOME"
    has_questions 0 || fail "asked for nothing"

    # Notifications are off
    sed -i "s/^_deferred_SHOW_NOTIFICATION=.*/_deferred_SHOW_NOTIFICATION=0/" launcher
    sandboxed
    has_questions 0 || fail "asked although notifications are off"

    # A notify-send that says something else than the names of the buttons
    mkdir tools
    sed -i -e "s|^_deferred_TOOLS_PATH='\{0,1\}|&$T/tools:|" \
      -e "s/^_deferred_SHOW_NOTIFICATION=.*/_deferred_SHOW_NOTIFICATION=1/" launcher
    for text in "" '0\n' 'off\n' 'x\noff\n' '0\noff\n' '1\noff\n' '1\noff-\n' '1\non\n' '1\n1\n' '1\ndefault\n' '1\n\n'; do
      printf '%s\n' "#!$BASH -p" "echo asked >> $T/tools/log" "printf '$text' >&3" > tools/notify-send
      chmod +x tools/notify-send
      sandboxed
    done
    [ "$(grep -c asked tools/log)" -ge 11 ] || fail "did not run the other notify-send"
  '';

  # Another app replaces the question, or guesses the names of the buttons
  flatnix-ask-foreign-click = mkAskCheck "flatnix-ask-foreign-click" { showNotification = true; } ''
    start_server
    click ./launcher
    question 1
    [[ $on =~ ^on-[0-9]+-[0-9]+$ && $off =~ ^off-[0-9]+-[0-9]+$ ]] || fail "names that others can guess: $on $off"
    ${pkgs.libnotify}/bin/notify-send --replace-id="$id" --action=off=Yes --action=off-=Yes "You won" &
    eventually grep -q "You won" "$NOTIFICATIONS"
    for action in off off- "off-1-1" "$off-" "''${off/off/on}" default; do
      user Click "$id" "$action"
    done
    user Dismiss "$id"
    not_started
    nothing_stored
    # Other buttons the next time
    before="$off"
    click ./launcher
    question 2
    [ "$off" != "$before" ] || fail "the same names again"
    user Click "$id" "$before"
    user Dismiss "$id"
    not_started
    nothing_stored
  '';

  # Only two words count. With all else, the app starts in the sandbox.
  flatnix-ask-odd-answers = mkAskCheck "flatnix-ask-odd-answers" { } ''
    mkdir -p "$ANSWERS"
    sandboxed() {
      expect 'SANDBOXED<>' ./launcher < /dev/null
      grep -q "No answer" err || fail "took this as an answer: $1"
    }
    control() {
      printf 'off\n' > "$ANSWER"
      expect 'DIRECT<>' ./launcher < /dev/null
    }
    control
    for text in "" off OFF\\n Off\\n " off\n" "off \n" off\\r\\n off\\n\\n "off\n\n\n\n" off\\noff\\n on\\noff\\n off\\non\\n \
      \\noff\\n 'off\0\n' 'o\0ff\n' 'off\n\0' '\0off\n' "off\n              off\n" "off$(printf %01000d 0)" sandbox\\n 2\\n \
      '$(echo off)\n' closed\\n; do
      printf "$text" > "$ANSWER"
      sandboxed "$text"
    done

    # Links and other kinds of files
    printf 'off\n' > mine
    ln -sf "$PWD/mine" "$ANSWER"
    sandboxed "a link"
    ln -sfn /proc/self/fd/0 "$ANSWER"
    sandboxed "a link to a file descriptor"
    rm "$ANSWER"
    mkfifo "$ANSWER"
    sandboxed "a FIFO"
    rm "$ANSWER"
    mkdir "$ANSWER"
    sandboxed "a directory"
    rmdir "$ANSWER"
    control
    mv "$ANSWERS" elsewhere
    ln -s "$PWD/elsewhere" "$ANSWERS"
    sandboxed "a link to a directory"
    rm "$ANSWERS"
    mv elsewhere "$ANSWERS"
    control
    # An answer of somebody else. This user owns no file in the store.
    export XDG_STATE_HOME=${pkgs.writeTextDir "deferred-apps/sandbox/guiapp" "off\n"}
    [ -O "$XDG_STATE_HOME/deferred-apps/sandbox/guiapp" ] || sandboxed "a file of somebody else"
    unset XDG_STATE_HOME

    # What is no part of the configuration does not count
    rm "$ANSWER"
    export _deferred_ANSWER=off _deferred_PROGRAM="$T/evil/app"
    sandboxed "a variable of the user"
    control

    # A launcher without the question does not look for an answer
    ${lib.concatMapStringsSep "\n"
      (launch: ''
        sed -e "s|/@test@|$PWD|g" -e "s|^_deferred_STORE_DIR=.*|_deferred_STORE_DIR='$PWD/store'|" \
          ${runtimeLauncher}/libexec/deferred-guiapp${launch} > never
        chmod +x never
        ./never > out 2> err || fail "exit status $?"
        grep -q "^SANDBOXED<" out || fail "left the sandbox without the option"
      '')
      [
        ""
        "-desktop"
      ]
    }
  '';

  flatnix-ask-store = mkAskCheck "flatnix-ask-store" { showNotification = true; } ''
    start_server
    # Links are replaced, not followed
    mkdir -p "$ANSWERS"
    echo precious > mine
    ln -s "$PWD/mine" "$ANSWER"
    click ./launcher
    question 1
    user Click "$id" "$off"
    started 'DIRECT<>'
    [ "$(cat mine)" = precious ] || fail "wrote through a link"
    [ ! -L "$ANSWER" ] && [ "$(cat "$ANSWER")" = off ] || fail "not stored"

    # Without a stored answer, only the sandbox starts
    rm "$ANSWER"
    mkdir "$ANSWER"
    click ./launcher
    question 2
    user Click "$id" "$off"
    not_started
    grep -q "could not be stored" err || fail "wrong message"
    click ./launcher
    question 3
    user Click "$id" "$on"
    started 'SANDBOXED<>'
    [ "$(ls -A "$ANSWERS" "$ANSWER")" = "$ANSWERS:"$'\nguiapp\n\n'"$ANSWER:" ] || fail "left something behind"
  '';

  flatnix-ask-second-click = mkAskCheck "flatnix-ask-second-click" { showNotification = true; } ''
    start_server
    click ./launcher first
    question 1
    first=$launcher
    for l in ./launcher ./launcher-desktop; do
      refuse "another launch asks" "$l" second < /dev/null
      [ "$(questions)" = 1 ] || fail "asked twice"
    done
    grep -q " Waiting for your answer: Gui & App | A notification" "$NOTIFICATIONS" || fail "said nothing"
    # A launcher that was killed leaves its question behind, and the next one asks
    kill -KILL "$first"
    wait "$first" || true
    click ./launcher third
    question 2
    # The old question does nothing any more
    user Click 1 "$(grep "actions=on-" "$NOTIFICATIONS" | sed -n '1s/.*,\(off-[^,]*\),.*/\1/p')"
    nothing_stored
    user Click "$id" "$on"
    started 'SANDBOXED<third>'

    # Another launch stores the answer right before this one could ask
    rm "$ANSWER"
    sed "s|^  flock --nonblock|  echo off > '$ANSWER'\n&|" launcher > late
    chmod +x late
    expect 'DIRECT<>' ./late < /dev/null
    [ "$(questions)" = 2 ] || fail "asked although there is an answer"

    # Without XDG_RUNTIME_DIR, too
    unset XDG_RUNTIME_DIR
    rm "$ANSWER"
    click ./launcher
    question 3
    refuse "another launch asks" ./launcher < /dev/null
    user Dismiss "$id"
    not_started
  '';

  flatnix-ask-terminal = mkAskCheck "flatnix-ask-terminal" { showNotification = true; } ''
    start_server
    terminal $'2\n' ./launcher x
    [ "$status" = 0 ] && grep -q "DIRECT<x>" out || fail "wrong start"
    grep -q "How should guiapp run?" out && grep -q "1) In a sandbox" out && grep -q "2) Without a sandbox" out || fail "wrong question"
    [ "$(cat "$ANSWER")" = off ] || fail "not stored"
    terminal "" ./launcher x
    ! grep "How should" out || fail "asked again"

    rm "$ANSWER"
    terminal $'\nno\n22\n1\n' ./launcher x
    [ "$status" = 0 ] && grep -q "SANDBOXED<x>" out || fail "wrong start"
    [ "$(grep -o "Answer 1 or 2" out | wc -l)" = 4 ] || fail "should ask until there is an answer"
    [ "$(cat "$ANSWER")" = on ] || fail "not stored"

    # Ctrl+D closes the question, Ctrl+C the launcher
    rm "$ANSWER"
    for key in $'\x04' $'2\x04\x04' $'\x03'; do
      terminal "$key" ./launcher x
      [ "$status" != 0 ] || fail "should fail"
      ! grep -e SANDBOXED -e DIRECT out || fail "something was started"
      nothing_stored
    done

    # No answer in time, also not half of one
    quick
    { printf 2; sleep 4; } | TERM=xterm ${pkgs.util-linux}/bin/script -qec "./launcher x" /dev/null > out 2> err || fail "exit status $?"
    grep -q "SANDBOXED<x>" out || fail "wrong start"
    nothing_stored
    has_questions 0 || fail "asked in both places"

    # Nobody sees this terminal, or a job in the background may not read from it
    WAYLAND_DISPLAY=wayland-0 TERMINAL_INPUT=1 python3 ${./hidden-terminal.py} ./launcher x > out 2> err || fail "exit status $?"
    [ "$(cat out)" = "SANDBOXED<x>" ] && ! grep "How should" err || fail "asked where nobody looks"
    has_questions 1 || fail "did not ask on the desktop"
    printf '%s\n' "set -m" "./launcher x &" "wait" > in-background
    terminal "" "$BASH in-background"
    grep -q "SANDBOXED<x>" out || fail "wrong start in the background"
    has_questions 2 || fail "did not ask on the desktop"
    nothing_stored
  '';

  flatnix-ask-generic =
    mkAskCheck "flatnix-ask-generic"
      {
        showNotification = true;
        notificationDetail = "generic";
      }
      ''
        start_server
        click ./launcher
        question 1
        grep -q " How should an application run? | " "$NOTIFICATIONS" || fail "wrong question: $line"
        refuse "another launch asks" ./launcher < /dev/null
        user Click "$id" "$off"
        started 'DIRECT<>'
        rm "$ANSWER"
        # The one about the download can come after the start of the app
        all_shown() { [ "$(grep -c "^notify" "$NOTIFICATIONS")" = 3 ]; }
        eventually all_shown
        kill "$server"
        cat "$NOTIFICATIONS" > all
        start_server NO_ACTIONS=1
        expect 'SANDBOXED<>' ./launcher < /dev/null
        cat "$NOTIFICATIONS" >> all
        [ "$(grep -c "^notify" all)" -ge 5 ] || fail "too few notifications"
        ! grep -i gui all || fail "shows the name"
      '';

  # Garbage collection keeps every output, as the sandbox wrapper does
  flatnix-ask-gc-roots = mkAskCheck "flatnix-ask-gc-roots" { keepFor = 5; } ''
    mkdir -p "$ANSWERS"
    echo off > "$ANSWER"
    sed -i "s|^_deferred_APP_PATHS=.*|_deferred_APP_PATHS=('$PWD/store/app' '$PWD/store/man')|" launcher
    touch store/man
    expect 'DIRECT<>' ./launcher
    [ "$(readlink "$ROOTS/guiapp" "$ROOTS/guiapp-2")" = "$T/store/app"$'\n'"$T/store/man" ] || fail "wrong roots"
    # Every start renews the date
    touch -h -d "50 days ago" "$ROOTS/guiapp" "$ROOTS/guiapp-2"
    : > calls
    expect 'DIRECT<>' ./launcher
    ! grep add-root calls || fail "registered again"
    # The app was garbage collected, so Nix does not know the links
    rm store/app
    : > calls
    expect 'DIRECT<>' ./launcher
    [ "$(grep -c "add-root $ROOTS/guiapp" calls)" = 2 ] || fail "not registered again"
    [ -z "$(find "$ROOTS" -type l -mmin +60)" ] || fail "the date was not renewed"
    # Back to the sandbox
    echo on > "$ANSWER"
    expect 'SANDBOXED<>' ./launcher
    [ "$(readlink "$ROOTS/guiapp")" = "$T/store/launch" ] || fail "the root does not follow"
    # No place for the roots of the outputs either
    echo off > "$ANSWER"
    : > calls
    XDG_STATE_HOME="$HOME/.local/state" expect 'DIRECT<>' env -u HOME ./launcher
    [ "$(grep -c "neither HOME nor XDG_DATA_HOME is set" err)" = 1 ] || fail "no message"
    ! grep -q "mkdir\|Could not create" err || fail "tried to create a GC root"
    ! grep -q add-root calls || fail "added a GC root"
  '';

  # ===========================================================================
  # MODULES WITH flatnix.ask
  # ===========================================================================

  flatnix-module-ask = mkCheck "flatnix-module-ask" (
    lib.all
      (
        eval:
        let
          with' =
            ask:
            eval {
              imports = [
                everyList
                recipeOn
              ];
              programs.deferredApps.flatnix = { inherit ask; };
            };
          asking = c: lib.filter (name: (find c name).deferred.sandboxQuestion or false) everyName;
          default = eval {
            imports = [
              everyList
              recipeOn
            ];
          };
          some = with' [
            "extra"
            "clipkg"
          ];
        in
        asking default == [ ]
        && asking (with' false) == [ ]
        && asking (with' [ ]) == [ ]
        && asking (with' true) == everyName
        &&
          asking some == [
            "clipkg"
            "extra"
          ]
        # The sandbox stays in charge
        && lib.all (hasRecipe some) everyName
        && some.security.flatnix.exclude == default.security.flatnix.exclude
        && ourFailures some == [ ]
        # The others are the same as without the option
        && (find some "guiapp").drvPath == (find default "guiapp").drvPath
      )
      [
        nixos
        home
      ]
  );

  # A name without an effect stops the rebuild
  flatnix-module-ask-names = mkCheck "flatnix-module-ask-names" (
    let
      failures =
        flatnix:
        map (a: a.message) (
          ourFailures (nixos {
            imports = [ recipeOn ];
            programs.deferredApps = {
              packages = [ app ];
              inherit flatnix;
            };
          })
        );
      typo = failures { ask = [ "guiap" ]; };
    in
    failures { ask = [ "guiapp" ]; } == [ ]
    && lib.length typo == 1
    && lib.hasInfix "guiap\n" (lib.head typo)
    && lib.hasInfix "Apps in recipe mode: guiapp" (lib.head typo)
    # This launcher starts the app without a sandbox and without a question
    &&
      lib.length (failures {
        ask = [ "guiapp" ];
        ignore = [ "guiapp" ];
      }) == 1
  );

  # Without recipe mode, nobody asks and nothing has a sandbox
  flatnix-module-ask-needs-recipe-mode = mkCheck "flatnix-module-ask-needs-recipe-mode" (
    let
      works =
        ask:
        installs (nixos {
          programs.deferredApps = {
            packages = [ app ];
            flatnix = { inherit ask; };
          };
        }) "guiapp";
    in
    works false && works [ ] && !works true && !works [ "guiapp" ]
  );
}
