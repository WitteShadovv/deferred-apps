# The icons of the apps in index.json: a directory with <attribute>.svg or .png.
#
# Papirus is taken from its source, like in ../package.nix: the package would
# download GTK, Qt and Python only to move the icons to another folder. The icons
# are copied, so the result does not refer to the theme.
#
#   DEFERRED_APPS_SEARCH_ICONS=$(nix-build icons.nix --arg pkgs 'import <nixpkgs> { }')
{ pkgs }:

let
  inherit (pkgs) lib;
  index = lib.importJSON ./index.json;
in
pkgs.runCommandLocal "deferred-apps-search-icons"
  {
    theme = "${pkgs.papirus-icon-theme.src}/Papirus-Dark";
    # One "attribute icon-name" per line
    icons = lib.concatLines (
      lib.mapAttrsToList (attribute: app: "${attribute} ${app.icon_name}") index.apps
    );
    passAsFile = [ "icons" ];
  }
  ''
    mkdir "$out"
    while read -r attribute name; do
      [ -n "$attribute" ] || continue
      found=
      for size in 64x64 scalable 48x48 128x128 96x96 32x32; do
        for ext in svg png; do
          if [ -f "$theme/$size/apps/$name.$ext" ]; then
            cp -L "$theme/$size/apps/$name.$ext" "$out/$attribute.$ext"
            found=1
            break 2
          fi
        done
      done
      [ -n "$found" ] || echo "no icon for $attribute ($name)" >&2
    done < "$iconsPath"
  ''
