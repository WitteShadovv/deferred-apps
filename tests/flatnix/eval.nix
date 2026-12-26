# Recipe mode evaluated with the real flatnix and the real nixpkgs apps. Builds
# only recipes, never an app.
{
  pkgs,
  flatnix,
  deferred-apps,
}:

let
  inherit (pkgs) lib;

  # Stands in for Papirus (about 1 GB)
  noIcons = {
    enable = false;
    package = pkgs.runCommand "stub-icon-theme" { } "mkdir -p $out/share/icons/Papirus-Dark";
  };

  nixos =
    config:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      system = null;
      modules = [
        deferred-apps.nixosModules.default
        flatnix.nixosModules.default
        {
          nixpkgs.pkgs = pkgs;
          boot.isContainer = true;
          system.stateVersion = lib.trivial.release;
          security.flatnix.enable = true;
          programs.deferredApps = {
            enable = true;
            iconTheme = noIcons;
          };
        }
        config
      ];
    }).config;

  home =
    config:
    (flatnix.inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        deferred-apps.homeManagerModules.default
        flatnix.homeManagerModules.default
        {
          home = {
            username = "alice";
            homeDirectory = "/home/alice";
            stateVersion = lib.trivial.release;
          };
          security.flatnix.enable = true;
          programs.deferredApps = {
            enable = true;
            iconTheme = noIcons;
          };
        }
        config
      ];
    }).config;

  recipeOn.programs.deferredApps.flatnix.enable = true;
  packagesOf = c: c.environment.systemPackages or c.home.packages;
  find = c: name: lib.findFirst (p: lib.getName p == "deferred-${name}") null (packagesOf c);
  installs = c: name: (builtins.tryEval (builtins.seq (find c name).drvPath true)).success;
  mentionsUs = lib.hasInfix "deferred";

  check =
    name: ok:
    assert lib.assertMsg ok "check ${name} failed";
    pkgs.runCommand "check-${name}" { } "touch $out";

  # Neither an app nor a .drv in the closure of these launchers
  closureCheck =
    name: launchers: apps:
    pkgs.runCommand "check-${name}"
      {
        exportReferencesGraph = [
          "closure"
          (pkgs.writeText "launchers" (toString launchers))
        ];
        apps = map (p: builtins.unsafeDiscardStringContext "${p}") apps;
      }
      ''
        grep -q -- -flatnix-run- closure
        ! grep '[.]drv$' closure
        for app in $apps; do
          ! grep -F "$app" closure
        done
        touch $out
      '';

  # Different kinds of real apps: GTK, Electron (zypak), a wrapped browser,
  # several outputs
  apps = with pkgs; [
    gnome-calculator
    signal-desktop
    firefox
    mpv
    vlc
  ];
  appNames = [
    "gnome-calculator"
    "signal-desktop"
    "firefox"
    "mpv-with-scripts"
    "vlc"
  ];

  works =
    c:
    lib.all (n: (find c n) ? deferredFlatnixRecipe && !((find c n).flatnixWrapped or false)) appNames
    && lib.all (n: lib.elem "deferred-${n}" c.security.flatnix.exclude) appNames
    # Nor does flatnix complain about the excluded launchers
    && !(lib.any mentionsUs c.warnings)
    && !(lib.any (a: !a.assertion && mentionsUs a.message) c.assertions);

  withApps = {
    imports = [ recipeOn ];
    programs.deferredApps.packages = apps;
  };
  onNixos = nixos withApps;
  inHome = home withApps;
