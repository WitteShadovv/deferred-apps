# Tests of "deferred-apps rescue" (../cli)
#
# rescue-nixos-* and rescue-home evaluate ../cli/rescue.nix with a real NixOS and a
# real Home Manager. cli-rescue runs the whole command, with a real Nix that builds,
# on tiny configurations made with evalModules.
#
{
  pkgs,
  lib,
  self,
  helpers,
}:

let
  inherit (helpers) mkCheck evalModule minimalNixosConfig;

  cli = pkgs.callPackage ../cli { };
  rescue = import ../cli/rescue.nix;
  source = toString ../.;

  app = pkgs.runCommand "acme-app-1.0" { meta.mainProgram = "acme"; } "exit 1";
  unfree = app // {
    meta = app.meta // {
      license = lib.licenses.unfree;
    };
  };
  drvPath = builtins.unsafeDiscardStringContext app.drvPath;
  plain = builtins.unsafeDiscardStringContext;
  hash = package: plain package.drvPath;

  plainNixos =
    config:
    lib.nixosSystem {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        minimalNixosConfig
        { nixpkgs = { inherit pkgs; }; }
        config
      ];
    };

  homeManagerSource = builtins.fetchTarball {
    url = "https://github.com/nix-community/home-manager/archive/${pkgs.home-manager.src.rev}.tar.gz";
    sha256 = pkgs.home-manager.src.outputHash;
  };

  # Replaces acme-app in the configuration. `packages` picks the list to look at,
  # `launcher` is what has to be there instead. What the command does with the
  # recipes is in cli-rescue.
  mkRescueCheck =
    name:
    {
      kind ? "nixos",
      machine,
      packages,
      place,
      launcher ? null,
      # The .drv files that the new configuration has to keep
      recipes ? null,
    }:
    let
      before = rescue { inherit kind; } machine;
      after = rescue {
        inherit kind drvPath source;
      } machine;
      old = map hash (packages machine.config);
      new = map hash (packages after.machine.config);
      launchers = lib.filter (package: lib.getName package == "deferred-acme-app") (
        packages after.machine.config
      );
    in
    mkCheck name (
      lib.elem {
        name = "acme-app";
        inherit drvPath place;
        program = "acme";
      } before.packages
      && lib.elem drvPath old
      && !(lib.elem drvPath new)
      # Everything else is still there
      && lib.subtractLists new old == [ drvPath ]
      && lib.length launchers == 1
      && (launcher == null || map hash launchers == [ (hash launcher) ])
      && (
        recipes == null
        ||
          !(lib.elem drvPath (map plain (recipes machine.config)))
          && lib.elem drvPath (map plain (recipes after.machine.config))
      )
      && lib.hasSuffix ".drv" after.build
      && before.build != after.build
    );

  flake = pkgs.writeText "flake.nix" ''
    {
      outputs = _:
        let
          lib = import ./lib;
          make = name: args: script: derivation ({
            inherit name;
            system = "${pkgs.stdenv.hostPlatform.system}";
            builder = "/bin/sh";
            args = [ "-c" script ];
          } // args);
          good = name: needs: program:
            make name { inherit needs; } "echo $needs > $out"
            // { meta = lib.optionalAttrs (program != null) { mainProgram = program; }; };
          bad = name: make name { } "echo 'curl: (22) error: 404'; exit 1";

          pkgs = {
            inherit lib;
            # They read all they get, or nobody notices a file that the command does not have
            runCommand = name: env: script: builtins.seq (builtins.stringLength script) (
              make name (removeAttrs env [ "meta" "passthru" ]) "echo launcher > $out" // { inherit (env) meta; }
            );
            writeText = name: text: builtins.toFile name (builtins.unsafeDiscardStringContext text);
            makeDesktopItem = entry: builtins.deepSeq entry (make "''${entry.name}.desktop" { } "echo > $out");
            libnotify = good "libnotify" [ ] "notify-send";
            papirus-icon-theme = throw "the icon theme is a large download";
          };
          acme = good "acme-1.0" [ (bad "acme-src") ] "acme";
          rival = good "rival-1.0" [ (bad "rival-src") ] "rival";
          fine = good "fine-1.0" [ ] "fine";
          broken-library = bad "libfoo-1.0";

          options = { config, ... }: {
            options = {
              environment.systemPackages = lib.mkOption { type = lib.types.listOf lib.types.raw; default = [ ]; };
              environment.pathsToLink = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
              users.users = lib.mkOption {
                default = { };
                type = lib.types.attrsOf (lib.types.submodule {
                  options.packages = lib.mkOption { type = lib.types.listOf lib.types.raw; default = [ ]; };
                });
              };
              home.packages = lib.mkOption { type = lib.types.listOf lib.types.raw; default = [ ]; };
              service = lib.mkOption { default = "none"; };
              system.build.toplevel = lib.mkOption { type = lib.types.raw; };
            };
            config.system.build.toplevel = make "system" {
              packages = config.environment.systemPackages ++ config.home.packages
                ++ lib.concatMap (user: user.packages) (lib.attrValues config.users.users);
              inherit (config) service;
            } "echo $packages > $out";
          };
          deferredApps = { config, ... }: {
            options.programs.deferredApps = {
              enable = lib.mkEnableOption "it";
              packages = lib.mkOption { default = [ ]; type = lib.types.listOf lib.types.raw; };
              keepDrv = lib.mkEnableOption "recipes";
            };
            config.environment.systemPackages =
              map (p: good "deferred-''${lib.getName p}" ([ "with-my-settings" ]
                # The recipe as a file, without building it
                ++ lib.optional config.programs.deferredApps.keepDrv (builtins.unsafeDiscardOutputDependency p.drvPath)
              ) null) config.programs.deferredApps.packages;
          };
          evaluate = modules: lib.evalModules { modules = [ options { _module.args = { inherit pkgs; }; } ] ++ modules; };
          nixos = modules: evaluate modules // { inherit pkgs; };
          system = packages: nixos [ { environment.systemPackages = packages; } ];
          home = machine: {
            inherit (machine) config options;
            inherit pkgs;
            activationPackage = machine.config.system.build.toplevel;
            extendModules = args: home (machine.extendModules args);
          };
        in
        {
          nixosConfigurations = {
            app = system [ fine acme ];
            forced = nixos [ { environment.systemPackages = lib.mkForce [ fine acme ]; } ];
            user = nixos [ { users.users.bob.packages = [ acme ]; } ];
            module = nixos [
              deferredApps
              { programs.deferredApps.enable = true; environment.systemPackages = [ fine acme ]; }
            ];
            keep-drv = nixos [
              deferredApps
              {
                programs.deferredApps = {
                  enable = true;
                  keepDrv = true;
                  # Is a launcher already, and its source fails as well
                  packages = [ (good "other-1.0" [ (bad "acme-src") ] "other") ];
                };
                environment.systemPackages = [ fine acme ];
              }
            ];
            slow = system [ fine (good "slow-1.0" [ (make "slow-src" { } "echo > /build-started; read -t 60 < /go-on; exit 1") ] "slow") ];
            inner-library = system [ fine (good "solo-1.0" [ broken-library ] "solo") ];
            healthy = system [ fine ];
            library = system [ (good "one-1.0" [ broken-library ] "one") (good "two-1.0" [ broken-library ] "two") ];
            installed-library = system [ fine broken-library ];
            two = system [ fine acme rival ];
            twice = nixos [ { environment.systemPackages = [ acme ]; service = good "unit-acme.service" [ acme ] null; } ];
            service = nixos [ { service = good "unit-web.service" [ (bad "web-server") ] null; } ];
            refused = system [ (throw "Package ‘old-1.0’ in /x.nix:1 is marked as insecure, refusing to evaluate.") ];
            mistake = system [ (throw "a mistake") ];
          };
          homeConfigurations."alice@pc.lan" = home (evaluate [ { home.packages = [ fine acme ]; } ]);
        };
    }
  '';
in
{
  rescue-nixos = mkRescueCheck "rescue-nixos" {
    machine = plainNixos {
      environment.systemPackages = lib.mkForce [
        pkgs.hello
        app
      ];
    };
    packages = config: config.environment.systemPackages;
    place = "the system";
  };

  rescue-nixos-recipe = mkRescueCheck "rescue-nixos-recipe" {
    machine = evalModule {
      environment.systemPackages = [ app ];
      programs.deferredApps = {
        enable = true;
        keepDrv = true;
        packages = [ pkgs.hello ];
      };
    };
    packages = config: config.environment.systemPackages;
    place = "the system";
    recipes = config: config.system.extraDependencies;
  };

  # The launcher of the command itself leaves the recipe to the system
  rescue-nixos-unfree = mkRescueCheck "rescue-nixos-unfree" {
    machine = plainNixos { environment.systemPackages = [ unfree ]; };
    packages = config: config.environment.systemPackages;
    place = "the system";
    recipes = config: config.system.extraDependencies;
    launcher =
      (import ../package.nix {
        inherit pkgs lib;
        resolveIcons = false;
      }).mkDeferredApp
        {
          package = unfree;
          recipeInLauncher = false;
        };
  };

  # With the module, the launcher has the settings of the configuration
  rescue-nixos-module = mkRescueCheck "rescue-nixos-module" {
    machine = evalModule {
      environment.systemPackages = [ app ];
      programs.deferredApps = {
        enable = true;
        packages = [ pkgs.hello ];
        gcRoot = true;
      };
    };
    packages = config: config.environment.systemPackages;
    place = "the system";
    launcher = helpers.deferredAppsLib.mkDeferredApp {
      package = app;
      gcRoot = true;
    };
  };

  rescue-nixos-user = mkRescueCheck "rescue-nixos-user" {
    machine = plainNixos {
      users.users.bob = {
        isNormalUser = true;
        packages = [ app ];
      };
    };
    packages = config: config.users.users.bob.packages;
    place = "the user bob";
  };

  rescue-nixos-home = mkRescueCheck "rescue-nixos-home" {
    machine = plainNixos {
      imports = [ "${homeManagerSource}/nixos" ];
      users.users.alice.isNormalUser = true;
      home-manager = {
        useUserPackages = true;
        useGlobalPkgs = true;
        users.alice.home = {
          stateVersion = "25.11";
          packages = [ app ];
        };
      };
    };
    packages = config: config.home-manager.users.alice.home.packages;
    place = "Home Manager of alice";
  };

  rescue-home = mkRescueCheck "rescue-home" {
    kind = "home-manager";
    machine = import "${homeManagerSource}/modules" {
      inherit pkgs;
      configuration = {
        imports = [ self.homeManagerModules.default ];
        home = {
          username = "testuser";
          homeDirectory = "/home/testuser";
          stateVersion = "25.11";
          packages = [
            pkgs.hello
            app
          ];
        };
      };
    };
    packages = config: config.home.packages;
    place = "Home Manager";
  };

  cli-rescue =
    pkgs.runCommand "check-cli-rescue"
      {
        nativeBuildInputs = [
          cli
          pkgs.nix
          pkgs.util-linux
        ];
      }
      ''
        fail() {
          echo "FAIL: $1"
          for log in stdout stderr; do
            echo "--- $log"
            cat -v "$log" 2>/dev/null || true
          done
          exit 1
        }
        export HOME="$PWD/home" NIX_STATE_DIR="$PWD/nix-state" NIX_LOG_DIR="$PWD/nix-log" NIX_CONF_DIR="$PWD/conf"
        mkdir -p "$HOME" "$NIX_CONF_DIR" flake
        cat > "$NIX_CONF_DIR/nix.conf" <<CONF
        experimental-features =
        substituters =
        flake-registry =
        build-users-group =
        sandbox = false
        CONF
        nix-store --load-db < ${pkgs.closureInfo { rootPaths = [ cli ]; }}/registration
        cp ${flake} flake/flake.nix
        cp -r ${self.inputs.nixpkgs}/lib flake/lib
        chmod -R u+w flake
        cp -r flake flake-before

        run() {
          status=0
          deferred-apps rescue "$@" > stdout 2> stderr < /dev/null || status=$?
        }
        expect() { [ "$status" = "$1" ] || fail "expected exit status $1, got $status"; }
        has() { grep -qF -- "$1" stdout stderr || fail "no: $1"; }
        # The path in the command to switch, and what is in it
        result() { sed -n 's|^  sudo nix-env -p /nix/var/nix/profiles/system --set \(/nix/store/[^ ]*\) .*|\1|p' stdout; }
        stopped() {
          expect 1
          has "$1"
          ! grep -qF -e "--set" -e "Build with" stdout || fail "should have stopped"
        }

        # Without a terminal: explains, but builds nothing
        run "path:$PWD/flake#app"
        expect 2
        has "Failed: acme-src"
        has "error: 404"
        has "Only the app acme needs it, installed for: the system."
        has "the next normal rebuild tries the real package again"
        has "nothing was built. Add --yes"
        ! ls /nix/store | grep -q -- "-deferred-acme-1[.]0$" || fail "built without a yes"

        # On a terminal: no, then yes
        echo n | script -qec "deferred-apps rescue 'path:$PWD/flake#app'" /dev/null > stdout 2> stderr || true
        has "Build with a launcher instead of acme? [y/N]"
        has "Nothing was built."
        ! ls /nix/store | grep -q -- "-deferred-acme-1[.]0$" || fail "built after a no"
        echo y | script -qec "deferred-apps rescue 'path:$PWD/flake#app'" /dev/null | tr -d '\r' > stdout
        [ -n "$(result)" ] || fail "no command to switch"
        grep -q -- "-deferred-acme" "$(result)" || fail "no launcher"
        grep -q -- "-fine-1.0" "$(result)" || fail "another package is gone"
        ! grep -Eq "/[0-9a-z]*-acme-1.0" "$(result)" || fail "acme is still there"
        grep -qF "&& sudo $(result)/bin/switch-to-configuration switch" stdout || fail "command"
        has "Nothing is active yet"
        has "The next normal rebuild tries the real acme again"

        for name in forced user module inner-library; do
          run "path:$PWD/flake#$name" --yes
          expect 0
          grep -q -- "-deferred-" "$(result)" || fail "$name: no launcher"
        done
        has "Failed: libfoo-1.0"
        has "Only the app solo needs it"
        run "path:$PWD/flake#module" --yes
        grep -q "with-my-settings" "$(grep -o '/nix/store/[^ ]*-deferred-acme' "$(result)")" || fail "not from the module"

        # A launcher that keeps the recipe of its app does not need the app
        run "path:$PWD/flake#keep-drv" --yes
        expect 0
        grep -q -- "-deferred-acme" "$(result)" || fail "keepDrv: no launcher"

        # Somebody edits the configuration during the first build
        cp -r flake edited
        sed -i "s|/build-started|$PWD/started|; s|/go-on|$PWD/go-on|" edited/flake.nix
        mkfifo go-on
        run "path:$PWD/edited#slow" --yes &
        for ((try = 0; try < 600; try++)); do [ ! -e started ] || break; sleep 0.1; done
        [ -e started ] || fail "the build did not start"
        sed -i 's/slow = system \[ fine /slow = system [ /' edited/flake.nix
        echo > go-on
        wait
        # Set in the background, so read it from the output
        status=1
        stopped "the configuration has changed in the meantime"
        rm -r edited

        # Home Manager
        run "path:$PWD/flake#alice@pc.lan" --yes
        expect 0
        grep -Eq "^  /nix/store/[^ ]*/activate$" stdout || fail "no command to activate"
        has "installed for: Home Manager."

        # Nothing to do, and what a launcher cannot solve
        run "path:$PWD/flake#healthy"
        expect 0
        has "nothing to rescue"
        run "path:$PWD/flake#library" --yes
        stopped "several installed packages need libfoo-1.0: one, two."
        run "path:$PWD/flake#installed-library" --yes
        stopped "libfoo does not say which program it starts"
        run "path:$PWD/flake#two" --yes
        stopped "more than one app failed: acme, rival."
        has "Failed: rival-src"
        run "path:$PWD/flake#twice" --yes
        stopped "acme is also needed by unit-acme.service"
        run "path:$PWD/flake#service" --yes
        stopped "web-server is not part of an installed app, it is needed by unit-web.service"
        run "path:$PWD/flake#refused" --yes
        stopped "marked as insecure"
        has "change the configuration"
        run "path:$PWD/flake#mistake" --yes
        stopped "a mistake"
        has "The configuration itself has an error"
        run "path:$PWD/flake#nope" --yes
        stopped "no NixOS or Home Manager configuration 'nope'"
        for reference in '--expr#x' 'path:x#a"b' "#app" ".#..''${x}"; do
          run --yes -- "$reference"
          expect 2
        done

        diff -r flake flake-before || fail "changed a file"
        ! ls | grep -q result || fail "left a link"
        touch "$out"
      '';
}
