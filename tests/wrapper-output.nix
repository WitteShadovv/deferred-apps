# Wrapper output tests
#
# Tests for the files of a wrapper besides the script: manifest, desktop entry,
# icon, commands, and for its meta and passthru.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    deferredAppsLib
    mkBuildCheck
    mkCheck
    mkClosureCheck
    testShouldFail
    ;
  inherit (deferredAppsLib) mkDeferredApp;

  # Compare the installed manifest with the expected fields
  mkManifestCheck =
    name: app: expected:
    mkBuildCheck name app ''
      ${lib.getExe pkgs.jq} -r 'to_entries[] | "\(.key)=\(.value | tojson)"' \
        "$drvPath/share/deferred-apps/apps.d/${expected.name}.json" | sort > actual
      # Not toJSON of the whole set: a set with an outPath becomes just that path
      sort ${
        pkgs.writeText "expected" (
          lib.concatLines (lib.mapAttrsToList (key: value: "${key}=${builtins.toJSON value}") expected)
        )
      } > expected
      diff -u expected actual || { echo "FAIL: wrong manifest"; exit 1; }
    '';

  plain = builtins.unsafeDiscardStringContext;

  # Compare a whole desktop entry, except for the paths of the wrapper
  mkDesktopCheck =
    name: app: id: expected:
    mkBuildCheck name app ''
      file="$drvPath/share/applications/${id}.desktop"
      ${lib.getExe' pkgs.desktop-file-utils "desktop-file-validate"} "$file"
      sed "s|$drvPath|OUT|" "$file" | sed '/^$/d' > actual
      sed '/^$/d' ${pkgs.writeText "expected.desktop" expected} > expected
      diff -u expected actual || { echo "FAIL: wrong desktop entry"; exit 1; }
    '';

  withDesktopItems =
    attrs:
    {
      type = "derivation";
      pname = "fancy-app";
      name = "fancy-app-1.0";
      outPath = "/fake/fancy-out";
      drvPath = "/fake/fancy.drv";
      meta = {
        mainProgram = "Fancy";
        description = "From meta";
        homepage = "https://example.org";
      };
    }
    // attrs;

  fancyPackage = withDesktopItems {
    desktopItems = [
      (pkgs.makeDesktopItem {
        name = "fancy-url-handler";
        desktopName = "Hidden";
        noDisplay = true;
      })
      (pkgs.makeDesktopItem {
        name = "org.example.Fancy";
        desktopName = "Fancy!";
        genericName = "Example";
        comment = "From the desktop entry";
        # In the real package this path is only known after the download
        exec = "/fake/fancy-out/bin/Fancy --name x %F";
        icon = "utilities-terminal";
        categories = [
          "Development"
          "IDE"
        ];
        mimeTypes = [
          "text/plain"
          "x-scheme-handler/fancy"
        ];
        keywords = [ "word" ];
        startupWMClass = "fancy-window";
        actions = {
          new-window = {
            name = "New Window";
            exec = "Fancy --new-window %U";
          };
          # Would start another program than the wrapper does
          repair = {
            name = "Repair";
            exec = "fancy-repair";
          };
        };
      })
    ];
  };

  iconFile = pkgs.runCommand "icon-package" { } ''
    mkdir -p "$out/share"
    printf '\211PNG' > "$out/share/logo.png"
  '';
in
{
  # ===========================================================================
  # MANIFEST
  # ===========================================================================

  output-manifest-package =
    mkManifestCheck "output-manifest-package"
      (mkDeferredApp {
        package = pkgs.hello;
        gcRoot = true;
      })
      {
        schema = 1;
        name = "hello";
        displayName = "Hello";
        mode = "package";
        outPath = plain pkgs.hello.outPath;
        drvPath = plain pkgs.hello.drvPath;
        flakeRef = null;
        attr = null;
        exe = "hello";
        desktopId = "hello.desktop";
        cliOnly = false;
        gcRoot = true;
        keepForHours = null;
        updates = "wait";
      };

  # Other names than the package has, and characters that JSON has to escape
  output-manifest-explicit =
    mkManifestCheck "output-manifest-explicit"
      (mkDeferredApp {
        package = pkgs.hello;
        pnameOverride = "hello-own";
        desktopName = ''My "Hello" \\'';
        desktopId = "org.example.Hello";
        exe = "Hello";
      })
      {
        schema = 1;
        name = "hello-own";
        displayName = ''My "Hello" \\'';
        mode = "package";
        outPath = plain pkgs.hello.outPath;
        drvPath = plain pkgs.hello.drvPath;
        flakeRef = null;
        attr = null;
        exe = "Hello";
        desktopId = "org.example.Hello.desktop";
        cliOnly = false;
        gcRoot = false;
        keepForHours = null;
        updates = "wait";
      };

  output-manifest-pname =
    mkManifestCheck "output-manifest-pname"
      (mkDeferredApp {
        pname = "python313Packages.numpy";
        cliOnly = true;
        flakeRef = "github:example/repo";
      })
      {
        schema = 1;
        name = "python313Packages.numpy";
        displayName = "Python313Packages.numpy";
        mode = "pname";
        outPath = null;
        drvPath = null;
        flakeRef = "github:example/repo";
        attr = "python313Packages.numpy";
        exe = pkgs.python313Packages.numpy.meta.mainProgram or "numpy";
        desktopId = null;
        cliOnly = true;
        gcRoot = false;
        keepForHours = null;
        updates = "wait";
      };

  # ===========================================================================
  # META AND PASSTHRU
  # ===========================================================================

  output-meta =
    let
      app = mkDeferredApp { package = fancyPackage; };
      noCommand = mkDeferredApp {
        pname = "hello";
        createTerminalCommand = false;
      };
    in
    mkCheck "output-meta" (
      app.meta.description == "From meta"
      && app.meta.homepage == "https://example.org"
      && app.meta.mainProgram == "fancy"
      # A higher number is a lower priority
      && app.meta.priority > lib.meta.defaultPriority
      && !(noCommand.meta ? mainProgram)
    );

  output-passthru =
    let
      inherit (mkDeferredApp { package = pkgs.hello; }) deferred;
    in
    mkCheck "output-passthru" (
      deferred.schema == 1
      && deferred.exe == "hello"
      && !builtins.hasContext deferred.outPath
      && !builtins.hasContext deferred.drvPath
      && deferred.package.outPath == pkgs.hello.outPath
      && (mkDeferredApp { pname = "hello"; }).deferred.package == null
    );

  # ===========================================================================
  # DESKTOP ENTRY
  # ===========================================================================

  # The entry of the package is known without the package itself: its paths do
  # not even exist here
  output-desktop-from-package =
    mkDesktopCheck "output-desktop-from-package" (mkDeferredApp { package = fancyPackage; }) "fancy-app"
      ''
        [Desktop Entry]
        Actions=new-window
        Categories=Development;IDE
        Comment=From the desktop entry
        Exec=OUT/libexec/deferred-fancy-app --name x %F
        GenericName=Example
        Icon=OUT/share/icons/fancy-app.svg
        Keywords=word
        MimeType=text/plain;x-scheme-handler/fancy
        Name=Fancy!
        StartupNotify=true
        StartupWMClass=fancy-window
        Terminal=false
        Type=Application
        Version=1.5
        [Desktop Action new-window]
        Exec=OUT/libexec/deferred-fancy-app --new-window %U
        Name=New Window
      '';

  # Explicit values win, and any text gives a valid entry
  output-desktop-explicit =
    mkDesktopCheck "output-desktop-explicit"
      (mkDeferredApp {
        package = fancyPackage;
        desktopId = "org.example.Other.desktop";
        desktopName = "Own\nName";
        description = "line1\nExec=evil\r\n\tline2 C:\\new ";
        icon = "/opt/icon.png";
        categories = [ "Game" ];
        mimeTypes = [ ];
        keywords = [
          "one"
          "two"
        ];
        startupWMClass = "Own";
        actions.play = {
          name = "Play";
          args = [
            "--file"
            "a b$"
            "%U"
          ];
        };
      })
      "org.example.Other"
      ''
        [Desktop Entry]
        Actions=play
        Categories=Game
        Comment=line1 Exec=evil  line2 C:\\new
        Exec=OUT/libexec/deferred-fancy-app --name x %F
        GenericName=Example
        Icon=/opt/icon.png
        Keywords=one;two
        Name=Own Name
        StartupNotify=true
        StartupWMClass=Own
        Terminal=false
        Type=Application
        Version=1.5
        [Desktop Action play]
        Exec=OUT/libexec/deferred-fancy-app --file "a b\\$" %U
        Name=Play
      '';

  # Packages with entries for several programs, such as weasis
  output-desktop-several =
    let
      item =
        name: exec:
        pkgs.makeDesktopItem {
          inherit name exec;
          desktopName = name;
          comment = "About ${name}";
        };
      entryOf =
        desktopItems:
        (mkDeferredApp { package = withDesktopItems { inherit desktopItems; }; }).desktopItem.text;
      converter = item "Converter" "converter %f";
      server = item "Server" "server";
      main = item "Main" "Fancy %F";
      matching = entryOf [
        converter
        main
        server
      ];
      ambiguous = entryOf [
        converter
        server
      ];
    in
    mkCheck "output-desktop-several" (
      # The entry of the program that the wrapper starts
      lib.hasInfix "\nName=Main\n" matching
      && lib.hasInfix "\nComment=About Main\n" matching
      && lib.hasInfix "deferred-fancy-app %F\n" matching
      # No guess if none of them starts it
      && lib.hasInfix "\nName=Fancy App\n" ambiguous
      && lib.hasInfix "\nComment=From meta\n" ambiguous
      # A single entry is about the app, even if it starts it another way
      && lib.hasInfix "\nName=Server\n" (entryOf [ server ])
    );

  # Without data from the package
  output-desktop-generated =
    mkDesktopCheck "output-desktop-generated"
      (mkDeferredApp {
        package = withDesktopItems {
          # Broken or unusual values must not break the evaluation
          desktopItem = throw "no desktop item";
          desktopItems = [ "/some/file.desktop" ];
        };
      })
      "fancy-app"
      ''
        [Desktop Entry]
        Categories=Utility
        Comment=From meta
        Exec=OUT/libexec/deferred-fancy-app %U
        Icon=fancy-app
        Name=Fancy App
        StartupNotify=true
        StartupWMClass=Fancy
        Terminal=false
        Type=Application
        Version=1.5
      '';

  # Two versions of an app have to be distinguishable in the launcher
  output-desktop-renamed =
    mkBuildCheck "output-desktop-renamed"
      (mkDeferredApp {
        package = fancyPackage;
        pnameOverride = "fancy-unstable";
      })
      ''
        grep -qx 'Name=Fancy Unstable' "$drvPath/share/applications/fancy-unstable.desktop" || \
          { echo "FAIL: renamed app should have its own name"; exit 1; }
      '';

  # A real package, by name
  output-desktop-firefox =
    mkBuildCheck "output-desktop-firefox" (mkDeferredApp { pname = "firefox"; })
      ''
        file="$drvPath/share/applications/firefox.desktop"
        grep -q '^MimeType=.*text/html' "$file" || { echo "FAIL: no file types"; exit 1; }
        grep -qx "Exec=$drvPath/libexec/deferred-firefox --private-window %U" "$file" || \
          { echo "FAIL: no private window action"; exit 1; }
      '';

  # Its entry is a file in the package, so it comes from lib/desktop-entries.json
  output-desktop-known =
    let
      textOf = args: (mkDeferredApp args).desktopItem.text;
      known = textOf { package = pkgs.htop; };
      has = text: line: lib.hasInfix "\n${line}\n" text;
    in
    mkCheck "output-desktop-known" (
      has known "Name=Htop"
      && has known "GenericName=Process Viewer"
      && has known "Terminal=true"
      && has (textOf { pname = "htop"; }) "GenericName=Process Viewer"
      # Its file types are in an entry that menus do not show, see tests/open-with.nix
      && !lib.hasInfix "MimeType" (textOf {
        package = pkgs.loupe;
      })
      && lib.hasInfix "image/png" (mkDeferredApp { package = pkgs.loupe; }).filesItem.text
      # Its own entry says keepassxc, which is only right on X11
      && has (textOf { package = pkgs.keepassxc; }) "StartupWMClass=org.keepassxc.KeePassXC"
      # Another package has the pname netgen, and the list only knows that one
      && has (textOf { package = pkgs.netgen; }) "Name=Netgen Mesh Generator"
      && !lib.hasInfix "Mesh" (textOf {
        package = pkgs.netgen-vlsi;
      })
      && has (textOf { package = pkgs.kdePackages.ark; }) "GenericName=Archiving Tool"
      # Two packages of one app, with a program and an entry each
      && has (textOf { package = pkgs.transmission_4-gtk; }) "Name=Transmission"
      && has (textOf { package = pkgs.transmission_4-qt; }) "Name=Transmission (Qt)"
      # The entry of the package only opens the web page of one that runs
      && !lib.hasInfix " browser" (textOf {
        package = pkgs.syncthing;
      })
      # What the user has set wins
      && has (textOf {
        package = pkgs.htop;
        desktopName = "Mine";
      }) "Name=Mine"
      # The same name in another flake, or another program, is another app
      && !has (textOf {
        pname = "htop";
        exe = "htop";
        flakeRef = "github:someone/else";
      }) "GenericName=Process Viewer"
      && !has (textOf {
        package = pkgs.htop;
        exe = "other";
      }) "GenericName=Process Viewer"
      # The entry in nixpkgs is newer than the list
      && has (textOf {
        package = fancyPackage // {
          pname = "htop";
        };
      }) "Name=Fancy!"
    );

  # The program of an entry decides what a launcher takes from it
  output-desktop-known-program =
    let
      # Packages that are only a name and a program
      app =
        pname: mainProgram:
        mkDeferredApp {
          package = pkgs.hello // {
            inherit pname;
            meta = pkgs.hello.meta // {
              inherit mainProgram;
            };
          };
        };
      has = launcher: line: lib.hasInfix "\n${line}\n" launcher.desktopItem.text;
      hasKey = launcher: key: lib.hasInfix "\n${key}=" launcher.desktopItem.text;
      gimp = app "gimp" "gimp";
      djview = app "djview" "djview";
      handbrake = app "handbrake" "HandBrakeCLI";
      testdisk = app "testdisk" "testdisk";
      rage = app "rage" "rage";
      libreoffice = app "libreoffice" "libreoffice";
    in
    mkCheck "output-desktop-known-program" (
      # The entry starts gimp-3.2
      has gimp "Name=GNU Image Manipulation Program"
      && lib.hasInfix "image/png" gimp.filesItem.text
      # djview4 %f: a file name, not a URL
      && lib.hasInfix "/deferred-djview %f\n" djview.filesItem.text
      # The entry starts ghb. HandBrakeCLI cannot open a video in a window.
      && has handbrake "Name=HandBrake"
      && hasKey handbrake "Categories"
      && !(handbrake ? filesItem)
      # The only entry is for QPhotoRec
      && has testdisk "Name=Testdisk"
      # In nixpkgs, enlightenment.rage is a video player and rage encrypts files
      && !(rage ? filesItem)
      && !has rage "Comment=Video player"
      # From the entry of Calc. The launcher starts the program for all of them.
      && lib.hasInfix "application/vnd.oasis.opendocument.spreadsheet" libreoffice.filesItem.text
      && lib.hasInfix "/deferred-libreoffice %U\n" libreoffice.filesItem.text
    );

  output-desktop-id-invalid = testShouldFail "output-desktop-id-invalid" (mkDeferredApp {
    pname = "hello";
    desktopId = "../evil";
  });

  # Values that would give an invalid entry fail at evaluation
  output-desktop-values-invalid =
    let
      evaluates = args: (builtins.tryEval (mkDeferredApp ({ pname = "hello"; } // args)).drvPath).success;
      action = arg: {
        actions.play = {
          name = "Play";
          args = [ arg ];
        };
      };
    in
    mkCheck "output-desktop-values-invalid" (
      !evaluates { keywords = [ "a;b" ]; }
      && !evaluates { mimeTypes = [ "text/plain;text/html" ]; }
      && !evaluates { categories = [ "Game;Utility" ]; }
      && !evaluates (action "a%b")
      && !evaluates (action "100%")
      && evaluates (action "100%%")
      && evaluates (action "--url=%u")
    );

  # Data of the package must not pull in the package
  output-desktop-closure =
    mkClosureCheck "output-desktop-closure" (mkDeferredApp { package = pkgs.firefox; })
      {
        maxPaths = 1;
      };

  # ===========================================================================
  # ICONS
  # ===========================================================================

  # An icon file from a package, without the rest of that package
  output-icon-store-path =
    let
      app = mkDeferredApp {
        pname = "hello";
        icon = "${iconFile}/share/logo.png";
      };
    in
    mkBuildCheck "output-icon-store-path" app ''
      grep -qx "Icon=$drvPath/share/icons/hello.png" "$drvPath/share/applications/hello.desktop" || \
        { echo "FAIL: icon not copied"; exit 1; }
      test -f "$drvPath/share/icons/hello.png" || { echo "FAIL: icon missing"; exit 1; }
    '';

  output-icon-store-path-closure =
    mkClosureCheck "output-icon-store-path-closure"
      (mkDeferredApp {
        pname = "hello";
        icon = "${iconFile}/share/logo.png";
      })
      {
        maxPaths = 1;
      };

  # Icons come from the source of the icon theme, because the package needs a lot
  # of other packages. That must not make a difference. If this fails after an
  # update of nixpkgs, see iconThemePath in package.nix.
  output-icon-source =
    let
      theme = pkgs.papirus-icon-theme;
      pathOf =
        iconThemePackage: (import ../package.nix { inherit pkgs lib iconThemePackage; }).iconThemePath;
      isBuilt = package: pathOf package == "${package}/share/icons/Papirus-Dark";
    in
    assert pathOf theme == "${theme.src}/Papirus-Dark";
    # Changed packages have other files than the source
    assert isBuilt (theme.override { color = "red"; });
    assert isBuilt (theme.overrideAttrs { postPatch = "true"; });
    assert isBuilt (theme.overrideAttrs { patches = [ "some.patch" ]; });
    # This source has to be unpacked first
    assert isBuilt (theme.overrideAttrs { src = pkgs.runCommand "papirus.tar.gz" { } ""; });
    # Not a package, but the path of one
    assert isBuilt "${theme}";
    pkgs.runCommand "check-output-icon-source" { } ''
      for theme in ${theme}/share/icons/Papirus*; do
        diff -r --no-dereference --exclude=icon-theme.cache \
          "$theme" ${theme.src}/"$(basename "$theme")"
      done
      touch $out
    '';

  # The desktop looks the icon up, nothing of a theme is needed
  output-icon-unresolved =
    let
      unresolved = import ../package.nix {
        inherit pkgs lib;
        iconThemePackage = throw "the icon theme is not needed";
        resolveIcons = false;
      };
      withFile = unresolved.mkDeferredApp {
        pname = "hello";
        icon = "${iconFile}/share/logo.png";
      };
    in
    mkBuildCheck "output-icon-unresolved" (unresolved.mkDeferredApp { package = fancyPackage; }) ''
      grep -qx "Icon=utilities-terminal" "$drvPath/share/applications/fancy-app.desktop" || \
        { echo "FAIL: icon is not a name"; exit 1; }
      test -f ${withFile}/share/icons/hello.png || { echo "FAIL: icon file not used"; exit 1; }
    '';

  # ===========================================================================
  # COMMANDS
  # ===========================================================================

  output-command-spelling =
    mkBuildCheck "output-command-spelling" (mkDeferredApp { package = fancyPackage; })
      ''
        for command in fancy Fancy; do
          test "$(readlink "$drvPath/bin/$command")" = "$drvPath/libexec/deferred-fancy-app" || \
            { echo "FAIL: command $command missing"; exit 1; }
        done
      '';

  # A command is a file name. Without a command, exe may be a path.
  output-command-path =
    let
      app =
        createTerminalCommand:
        mkDeferredApp {
          pname = "hello";
          exe = "../libexec/hello";
          inherit createTerminalCommand;
        };
    in
    mkCheck "output-command-path" (
      !(builtins.tryEval (app true).drvPath).success && (builtins.tryEval (app false).drvPath).success
    );
}
