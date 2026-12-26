# The entries that let launchers open files, for a directory of their own
#
# A launcher has them in share/deferred-apps-files, see filesItem in ../package.nix. Here
# it is in "Open with", but opens a file by itself only if no installed app knows its
# type. GNOME and others take the apps in the order of XDG_DATA_DIRS, so the modules add
# share/deferred-apps-open to the end. KDE sorts all apps by file name, hence the "zz".
#
# Desktops prefer an app that names the exact type to one that only knows a more general
# one. A code editor would take scripts from the text editor, so text is left out. So are
# the types of empty and of unknown files. Some entries use an old name for a type, such as
# application/x-shellscript for text/x-shellscript.
#
# The app search has such an entry too, for files that nothing else opens. It has a second
# directory after this one.
{ pkgs, lib }:

# The name of the directory below share
name: launchers:

pkgs.runCommandLocal name
  {
    nativeBuildInputs = [ pkgs.desktop-file-utils ];
    mime = "${pkgs.shared-mime-info}/share/mime";
    launchers = lib.concatMapStrings (launcher: "${launcher}\n") launchers;
    passAsFile = [ "launchers" ];
    # They are installed next to it
    meta.priority = lib.meta.defaultPriority + 5;
  }
  ''
    target="$out/share/${name}/applications"
    mkdir -p "$target"
    while read -r launcher; do
      for file in "$launcher"/share/deferred-apps-files/*.desktop; do
        [ -e "$file" ] || continue
        awk '
          function is_text(type,  i) {
            if (type ~ "^text/" || type == "application/x-zerosize" || type == "application/octet-stream")
              return 1
            for (i = 1; i <= count[type]; i++)
              if (is_text(parent[type, i])) return 1
            return 0
          }
          FILENAME ~ "/aliases$" { name[$1] = $2; next }
          FILENAME ~ "/subclasses$" { parent[$1, ++count[$1]] = $2; next }
          /^MimeType=/ {
            kept = ""
            amount = split(substr($0, 10), types, ";")
            for (n = 1; n <= amount; n++) {
              type = types[n] in name ? name[types[n]] : types[n]
              if (type != "" && !(type in seen) && (type !~ "^application/" || !is_text(type)) && type !~ "^text/")
                kept = kept type ";"
              seen[type] = 1
            }
            if (kept != "") { print "MimeType=" kept; found = 1 }
            next
          }
          { print }
          END { exit !found }
        ' "$mime/aliases" "$mime/subclasses" "$file" > entry || continue
        mv entry "$target/zz-deferred-apps-$(basename "$file")"
      done
    done < "$launchersPath"
    update-desktop-database "$target"
  ''
