# The app search: find an app from nixpkgs, download it and start it
#
# The result has the "deferred-apps" command with the subcommands search, run and open,
# and the files for GNOME, KRunner and Noctalia.
#
# The window is made with GTK 4 and libadwaita. Their closure is large (about 900 MiB),
# but a desktop with one GNOME app has it already.
#
# Python is the full one: python3Minimal has no compiled standard library, and a
# search would take ten times as long.
#
# The D-Bus service for GNOME and KRunner uses jeepney, which is written in Python and
# needs no other library. It does not load GTK.
#
# Nix is not part of the closure. The command uses the Nix in PATH.
#
# On a computer with flatnix the apps start in its sandbox, see sandbox.py. There,
# `flatnix` is the path of flatnix's command and is only needed with Home Manager
# alone. Then a Nix comes with it, which nobody has to look up in the home directory.
# `flakeRegistry` is the flake registry of Home Manager, for the same reason.
{
  pkgs,
  lib,
  runCommand,
  runCommandLocal,
  callPackage,
  buildEnv,
  python3,
  gtk4,
  libadwaita,
  graphene,
  pango,
  harfbuzz,
  gdk-pixbuf,
  gobject-introspection-unwrapped,
  gsettings-desktop-schemas,
  adwaita-icon-theme,
  dconf,
  dejavu_fonts,
  makeFontsConf,
  xvfb,
  xdotool,
  dbus,
  glib,
  desktop-file-utils,
  shared-mime-info,
  gnome-shell,
  kdePackages,
  nix,
  flatnix ? null,
  flakeRegistry ? null,
}:

