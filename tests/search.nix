# The app search: its own tests in ../search, and programs.deferredApps.search.enable
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    evalModule
    evalHomeModule
    mkCheck
    mkClosureCheck
    ;
  search = pkgs.callPackage ../search { };
  stub = import ./flatnix-stub.nix { inherit pkgs lib; };

  nixos =
    deferredApps:
    (evalModule {
      programs.deferredApps = {
        packages = [ pkgs.hello ];
      }
      // deferredApps;
    }).config;
  home =
    deferredApps:
    (import "${helpers.homeManagerSource}/modules" {
      inherit pkgs;
      configuration = {
        imports = [ ../modules/home-manager.nix ];
        home = {
          username = "testuser";
          homeDirectory = "/home/testuser";
          stateVersion = "25.11";
        };
        manual.manpages.enable = false;
        programs.man.enable = false;
        programs.deferredApps = {
          packages = [ pkgs.hello ];
        }
        // deferredApps;
      };
    }).config;

  packagesOf = config: config.environment.systemPackages or config.home.packages;
  # What enabling the module adds to the packages of a configuration
  added =
    eval: deferredApps:
    let
      before = map toString (
        packagesOf (eval {
          enable = false;
        })
      );
    in
    lib.filter (p: !lib.elem (toString p) before) (
      packagesOf (eval (deferredApps // { enable = true; }))
    );
  names = map lib.getName;
  linked = config: config.environment.pathsToLink;
  userFiles = config: lib.attrNames config.xdg.dataFile;

  # The only files of the search that a desktop or the bus looks for
  desktopFiles = [
    "share/applications/deferred-apps-search.desktop"
    "share/dbus-1/services/io.github.witteshadovv.DeferredApps.Search.service"
    "share/gnome-shell/search-providers/deferred-apps-search.ini"
    "share/krunner/dbusplugins/deferred-apps-search.desktop"
    "share/noctalia-plugin/deferred-apps-search/plugin.toml"
  ];
in
{
  search-unit-tests = search.tests.unit;
  search-installed = search.tests.installed;

  # Off is the default, and then the module installs exactly what it did before
  search-off-packages = mkCheck "search-off-packages" (
    lib.all
      (
        eval:
        names (added eval { }) == [
          "deferred-hello"
          "libnotify"
        ]
        &&
          names (added eval { cli.enable = true; }) == [
            "deferred-hello"
            "deferred-apps-cli"
            "libnotify"
          ]
      )
      [
        nixos
        home
      ]
    && !lib.any (lib.hasInfix "noctalia") (
      linked (nixos {
        enable = true;
      })
    )
    && !lib.any (path: lib.hasInfix "noctalia" path || lib.hasInfix "dbus" path) (
      userFiles (home {
        enable = true;
      })
    )
  );

  # Nothing of the search in the closure, also not through the command
  search-off-closure =
    mkClosureCheck "search-off-closure"
      (pkgs.symlinkJoin {
        name = "search-off";
        paths = lib.concatMap (eval: added eval { cli.enable = true; }) [
          nixos
          home
        ];
      })
      {
        requiredPatterns = [ "deferred-apps-cli" ];
        forbiddenPatterns = [
          "deferred-apps-search"
          "zenity"
          "jeepney"
          "gtk"
          "-python3-3"
        ];
      };

  # The profile of NixOS has the files, and a second copy of the command is left out
  search-on-nixos =
    let
      config = nixos {
        enable = true;
        cli.enable = true;
        search.enable = true;
      };
      packages = added nixos {
        cli.enable = true;
        search.enable = true;
      };
    in
    assert
      names packages == [
        "deferred-hello"
        "deferred-apps-search"
        "libnotify"
      ];
    pkgs.runCommand "check-search-on-nixos"
      {
        profile = pkgs.buildEnv {
          name = "profile";
          paths = packages;
          pathsToLink = linked config;
        };
      }
      ''
        for file in bin/deferred-apps ${toString desktopFiles}; do
          test -s "$profile/$file" || { echo "FAIL: $file is missing"; exit 1; }
        done
        touch "$out"
      '';

  # Home Manager also puts files where the bus and Noctalia find them in every session
  search-on-home-manager =
    let
      config = home {
        enable = true;
        search.enable = true;
      };
    in
    pkgs.runCommand "check-search-on-home-manager" { files = config.home-files; } ''
      for file in ${toString desktopFiles}; do
        test -s "${config.home.path}/$file" || { echo "FAIL: $file is missing"; exit 1; }
      done
      cd "$files/.local/share"
      grep -F 'Exec=/nix/store/' dbus-1/services/io.github.witteshadovv.DeferredApps.Search.service
      grep -F 'deferred-apps/search' noctalia/plugins/deferred-apps-search/plugin.toml
      test -s noctalia/plugins/deferred-apps-search/provider.luau
      touch "$out"
    '';

  # With flatnix the apps start through `flatnix run`, which has to be turned on
  search-flatnix =
    let
      evaluate =
        {
          target,
          module ? stub.module,
          enable ? true,
          search ? true,
          extra ? { },
        }:
        ((if target == "nixos" then evalModule else evalHomeModule) {
          imports = [
            (module target)
            extra
          ]
          ++ lib.optional (target != "nixos") {
            options = {
              warnings = lib.mkOption { type = lib.types.listOf lib.types.str; };
              assertions = lib.mkOption { type = lib.types.listOf lib.types.raw; };
            };
          };
          security.flatnix.enable = enable;
          programs.deferredApps = {
            enable = true;
            search.enable = search;
          };
        }).config;
      runs = args: (evaluate args).security.flatnix.imperativeRun.enable;
      command = args: (evaluate args).programs.deferredApps.flatnix.command;
      complaints =
        args:
        let
          config = evaluate args;
        in
        lib.filter (lib.hasInfix "search.enable") (
          config.warnings ++ map (a: a.message) (lib.filter (a: !a.assertion) config.assertions)
        );
      refused.security.flatnix.imperativeRun.enable = false;
      alone.home.packages = [ stub.command ];
      home = "home-manager";
    in
    mkCheck "search-flatnix" (
      lib.all
        (
          target:
          runs { inherit target; }
          && complaints { inherit target; } == [ ]
          && !runs {
            inherit target;
            search = false;
          }
          # The user has the last word, and then the command says what is missing
          && !runs {
            inherit target;
            extra = refused;
          }
          &&
            lib.length (complaints {
              inherit target;
              module = stub.oldModule;
            }) == 1
          &&
            complaints {
              inherit target;
              module = stub.oldModule;
              enable = false;
            } == [ ]
        )
        [
          "nixos"
          home
        ]
      && command { target = "nixos"; } == null
      && command { target = home; } == "/run/current-system/sw/bin/flatnix"
      &&
        command {
          target = home;
          extra = alone;
        } == lib.getExe stub.command
      &&
        command {
          target = home;
          extra = alone;
          enable = false;
        } == null
    );

  # Home Manager alone: the command knows the store path of flatnix, and has a Nix
  search-flatnix-home-manager =
    pkgs.runCommand "check-search-flatnix-home-manager"
      { search = pkgs.callPackage ../search { flatnix = lib.getExe stub.command; }; }
      ''
        file=$(readlink -f "$search/share/applications/deferred-apps-search.desktop")
        file=''${file%/share/*}/libexec/deferred-apps-search/sandbox.py
        grep -xF 'FLATNIX = "${lib.getExe stub.command}"' "$file"
        grep -xF 'NIX = "${pkgs.nix}/bin"' "$file"
        touch "$out"
      '';
}
