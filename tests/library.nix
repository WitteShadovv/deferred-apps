# Library function tests
#
# Tests for mkDeferredApp with an app by name, and for the scripts that update the
# lists in ../lib.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) deferredAppsLib mkCheck mkLauncherCheck;
in
{
  # ===========================================================================
  # LAUNCHERS
  # ===========================================================================

  lib-basic = mkLauncherCheck "lib-basic" [
    {
      args.pname = "hello";
      commands = [ "hello" ];
      script = [
        ''PNAME="hello"''
        ''EXE="hello"''
        ''FLAKE_REF="nixpkgs"''
        ''GC_ROOT="0"''
        ''NEEDS_IMPURE="0"''
      ];
      entry = [
        "Name=Hello"
        "Comment=${pkgs.hello.meta.description}"
        "Exec=OUT/libexec/deferred-hello %U"
        # A registered main category, "Application" is none
        "Categories=Utility"
        "StartupNotify=true"
        "StartupWMClass=hello"
        "Terminal=false"
      ];
    }
  ];

  lib-options = mkLauncherCheck "lib-options" [
    {
      args = {
        pname = "hello";
        exe = "MyApp";
        desktopName = "My Hello App";
        description = "My custom description";
        categories = [
          "Development"
          "IDE"
        ];
        icon = "/nix/store/fake-path/icon.png";
        flakeRef = "github:NixOS/nixpkgs/nixos-25.11";
        gcRoot = true;
        # hello is free, so this changes nothing
        allowUnfree = true;
      };
      commands = [
        "MyApp"
        "myapp"
      ];
      script = [
        ''EXE="MyApp"''
        ''FLAKE_REF="github:NixOS/nixpkgs/nixos-25.11"''
        ''GC_ROOT="1"''
        ''NEEDS_IMPURE="0"''
      ];
      entry = [
        "Name=My Hello App"
        "Comment=My custom description"
        "Categories=Development;IDE"
        "Icon=/nix/store/fake-path/icon.png"
        "StartupWMClass=MyApp"
      ];
    }
    {
      args = {
        pname = "hello";
        createTerminalCommand = false;
      };
      commands = [ ];
    }
  ];

  lib-mainProgram = mkLauncherCheck "lib-mainProgram" [
    {
      args.pname = "obs-studio";
      commands = [ "obs" ];
      script = [ ''EXE="obs"'' ];
    }
    # Has no meta.mainProgram
    {
      args.pname = "coreutils";
      commands = [ "coreutils" ];
      script = [ ''EXE="coreutils"'' ];
    }
  ];

  lib-icons = mkLauncherCheck "lib-icons" [
    {
      args.pname = "firefox";
      commands = [ "firefox" ];
      entry = [ "Icon=OUT/share/icons/firefox.svg" ];
    }
    {
      args = {
        pname = "hello";
        icon = "utilities-terminal";
      };
      commands = [ "hello" ];
      entry = [ "Icon=OUT/share/icons/hello.svg" ];
    }
    # Only the program has an icon in the theme
    {
      args = {
        pname = "hello";
        exe = "firefox";
      };
      commands = [ "firefox" ];
      entry = [ "Icon=OUT/share/icons/hello.svg" ];
    }
    {
      args = {
        pname = "firefox";
        icon = "nonexistent-icon-name-12345";
      };
      commands = [ "firefox" ];
      entry = [ "Icon=OUT/share/icons/firefox.svg" ];
    }
    # A file next to the configuration
    {
      args = {
        pname = "hello";
        icon = ../docs/images/icon.svg;
      };
      commands = [ "hello" ];
      entry = [ "Icon=OUT/share/icons/hello.svg" ];
    }
    # Not in the theme, so the desktop has to find it
    {
      args = {
        pname = "hello";
        icon = "nonexistent-icon-name-12345";
      };
      commands = [ "hello" ];
      entry = [ "Icon=nonexistent-icon-name-12345" ];
    }
  ];

  # ===========================================================================
  # DESKTOP FILE FIELDS VERIFICATION
  # ===========================================================================

  # Test: StartupWMClass is the ID of the app if it is known, else the program
  lib-desktop-startupWMClass =
    let
      launcher = args: "${deferredAppsLib.mkDeferredApp args}/share/applications";
    in
    pkgs.runCommand "check-lib-desktop-startupWMClass" { } ''
      expect() {
        grep -qxF "StartupWMClass=$2" "$1" || { echo "FAIL: not $2:"; cat "$1"; exit 1; }
      }
      expect ${launcher { pname = "obs-studio"; }}/obs-studio.desktop com.obsproject.Studio
      expect ${launcher { package = pkgs.obs-studio; }}/obs-studio.desktop com.obsproject.Studio
      # Its pname is only kate
      expect ${launcher { package = pkgs.kdePackages.kate; }}/kate.desktop org.kde.kate
      expect ${launcher { pname = "kdePackages.kate"; }}/kdePackages.kate.desktop org.kde.kate
      # `ark` and `solanum` are other packages, and the pname of these
      expect ${launcher { package = pkgs.kdePackages.ark; }}/ark.desktop org.kde.ark
      expect ${launcher { pname = "kdePackages.ark"; }}/kdePackages.ark.desktop org.kde.ark
      expect ${launcher { package = pkgs.gnome-solanum; }}/solanum.desktop org.gnome.Solanum
      # The usual program, but written down
      expect ${
        launcher {
          package = pkgs.obs-studio;
          exe = "obs";
        }
      }/obs-studio.desktop com.obsproject.Studio
      # Another program of the package is another app
      expect ${
        launcher {
          package = pkgs.obs-studio;
          exe = "obs-ffmpeg-mux";
        }
      }/obs-studio.desktop obs-ffmpeg-mux
      # The same name in another flake can be anything
      expect ${
        launcher {
          pname = "obs-studio";
          exe = "obs";
          flakeRef = "github:someone/else";
        }
      }/obs-studio.desktop obs
      expect ${
        launcher {
          package = pkgs.obs-studio;
          startupWMClass = "mine";
        }
      }/obs-studio.desktop mine
      expect ${launcher { pname = "hello"; }}/hello.desktop hello
      touch "$out"
    '';

  # Test: the script that writes lib/app-ids.json
  lib-app-ids-script =
    pkgs.runCommand "check-lib-app-ids-script" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        python3 - ${../scripts/update-app-ids.py} ${../lib/app-ids.json} <<'EOF'
        import importlib.util
        import json
        import sys

        spec = importlib.util.spec_from_file_location("script", sys.argv[1])
        script = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(script)

        def line(attr, name, entry):
            path = f"/nix/store/{'0' * 32}-{name}/share/applications/{entry}.desktop"
            return f"{attr}.out   1,234 r {path}"

        listing = "\n".join([
            line("calc", "calc-1.0", "org.example.Calc"),
            # A program name is no ID
            line("plain", "plain-1.0", "plain"),
            # Several entries: only the one of the app
            line("viewer", "viewer-2", "org.example.Viewer"),
            line("viewer", "viewer-2", "org.example.Viewer.Settings"),
            # Not clear
            line("suite", "suite-2", "org.example.Writer"),
            line("suite", "suite-2", "org.example.Sheets"),
            # Launchers only know the last part
            line("kdePackages.edit", "edit-26.8", "org.kde.edit"),
            line("game-unwrapped", "game-unwrapped-3", "org.example.Game"),
            line("some-attr", "Real-Name-3", "org.example.Named"),
            # One name, two apps
            line("setA.same", "same-1", "org.a.Same"),
            line("setB.same", "same-1", "org.b.Same"),
            # Nothing that could break a desktop entry
            line("evil", "evil-1", "org.example.Evil=x;y"),
            line("spaces", "spaces-1", "org.example.With Space"),
            f"({line('dependency', 'dependency-1', 'org.example.Dependency')})",
        ])
        expected = {
            "calc": "org.example.Calc",
            "viewer": "org.example.Viewer",
            "edit": "org.kde.edit",
            "game-unwrapped": "org.example.Game",
            "game": "org.example.Game",
            "some-attr": "org.example.Named",
            "Real-Name": "org.example.Named",
        }
        found = script.app_ids(listing)
        assert found == expected, found
        assert list(found) == sorted(found)
        # `edit` is another app in nixpkgs
        found = script.app_ids(listing, {"edit", "calc"})
        assert "edit" not in found and "calc" in found, found
        assert found["kdePackages.edit"] == "org.kde.edit", found

        ids = json.load(open(sys.argv[2]))
        assert len(ids) >= script.MINIMUM
        bad = {n: i for n, i in ids.items() if not script.APP_ID.fullmatch(i)}
        assert not bad, bad
        EOF
        touch "$out"
      '';

  # Test: the script that writes lib/shared-names.json
  lib-shared-names-script =
    pkgs.runCommand "check-lib-shared-names-script" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        python3 -B - ${../scripts/update-shared-names.py} ${../lib/shared-names.json} <<'EOF'
        import importlib.util
        import json
        import sys

        spec = importlib.util.spec_from_file_location("script", sys.argv[1])
        script = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(script)

        def package(pname, homepage="", description=""):
            return {"pname": pname, "homepage": homepage, "description": description}

        packages = {
            # Two apps with one pname, the list has the first
            "mesh": package("mesh", "https://mesh.example", "3D"),
            "mesh-circuits": package("mesh", "https://circuits.example", "Circuits"),
            # Only under its attribute
            "set.archiver": package("archiver", "https://archiver.example"),
            # Two versions of one app
            "editor": package("editor", "https://editor.example"),
            "editor-beta": package("editor", "https://editor.example"),
            # Two programs of one app, with an entry each
            "viewer": package("viewer", "https://viewer.example"),
            "viewer-qt": package("viewer", "https://viewer.example"),
            # The list has an app of KDE only by its last name
            "kdePackages.otp": package("otp", "https://otp.example"),
            "ic-otp": package("otp", "https://ic.example"),
            # Not in the lists
            "tool": package("tool"),
            "tool-2": package("tool"),
        }
        lists = [{"mesh": 1, "editor": 1, "otp": 1}, {"set.archiver": 1, "viewer": 1, "viewer-qt": 2}]
        found = script.shared_names(packages, lists)
        assert found == {
            "archiver": ["set.archiver"],
            "mesh": ["mesh"],
            "otp": ["kdePackages.otp"],
            "viewer": ["viewer", "viewer-qt"],
        }, found

        names = json.load(open(sys.argv[2]))
        assert names["netgen"] == ["netgen"] and names["ark"] == ["kdePackages.ark"]
        EOF
        touch "$out"
      '';

  # Test: the script that writes lib/desktop-entries.json
  lib-desktop-entries-script =
    pkgs.runCommand "check-lib-desktop-entries-script"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.desktop-file-utils
        ];
      }
      ''
        python3 -B ${./desktop-entries-test.py} ${../scripts/update-desktop-entries.py} \
          ${../lib/desktop-entries.json}
        touch "$out"
      '';

  # ===========================================================================
  # FLAKE REF PARAMETER
  # ===========================================================================

  # Test: Another flake can have an app whose name is a set of packages in nixpkgs
  lib-flakeRef-name-of-a-set =
    let
      evaluates =
        args:
        (builtins.tryEval (deferredAppsLib.mkDeferredApp ({ pname = "jetbrains"; } // args)).drvPath)
        .success;
    in
    mkCheck "lib-flakeRef-name-of-a-set" (
      evaluates { flakeRef = "github:example/tools"; } && !evaluates { } && !evaluates { exe = "idea"; }
    );

  # Test: Another flake can have an app whose name nixpkgs has removed. By default the
  # message of nixpkgs still stops the rebuild.
  lib-flakeRef-removed-name =
    let
      evaluates =
        args:
        (builtins.tryEval
          (libWithRemovedApp.mkDeferredApp (
            {
              pname = "removed-app";
              exe = "app";
            }
            // args
          )).drvPath
        ).success;
      libWithRemovedApp = import ../package.nix {
        inherit lib;
        pkgs = pkgs // {
          removed-app = throw "'removed-app' has been removed";
        };
      };
    in
    mkCheck "lib-flakeRef-removed-name" (
      evaluates { flakeRef = "github:example/tools"; } && !evaluates { }
    );

  # ===========================================================================
  # ALLOW UNFREE PARAMETER
  # ===========================================================================

  # Test: an unfree app by name needs the option, and its launcher tells Nix about it
  lib-allowUnfree-unfree =
    let
      app = args: deferredAppsLib.mkDeferredApp ({ pname = "unrar"; } // args);
      allowed = app { allowUnfree = true; };
    in
    mkCheck "lib-allowUnfree-unfree" (
      !(builtins.tryEval (app { }).drvPath).success
      && lib.hasInfix "\n_deferred_NEEDS_IMPURE=\"1\"\n" allowed.wrapperScript.text
    );
}