let
  icons = import ./icons.nix { inherit pkgs; };
  python = "${python3}/bin/python3";
  jeepney = "${python3.pkgs.jeepney}/${python3.sitePackages}";
  pygobject = "${python3.pkgs.pygobject3}/${python3.sitePackages}";
  # The same values as in service.py
  busName = "io.github.witteshadovv.DeferredApps.Search";
  busPath = "/io/github/witteshadovv/DeferredApps/Search";

  # Which apps open which files, from the menu entries that the launchers use as well
  fileTypes = runCommandLocal "deferred-apps-search-types" { } ''
    ${python} -I ${./file-types.py} ${./index.json} ${../lib/desktop-entries.json} \
      ${shared-mime-info}/share/mime ${./desktop/open-file.desktop} "$out"
  '';

  # What GTK looks for at run time. Only these files, because the packages with the
  # originals would add tools and settings that the window does not need.
  shared = runCommandLocal "deferred-apps-search-window" { nativeBuildInputs = [ glib ]; } ''
    mkdir -p "$out"/{typelibs,schemas,icons/hicolor/scalable/actions}
    for package in ${
      toString [
        gtk4
        libadwaita
        glib.out
        graphene
        pango.out
        harfbuzz
        gdk-pixbuf
        gobject-introspection-unwrapped
      ]
    }; do
      cp -n "$package"/lib/girepository-1.0/*.typelib "$out/typelibs"
    done

    cp ${glib.getSchemaPath gtk4}/*.gschema.xml \
      ${glib.getSchemaPath gsettings-desktop-schemas}/*.{gschema,enums}.xml "$out/schemas"
    glib-compile-schemas --strict "$out/schemas"
    rm "$out"/schemas/*.xml

    # The names of our own do not change their look with the theme of the user. The
    # others are used if the theme does not have them.
    actions="$out/icons/hicolor/scalable/actions"
    symbolic() {
      cp "$(find ${adwaita-icon-theme}/share/icons/Adwaita/symbolic -name "$1-symbolic.svg")" \
        "$actions/$2-symbolic.svg"
    }
    symbolic system-search deferred-apps-search
    symbolic dialog-warning deferred-apps-error
    symbolic package-x-generic deferred-apps-package
    for name in edit-clear go-previous system-search \
      window-close window-maximize window-minimize window-restore; do
      symbolic "$name" "$name"
    done
  '';

  window = runCommandLocal "window.py" { } ''
    cp ${./window.py} "$out"
    chmod u+w "$out"
    substituteInPlace "$out" \
      --replace-fail 'PYGOBJECT = ""' 'PYGOBJECT = "${pygobject}"' \
      --replace-fail 'SHARED = ""' 'SHARED = "${shared}"' \
      --replace-fail 'DCONF = ""' 'DCONF = "${lib.getLib dconf}/lib/gio/modules"'
  '';

  # The interfaces as GNOME Shell and KRunner define them. Only their sources, so that
  # the tests do not download a desktop.
  interfaces = runCommandLocal "deferred-apps-search-interfaces" { } ''
    mkdir "$out"
    tar --extract --to-stdout --wildcards --file ${gnome-shell.src} \
      '*/data/dbus-interfaces/org.gnome.ShellSearchProvider2.xml' >"$out/gnome.xml"
    tar --extract --to-stdout --wildcards --file ${kdePackages.krunner.src} \
      '*/src/data/org.kde.krunner1.xml' >"$out/krunner.xml"
  '';

  unit =
    runCommand "deferred-apps-search-unit-tests"
      {
        nativeBuildInputs = [
          dbus
          python3
          xdotool
          xvfb
        ];
        FONTCONFIG_FILE = makeFontsConf { fontDirectories = [ dejavu_fonts ]; };
        DEFERRED_APPS_SEARCH_ICONS = icons;
        DEFERRED_APPS_SEARCH_JEEPNEY = jeepney;
        XDG_DATA_DIRS = "${shared-mime-info}/share";
        DEFERRED_APPS_SEARCH_GNOME_XML = "${interfaces}/gnome.xml";
        DEFERRED_APPS_SEARCH_KRUNNER_XML = "${interfaces}/krunner.xml";
        source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.unions [
            ./main.py
            ./entries.py
            ./file-types.py
            ./index.json
            ./open.py
            ./queries.json
            ./run.py
            ./sandbox.py
            ./search.py
            ./service.py
            ./tests
          ];
        };
      }
      ''
        export HOME="$PWD/home"
        mkdir "$HOME"
        cp -r "$source" source
        chmod -R u+w source
        cp ${window} source/window.py
        cp ${fileTypes}/types.json source/types.json

        # A display for the window. The server writes its number as soon as it is ready,
        # and keeps the picture in a file.
        mkfifo display
        mkdir screen
        export DEFERRED_APPS_SEARCH_SCREEN="$PWD/screen/Xvfb_screen0"
        Xvfb -displayfd 3 -screen 0 1280x1024x24 -fbdir "$PWD/screen" -nolisten tcp 3>display &
        read -r number <display
        export DISPLAY=":$number"
        python3 -m unittest discover --start-directory source/tests --verbose
        touch "$out"
      '';

  # The files that desktops read, and a bus that finds the service through them
  installed =
    runCommand "deferred-apps-search-installed-test"
      {
        nativeBuildInputs = [
          dbus
          desktop-file-utils
          glib
        ];
        XDG_DATA_DIRS = "${files}/share";
      }
      ''
        export HOME="$PWD/home" XDG_RUNTIME_DIR="$PWD"
        mkdir "$HOME"
        desktop-file-validate ${files}/share/applications/deferred-apps-search.desktop \
          ${files}/share/deferred-apps-files/*.desktop
        if grep -rn '@[a-z]*@' ${files}/share; then
          echo "FAIL: a placeholder is left"
          exit 1
        fi

        # The command hands its subcommands on, and explains them without the search
        ${command}/bin/deferred-apps --help | grep -E '^ +open '
        ${command}/bin/deferred-apps search video editor | grep -F kdePackages.kdenlive
        ${command}/bin/deferred-apps open --help | grep -F 'open APP'
        if ${callPackage ../cli { }}/bin/deferred-apps search video 2>error; then exit 1; fi
        grep -F search.enable error

        provider=${files}/share/gnome-shell/search-providers/deferred-apps-search.ini
        runner=${files}/share/krunner/dbusplugins/deferred-apps-search.desktop
        value() { sed -n "s/^$2=//p" "$1"; }
        test -f "${files}/share/applications/$(value "$provider" DesktopId)"
        for file in "$runner" ${files}/share/applications/deferred-apps-search.desktop; do
          test -f "$(value "$file" Icon)"
        done

        sed 's|<standard_session_servicedirs */>|<servicedir>${files}/share/dbus-1/services</servicedir>|' \
          ${dbus}/share/dbus-1/session.conf >session.conf
        cat >calls.sh <<'EOF'
        set -euo pipefail
        call() {
          gdbus call --session --timeout 60 --dest "$1" --object-path "$2" --method "$3" "''${@:4}"
        }
        call "$1" "$2" org.gnome.Shell.SearchProvider2.GetInitialResultSet "['video', 'editor']" \
          | tee /dev/stderr | grep -F kdePackages.kdenlive
        call "$1" "$2" org.gnome.Shell.SearchProvider2.GetResultMetas "['kdePackages.kdenlive']" \
          | tee /dev/stderr | grep -F "'icon': <('file', <'file:///nix/store/"
        call "$3" "$4" org.kde.krunner1.Match "video editor" \
          | tee /dev/stderr | grep -F "'kdePackages.kdenlive', 'Kdenlive', '/nix/store/"
        EOF
        dbus-run-session --config-file=session.conf -- bash calls.sh \
          "$(value "$provider" BusName)" "$(value "$provider" ObjectPath)" \
          "$(value "$runner" X-Plasma-DBusRunner-Service)" "$(value "$runner" X-Plasma-DBusRunner-Path)"
        touch "$out"
      '';

  files = runCommand "deferred-apps-search-files" { } ''
    program="$out/libexec/deferred-apps-search"
    install -Dm644 ${./entries.py} "$program/entries.py"
    install -Dm644 ${./open.py} "$program/open.py"
    install -Dm644 ${./run.py} "$program/run.py"
    install -Dm644 ${./sandbox.py} "$program/sandbox.py"
    install -Dm644 ${./search.py} "$program/search.py"
    install -Dm644 ${./service.py} "$program/service.py"
    install -Dm644 ${window} "$program/window.py"
    install -Dm644 ${./index.json} "$program/index.json"
    install -Dm644 ${fileTypes}/types.json "$program/types.json"

    # -I: ignore PYTHONPATH and the like, the command must not run foreign code
    install -Dm755 ${./main.py} "$program/main.py"
    substituteInPlace "$program/main.py" \
      --replace-fail '#!/usr/bin/env python3' '#!${python} -I' \
      --replace-fail 'ICONS = ""' 'ICONS = "${icons}"'
    substituteInPlace "$program/run.py" \
      --replace-fail 'STORE_DIR = "/nix/store"' 'STORE_DIR = "${builtins.storeDir}"'
    substituteInPlace "$program/service.py" \
      --replace-fail 'JEEPNEY = ""' 'JEEPNEY = "${jeepney}"'
    ${lib.optionalString (flatnix != null) ''
      substituteInPlace "$program/sandbox.py" \
        --replace-fail 'FLATNIX = ""' 'FLATNIX = "${flatnix}"' \
        --replace-fail 'NIX = ""' 'NIX = "${nix}/bin"'
    ''}
    ${lib.optionalString (flakeRegistry != null) ''
      install -Dm644 ${flakeRegistry} "$program/config/nix/registry.json"
      substituteInPlace "$program/sandbox.py" \
        --replace-fail 'CONFIG = ""' "CONFIG = \"$program/config\""
    ''}
    # The store is read-only, so Python cannot do this at the first start
    ${python} -m compileall -q --invalidation-mode unchecked-hash "$program"

    # The menu entry, which the search of GNOME needs as well, and what GNOME, KRunner
    # and the bus read to find the service
    install -Dm644 ${./desktop/deferred-apps-search.desktop} "$out/share/applications/deferred-apps-search.desktop"
    # Only for `openUnknownFiles`, see ../lib/open-with.nix. The name sorts after the
    # launchers of the configuration.
    install -Dm644 ${fileTypes}/open-file.desktop "$out/share/deferred-apps-files/zz-get-apps.desktop"
    install -Dm644 ${./desktop/search-provider.ini} "$out/share/gnome-shell/search-providers/deferred-apps-search.ini"
    install -Dm644 ${./desktop/krunner.desktop} "$out/share/krunner/dbusplugins/deferred-apps-search.desktop"
    install -Dm644 ${./desktop/dbus.service} "$out/share/dbus-1/services/${busName}.service"
    install -Dm644 ${../docs/images/icon.svg} "$out/share/icons/hicolor/scalable/apps/deferred-apps-search.svg"
    find "$out/share" -type f ! -name '*.svg' -exec sed -i \
      -e "s|@command@|$program/main.py|" \
      -e "s|@icon@|$out/share/icons/hicolor/scalable/apps/deferred-apps-search.svg|" \
      -e "s|@name@|${busName}|" -e "s|@path@|${busPath}|" {} +

    # Noctalia wants a directory with one directory per plugin
    mkdir -p "$out/share"
    cp -r ${./noctalia} "$out/share/noctalia-plugin"
    chmod -R u+w "$out/share/noctalia-plugin"
    # So the plugin works without deferred-apps in the PATH of Noctalia
    substituteInPlace "$out/share/noctalia-plugin/deferred-apps-search/provider.luau" \
      --replace-fail 'local PACKAGED = ""' "local PACKAGED = \"$program/main.py\""
  '';
  command = callPackage ../cli {
    python3Minimal = python3; # the full one is here anyway
    search = files;
  };
in
buildEnv {
  name = "deferred-apps-search";
  paths = [
    command
    files
  ];
  passthru = {
    tests = { inherit unit installed; };
    # It downloads apps, which is not possible in a sandbox. The apps get their own.
    flatnixSkip = true;
  };
  meta = {
    description = "Find an app from nixpkgs, download it and start it";
    homepage = "https://github.com/WitteShadovv/deferred-apps";
    license = lib.licenses.gpl3Plus;
    mainProgram = "deferred-apps";
    platforms = lib.platforms.linux;
  };
}
