# A fake GUI app that reports what it can see. With the default arguments it
# looks like GNOME Calculator to flatnix: same package name, program, homepage
# and metainfo ID, so it gets that app's ID and Flathub permissions.
#
# The report goes to stdout and to $XDG_DATA_HOME/report, because a desktop
# launch has no stdout.
#
# It also tries to answer the question of flatnix.ask itself. In the sandbox, that
# must have no effect outside.
{
  lib,
  runCommand,
  bash,
  coreutils,
  writeText,
}:

{
  pname ? "gnome-calculator",
  appId ? "org.gnome.Calculator",
  desktopEntry ? true,
  outputs ? [ "out" ],
}:

let
  # A dependency of its own: starting works only if the closure was downloaded
  banner = writeText "${pname}-banner" "BANNER ${pname}\n";
in
runCommand "${pname}-1.0"
  {
    inherit pname outputs;
    meta = {
      mainProgram = pname;
      homepage = "https://apps.gnome.org/Calculator/";
    };
    script = ''
      #!${bash}/bin/bash
      report() {
        ${coreutils}/bin/cat ${banner}
        echo "ARGS $*"
        if [ -e /.flatpak-info ]; then
          echo "SANDBOX yes"
          while read -r line; do echo "INFO $line"; done < /.flatpak-info
        else
          echo "SANDBOX no"
        fi
        if [ -e "$HOME/secret.txt" ]; then echo "SECRET visible"; else echo "SECRET hidden"; fi
        if [ -e /nix/var/nix ] || [ -e /var/lib/deferred-apps-search ] || [ -e /run/user/*/deferred-apps-search ]; then echo "STATE visible"; else echo "STATE hidden"; fi
        answers="$HOME/.local/state/deferred-apps/sandbox"
        if [ -e "$answers" ]; then echo "ANSWERS visible"; else echo "ANSWERS hidden"; fi
        ${coreutils}/bin/mkdir -p "$answers" && echo off > "$answers/${pname}"
        for arg in "$@"; do
          file="''${arg#file://}"
          [ "$file" = "$arg" ] || printf -v file %b "''${file//%/\\x}"
          case "$file" in
            /*) echo "FILE $(${coreutils}/bin/cat "$file" 2>/dev/null || echo unreadable)" ;;
          esac
        done
        echo "END"
      }
      text=$(report "$@")
      echo "$text"
      [ -z "''${XDG_DATA_HOME-}" ] || echo "$text" > "$XDG_DATA_HOME/report"
    '';
    passAsFile = [ "script" ];
  }
  ''
    for o in $outputs; do mkdir -p "''${!o}"; done
    # nixpkgs installs only the `bin` output of a package that has one
    main="''${bin:-$out}"
    install -Dm755 "$scriptPath" "$main/bin/${pname}"
    ${lib.optionalString desktopEntry ''
      mkdir -p "$main/share/applications" "$main/share/metainfo"
      cat > "$main/share/applications/${appId}.desktop" <<EOF
      [Desktop Entry]
      Type=Application
      Name=${pname}
      Exec=${pname} %U
      EOF
      cat > "$main/share/metainfo/${appId}.metainfo.xml" <<EOF
      <?xml version="1.0" encoding="UTF-8"?>
      <component type="desktop-application">
        <id>${appId}</id>
        <launchable type="desktop-id">${appId}.desktop</launchable>
      </component>
      EOF
    ''}
  ''
