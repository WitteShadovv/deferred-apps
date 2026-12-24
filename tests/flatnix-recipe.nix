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
  runtimeLauncher = recipes.useRecipe {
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
        { package = app; };
  };

  mkRuntimeCheck =
    name: script:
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

    # keepFor: every start renews the date of the root
    touch -h -d "50 days ago" "$ROOTS/guiapp"
    ./launcher > out 2> err || fail "start"
    [ -n "$(find "$ROOTS/guiapp" -mmin +60)" ] || fail "changed the date without keepFor"
    sed "s|^_deferred_KEEP_FOR=.*|_deferred_KEEP_FOR=1|" launcher > keeping
    chmod +x keeping
    ./keeping > out 2> err || fail "start"
    [ -z "$(find "$ROOTS/guiapp" -mmin +60)" ] || fail "the date was not renewed"

    [ "$(grep -c '^check' calls)" = 0 ] || fail "check without a download"
    env -u HOME ./launcher > out 2> err || fail "needs HOME"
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
}
