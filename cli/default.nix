# The "deferred-apps" command
#
# Python and not bash with jq: the command parses untrusted JSON, passes parts of
# it to Nix and removes files. Python does this without quoting pitfalls, can
# hold the GC root directory open while it removes links, and is easy to test.
# The minimal Python adds about 25 MiB to a NixOS system (jq would add about 2).
# To share the full Python of your system: override { python3Minimal = python3; }
#
# Nix is not part of the closure. The command uses the Nix in PATH, which is the
# one that the launchers use too.
{
  lib,
  runCommand,
  python3Minimal,
  # The files of ../search, which gives the command more subcommands
  search ? null,
}:

runCommand "deferred-apps-cli"
  {
    meta = {
      description = "See and manage the apps installed by Deferred Apps";
      homepage = "https://github.com/WitteShadovv/deferred-apps";
      license = lib.licenses.gpl3Plus;
      mainProgram = "deferred-apps";
      platforms = lib.platforms.linux;
    };
  }
  ''
    program="$out/libexec/deferred-apps"
    install -Dm755 ${./deferred-apps.py} "$program/deferred-apps.py"
    ${lib.concatMapStrings
      (name: ''
        install -m644 ${./. + "/${name}"} "$program/${name}"
      '')
      [
        "commands.py"
        "common.py"
        "doctor.py"
        "folders.py"
        "nix.py"
        "rescue.py"
        "savings.py"
        "state.py"
      ]
    }
    # -I: ignore PYTHONPATH and the like, the command must not run foreign code
    # -B: write no compiled files, root could put them into the store
    substituteInPlace "$program/deferred-apps.py" \
      --replace-fail '#!/usr/bin/env python3' '#!${python3Minimal}/bin/python3 -IB'
    substituteInPlace "$program/common.py" \
      --replace-fail 'STORE_DIR = "/nix/store"' 'STORE_DIR = "${builtins.storeDir}"'
    substituteInPlace "$program/rescue.py" \
      --replace-fail 'RESCUE_DIR = os.path.dirname(os.path.abspath(__file__))' \
        "RESCUE_DIR = \"$program\""
    ${lib.optionalString (search != null) ''
      substituteInPlace "$program/deferred-apps.py" \
        --replace-fail 'SEARCH = ""' 'SEARCH = "${search}/libexec/deferred-apps-search/main.py"'
    ''}
    mkdir "$out/bin"
    ln -s "$program/deferred-apps.py" "$out/bin/deferred-apps"

    # For `rescue`, also when the configuration does not have the module
    install -Dm644 ${./rescue.nix} "$program/rescue.nix"
    install -Dm644 ${../package.nix} "$program/source/package.nix"
    cp -r ${../wrappers} "$program/source/wrappers"
    # Only what package.nix reads
    mkdir "$program/source/lib"
    ${lib.concatMapStrings
      (name: ''
        install -m644 ${../lib + "/${name}"} "$program/source/lib/${name}"
      '')
      [
        "read-script.nix"
        "app-ids.json"
        "desktop-entries.json"
        "shared-names.json"
      ]
    }

    install -Dm644 ${./completions/deferred-apps.bash} \
      "$out/share/bash-completion/completions/deferred-apps"
    install -Dm644 ${./completions/_deferred-apps} \
      "$out/share/zsh/site-functions/_deferred-apps"
    install -Dm644 ${./completions/deferred-apps.fish} \
      "$out/share/fish/vendor_completions.d/deferred-apps.fish"
  ''