in
{
  nixos = check "nixos" (works onNixos);
  home-manager = check "home-manager" (works inHome);
  nixos-closure = closureCheck "nixos-closure" (map (find onNixos) appNames) apps;
  home-manager-closure = closureCheck "home-manager-closure" (map (find inHome) appNames) apps;

  # A setting that mentions the app and another package: only the app is left out
  keeps-dependencies =
    let
      c = nixos {
        imports = [ recipeOn ];
        programs.deferredApps.packages = [ pkgs.gnome-calculator ];
        security.flatnix.apps.gnome-calculator.environment.XDG_DATA_DIRS =
          "${pkgs.gnome-calculator}/share:${pkgs.hello}/share";
      };
      launcher = find c "gnome-calculator";
    in
    pkgs.runCommand "check-keeps-dependencies"
      {
        inherit (closureCheck "keeps-dependencies-closure" [ launcher ] [ pkgs.gnome-calculator ])
          exportReferencesGraph
          ;
        without = closureCheck "keeps-dependencies-closure" [ launcher ] [ pkgs.gnome-calculator ];
      }
      ''
        grep -qF ${builtins.unsafeDiscardStringContext "${pkgs.hello}"} closure
        touch $out
      '';

  # flatnix.ask changes these launchers only. Their closure stays free of the apps.
  ask =
    let
      c = nixos {
        imports = [ withApps ];
        programs.deferredApps.flatnix.ask = [
          "firefox"
          "vlc"
        ];
      };
      plain = builtins.unsafeDiscardStringContext;
      asks = name: (find c name).deferred.sandboxQuestion or false;
    in
    assert works c;
    assert
      lib.filter asks appNames == [
        "firefox"
        "vlc"
      ];
    assert (find c "signal-desktop").drvPath == (find onNixos "signal-desktop").drvPath;
    pkgs.runCommand "check-ask"
      {
        closure = closureCheck "ask-closure" (map (find c) appNames) apps;
      }
      ''
        cd ${find c "firefox"}
        for launcher in libexec/*; do
          grep -qxF "_deferred_PROGRAM=${plain "${pkgs.firefox}"}/bin/firefox" "$launcher"
          grep -qxF "_deferred_EXEC_WORDS=(=--name =firefox U)" "$launcher"
        done
        cd ${find c "vlc"}
        grep -qxF "_deferred_PROGRAM=${plain "${pkgs.vlc}"}/bin/vlc" libexec/deferred-vlc
        touch $out
      '';

  # An unfree app: its .drv file is part of the system, but not of the launcher
  keeps-recipe =
    let
      app = pkgs.gnome-calculator // {
        meta = pkgs.gnome-calculator.meta // {
          license = lib.licenses.unfree;
        };
      };
      config.programs.deferredApps = {
        packages = [ app ];
        flatnix.enable = true;
      };
      recipe = [ (builtins.unsafeDiscardOutputDependency app.drvPath) ];
      launcher = find (nixos config) "gnome-calculator";
    in
    assert launcher ? deferredFlatnixRecipe;
    assert (nixos config).system.extraDependencies == recipe;
    assert lib.elem (lib.head recipe) (home config).home.extraDependencies;
    closureCheck "keeps-recipe"
      [
        launcher
        (find (home config) "gnome-calculator")
      ]
      [ app ];

  refuses-fhs = check "refuses-fhs" (
    !installs (nixos {
      imports = [ recipeOn ];
      programs.deferredApps.packages = [
        (pkgs.buildFHSEnv {
          name = "fhsapp";
          runScript = "true";
        })
      ];
    }) "fhsapp"
  );
  refuses-propagated = check "refuses-propagated" (
    !installs (nixos {
      imports = [ recipeOn ];
      programs.deferredApps.packages = [
        (pkgs.gnome-calculator.overrideAttrs { propagatedUserEnvPkgs = [ pkgs.hello ]; })
      ];
    }) "gnome-calculator"
  );
  refuses-excluded = check "refuses-excluded" (
    !installs (nixos {
      imports = [ recipeOn ];
      security.flatnix.exclude = [ "gnome-calculator" ];
      programs.deferredApps.packages = [ pkgs.gnome-calculator ];
    }) "gnome-calculator"
  );

  # The app search turns on `flatnix run` and is not put in a sandbox itself
  search =
    let
      on.programs.deferredApps.search.enable = true;
      off.security.flatnix.imperativeRun.enable = false;
      package = c: lib.findFirst (p: lib.getName p == "deferred-apps-search") null (packagesOf c);
      system = nixos on;
      user = home {
        imports = [ on ];
        nix.registry.nixpkgs.to = {
          type = "path";
          path = "/nix/store/of-home-manager";
        };
      };
      refused = nixos {
        imports = [
          on
          off
        ];
      };
      command = c: c.programs.deferredApps.flatnix.command;
      userRefused = home {
        imports = [
          on
          off
        ];
      };
    in
    assert lib.all (c: package c != null && !((package c).flatnixWrapped or false)) [
      system
      user
      refused
      userRefused
    ];
    assert
      !lib.any mentionsUs (
        lib.concatMap (c: c.warnings) [
          system
          user
          refused
          userRefused
        ]
      );
    assert system.environment.etc ? "flatnix/wrap.nix";
    assert !(refused.environment.etc ? "flatnix/wrap.nix");
    pkgs.runCommand "check-search" { } ''
      # Home Manager alone: a command with flatnix's settings is part of the search
      run() { "$1" run --print-wrapper /nonexistent#app 2>&1 || true; }
      run ${command user} | grep -F 'No such file or directory'
      run ${command userRefused} | grep -F security.flatnix.imperativeRun.enable
      program=$(dirname $(readlink -f ${package user}/share/applications/*.desktop))/../../libexec/deferred-apps-search
      grep -F 'FLATNIX = "${command user}"' $program/sandbox.py
      grep -F "CONFIG = \"$(realpath $program)/config\"" $program/sandbox.py
      grep -F /nix/store/of-home-manager $program/config/nix/registry.json
      touch $out
    '';

  # Recipe mode off: the warning describes what flatnix really does
  guard = check "guard" (
    lib.all
      (
        eval:
        let
          c = eval {
            programs.deferredApps = {
              packages = [ pkgs.gnome-calculator ];
              cliPackages = [ pkgs.vlc ];
            };
          };
          warning = lib.findFirst (lib.hasPrefix "programs.deferredApps: flatnix") "" c.warnings;
          parts = lib.splitString "WITHOUT A SANDBOX" warning;
        in
        (find c "gnome-calculator").flatnixWrapped or false
        && lib.hasInfix "- gnome-calculator\n" (lib.head parts)
        && lib.hasInfix "- vlc\n" (lib.last parts)
        && !lib.hasInfix "- vlc\n" (lib.head parts)
      )
      [
        nixos
        home
      ]
  );
}
