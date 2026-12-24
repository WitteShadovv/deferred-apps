# get-apps: find an app from nixpkgs, download it and start it
#
# zenity shows the question, the progress and errors. Its closure is large on its
# own (about 900 MiB), but nearly all of it is GTK 4 and libadwaita, which a
# desktop with one GNOME app has already. yad (GTK 3, 855 MiB) is not smaller,
# and kdialog needs 1.6 GiB.
#
# Python is the full one: python3Minimal has no compiled standard library, and a
# search would take ten times as long.
#
# Nix is not part of the closure. The command uses the Nix in PATH.
{
  pkgs,
  lib,
  runCommand,
  python3,
  zenity,
}:

let
  icons = import ./icons.nix { inherit pkgs; };
  python = "${python3}/bin/python3";
in
runCommand "get-apps"
  {
    passthru.tests.unit =
      runCommand "get-apps-unit-tests"
        {
          nativeBuildInputs = [ python3 ];
          GET_APPS_ICONS = icons;
          source = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./get-apps.py
              ./index.json
              ./open.py
              ./queries.json
              ./run.py
              ./search.py
              ./tests
            ];
          };
        }
        ''
          export HOME="$PWD/home"
          mkdir "$HOME"
          cp -r "$source" source
          chmod -R u+w source
          python3 -m unittest discover --start-directory source/tests --verbose
          touch "$out"
        '';
    meta = {
      description = "Find an app from nixpkgs, download it and start it (trial)";
      homepage = "https://github.com/WitteShadovv/deferred-apps";
      license = lib.licenses.gpl3Plus;
      mainProgram = "get-apps";
      platforms = lib.platforms.linux;
    };
  }
  ''
    program="$out/libexec/get-apps"
    install -Dm644 ${./open.py} "$program/open.py"
    install -Dm644 ${./run.py} "$program/run.py"
    install -Dm644 ${./search.py} "$program/search.py"
    install -Dm644 ${./index.json} "$program/index.json"

    # -I: ignore PYTHONPATH and the like, the command must not run foreign code
    install -Dm755 ${./get-apps.py} "$program/get-apps.py"
    substituteInPlace "$program/get-apps.py" \
      --replace-fail '#!/usr/bin/env python3' '#!${python} -I' \
      --replace-fail 'ICONS = ""' 'ICONS = "${icons}"'
    substituteInPlace "$program/open.py" \
      --replace-fail 'ZENITY = "zenity"' 'ZENITY = "${lib.getExe zenity}"'
    # The store is read-only, so Python cannot do this at the first start
    ${python} -m compileall -q --invalidation-mode unchecked-hash "$program"
    mkdir "$out/bin"
    ln -s "$program/get-apps.py" "$out/bin/get-apps"

    # Noctalia wants a directory with one directory per plugin
    mkdir -p "$out/share"
    cp -r ${./noctalia} "$out/share/noctalia-plugin"
    chmod -R u+w "$out/share/noctalia-plugin"
    # So the plugin works without get-apps in the PATH of Noctalia
    substituteInPlace "$out/share/noctalia-plugin/get-apps/provider.luau" \
      --replace-fail 'local PACKAGED = ""' "local PACKAGED = \"$out/bin/get-apps\""
  ''
