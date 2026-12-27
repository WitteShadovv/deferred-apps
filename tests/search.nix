# The app search: its own tests in ../search, and programs.deferredApps.search.enable
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    evalModule
    evalHomeModuleWith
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

  # The command hands `run` over with the language of the user, not with that of its Python
  search-command-environment =
    let
      cli = pkgs.callPackage ../cli {
        search = pkgs.runCommand "show-language" { } ''
          file="$out/libexec/deferred-apps-search/main.py"
          mkdir -p "$(dirname "$file")"
          printf '#!%s\necho "$*, ''${LC_CTYPE-none}"\n' "$SHELL" > "$file"
          chmod +x "$file"
        '';
      };
    in
    pkgs.runCommand "check-search-command-environment" { } ''
      expect() {
        [ "$2" = "$1" ] || { echo "FAIL: $2 instead of $1"; exit 1; }
      }
      unset LANG LC_ALL LC_CTYPE
      expect "run vlc, none" "$(${cli}/bin/deferred-apps run vlc)"
      expect "run vlc, none" "$(LANG=xx_XX.UTF-8 ${cli}/bin/deferred-apps run vlc)"
      expect "run vlc, xx_XX.UTF-8" "$(LC_CTYPE=xx_XX.UTF-8 ${cli}/bin/deferred-apps run vlc)"
      expect "run vlc, C.UTF-8" "$(LC_CTYPE=C.UTF-8 ${cli}/bin/deferred-apps run vlc)"
      touch "$out"
    '';

  # The script that writes the Flathub IDs into ../search/index.json, with a stand-in for
  # the list of apps that comes from flatnix
  search-ids-script =
    pkgs.runCommand "check-search-ids-script" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        python3 -B - ${../scripts/update-search-ids.py} <<'EOF'
        import importlib.util
        import sys

        spec = importlib.util.spec_from_file_location("script", sys.argv[1])
        script = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(script)

        FLATHUB = {
            "network.loki.Session": ("Session Desktop", "https://getsession.org"),
            "org.example.Session": ("Session", "https://example.org"),
            "org.gimp.GIMP": ("GNU Image Manipulation Program", "https://gimp.org"),
        }

        class Database:
            index = {"apps": {i: {"name": name} for i, (name, _) in FLATHUB.items()}}
            has = staticmethod(FLATHUB.__contains__)
            entry = staticmethod(lambda app_id: {})
            lookup = staticmethod(lambda i, kind: i if i in FLATHUB else None)
            heuristic = staticmethod(lambda names, homepage: [])
            homepage_matches = staticmethod(lambda i, url: FLATHUB[i][1] == url)

            @staticmethod
            def names_match(app_id, names):
                return app_id.rpartition(".")[2].lower() in names

        def choose(name, pname, homepage, desktop_ids=(), known=None):
            app = dict(name=name, pname=pname, homepage=homepage, desktop_ids=desktop_ids)
            app |= dict(version="1", programs=[pname], metainfo=[])
            found = script.candidates(Database, app) | ({known} - {None})
            return script.choose({i: script.signals(Database, i, app) for i in found}, known)

        # The word "desktop" does not make it another app
        session = ("Session", "session-desktop", "https://getsession.org")
        assert choose(*session) == "network.loki.Session"
        # A name alone is not enough, and neither is an ID in the files
        assert choose("Session", "other", "https://other.org") is None
        assert choose("X", "x", None, ["org.gimp.GIMP"]) is None
        assert choose("X", "gimp", "https://gimp.org", ["org.gimp.GIMP"]) == "org.gimp.GIMP"
        # What people have checked needs less, but not nothing
        assert choose("X", "gimp", None, known="org.gimp.GIMP") == "org.gimp.GIMP"
        assert choose("X", "x", None, known="org.gimp.GIMP") is None
        EOF
        touch "$out"
      '';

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
          "libadwaita"
          "pygobject"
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
          osConfig ? null,
        }:
        ((if target == "nixos" then evalModule else evalHomeModuleWith { inherit osConfig; }) {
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
      # Where the search remembers the wrappers
      directory =
        enable:
        lib.any (lib.hasInfix "/var/lib/deferred-apps-search")
          (evaluate {
            target = "nixos";
            inherit enable;
          }).systemd.tmpfiles.rules;
      # On nixos-selinux, confined logins need a rule to write there
      policy =
        args:
        (evaluate (
          {
            target = "nixos";
            extra =
              { lib, ... }:
              let
                mk = default: lib.mkOption { inherit default; };
              in
              {
                options.security.selinux = {
                  enable = mk (args.selinux or true);
                  policy.extraRules = mk "";
                  policy.extraFileContexts = mk "";
                };
              };
          }
          // removeAttrs args [ "selinux" ]
        )).security.selinux.policy;
      noPolicy = {
        extraRules = "";
        extraFileContexts = "";
      };
      refused.security.flatnix.imperativeRun.enable = false;
      # Home Manager inside NixOS uses the command of NixOS
      inside = enable: {
        target = home;
        osConfig.security.flatnix = { inherit enable; };
      };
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
      && directory true
      && !directory false
      && lib.hasInfix "type deferred_apps_search_var_lib_t;" (policy { }).extraRules
      && lib.hasInfix "/var/lib/deferred-apps-search(/.*)?" (policy { }).extraFileContexts
      # No rule without the directory
      && policy { selinux = false; } == noPolicy
      && policy { enable = false; } == noPolicy
      && policy { search = false; } == noPolicy
      && command { target = "nixos"; } == null
      && lib.hasSuffix "-deferred-apps-flatnix/bin/flatnix" (command {
        target = home;
      })
      &&
        command {
          target = home;
          enable = false;
        } == null
      && command (inside true) == "/run/current-system/sw/bin/flatnix"
      && complaints (inside true) == [ ]
      && lib.length (complaints (inside false)) == 1
    );

  # Home Manager alone: the command knows the store path of flatnix, and has a Nix
  search-flatnix-home-manager =
    let
      flatnix = lib.getExe pkgs.hello;
    in
    pkgs.runCommand "check-search-flatnix-home-manager"
      { search = pkgs.callPackage ../search { inherit flatnix; }; }
      ''
        file=$(readlink -f "$search/share/applications/deferred-apps-search.desktop")
        file=''${file%/share/*}/libexec/deferred-apps-search/sandbox.py
        grep -xF 'FLATNIX = "${flatnix}"' "$file"
        grep -xF 'NIX = "${pkgs.nix}/bin"' "$file"
        touch "$out"
      '';
}
