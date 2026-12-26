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
    # -I: ignore PYTHONPATH and the like, the command must not run foreign code
    install -Dm755 ${./deferred-apps.py} "$out/bin/deferred-apps"
    substituteInPlace "$out/bin/deferred-apps" \
      --replace-fail '#!/usr/bin/env python3' '#!${python3Minimal}/bin/python3 -I' \
      --replace-fail 'STORE_DIR = "/nix/store"' 'STORE_DIR = "${builtins.storeDir}"' \
      --replace-fail 'RESCUE_DIR = os.path.dirname(os.path.abspath(__file__))' \
        "RESCUE_DIR = \"$out/libexec/deferred-apps\""
    ${lib.optionalString (search != null) ''
      substituteInPlace "$out/bin/deferred-apps" \
        --replace-fail 'SEARCH = ""' 'SEARCH = "${search}/libexec/deferred-apps-search/main.py"'
    ''}

    # For `rescue`, also when the configuration does not have the module
    install -Dm644 ${./rescue.nix} "$out/libexec/deferred-apps/rescue.nix"
    install -Dm644 ${../package.nix} "$out/libexec/deferred-apps/source/package.nix"
    cp -r ${../wrappers} "$out/libexec/deferred-apps/source/wrappers"
    # Only what package.nix reads
    mkdir "$out/libexec/deferred-apps/source/lib"
    ${lib.concatMapStrings
      (name: ''
        install -m644 ${../lib + "/${name}"} "$out/libexec/deferred-apps/source/lib/${name}"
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
