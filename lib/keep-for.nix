# keepFor: remove the GC roots of apps that were not started for some time.
#
# The date of the link says when an app was started: launchers renew it (`ensure_gc_root` in
# ../wrappers/common.sh), and the script made here removes links that are older than
# the limit of their app. The next garbage collection then frees the package.
#
# Without keepFor, launchers do not renew the date. So the time of a link starts when
# this script sees it for the first time: a file next to the directory of the links lists
# the names that it looked after in the last run. The NixOS and the Home Manager module
# each have a file and a timer of their own, because a user can have both. If both have the
# same app, its launchers share the links. Then the script with the shorter limit leaves
# them alone. It finds the other limit in the manifests of the installed launchers.
#
# Why this is no systemd-tmpfiles rule, which would look like the obvious way:
#   - An age for a directory applies to everything in it, but apps can have
#     different limits, and with gcRoot = true none at all.
#   - An `r` line for a single link can have an age since systemd 262, but only
#     `--clean` looks at it. `--remove` ignores it and deletes the link right away,
#     and that runs at every login.
{ pkgs, lib }:

{
  # Script that removes the links that are too old.
  #
  # record: name of the file with the names
  # links: list of { name = "<file name>"; app = "<name of the app>"; hours = <limit>; }
  # dataHome: XDG_DATA_HOME if it is known at evaluation, otherwise null
  mkExpireScript =
    {
      record,
      links,
      dataHome ? null,
    }:
    let
      # find takes the name as a pattern, and "?" is allowed in store paths
      escapeName = lib.escape [
        "?"
        "*"
        "["
        "\\"
      ];
      test =
        link:
        "-name ${lib.escapeShellArg (escapeName link.name)} -mmin +${toString (link.hours * 60)} -print -delete";
      dir =
        if dataHome != null then
          lib.escapeShellArg dataHome
        else
          ''"''${XDG_DATA_HOME:-$HOME/.local/share}"'';
    in
    pkgs.writeShellScript "deferred-apps-keep-for" ''
      cd -- ${dir}/deferred-apps/gcroots 2>/dev/null || exit 0
      declare -A known
      recorded=""
      if [ -f ../${record} ]; then
        recorded=$(< ../${record})
        while IFS= read -r name; do known["name $name"]=1; done < ../${record}
      fi
      names=(${lib.escapeShellArgs (map (link: link.name) links)})
      for name in "''${names[@]}"; do
        if [ -L "$name" ] && [ -z "''${known["name $name"]:-}" ]; then
          ${pkgs.coreutils}/bin/touch --no-dereference -- "$name" || exit
        fi
      done
      # Not into the old list, because a full disk would leave an empty file
      wanted=$(printf '%s\n' "''${names[@]}")
      if [ "$recorded" != "$wanted" ]; then
        printf '%s\n' "$wanted" > ../${record}.new &&
          ${pkgs.coreutils}/bin/mv -fT -- ../${record}.new ../${record} ||
          ${pkgs.coreutils}/bin/rm -f -- ../${record}.new
      fi

      apps=(${lib.escapeShellArgs (map (link: link.app) links)})
      hours=(${lib.escapeShellArgs (map (link: link.hours) links)})
      patterns=(${lib.escapeShellArgs (map (link: escapeName link.name) links)})
      keep=()
      for i in "''${!names[@]}"; do
        for profile in /run/current-system/sw "/etc/profiles/per-user/''${USER:-}" "$HOME/.nix-profile" \
          "''${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile"; do
          manifest=""
          { read -r manifest < "$profile/share/deferred-apps/apps.d/''${apps[i]}.json"; } 2>/dev/null
          [[ $manifest == *'"gcRoot":true'* ]] || continue
          # Without a number, the app stays forever
          if ! [[ $manifest =~ '"keepForHours":'([0-9]{1,9}) ]] || [ "''${BASH_REMATCH[1]}" -gt "''${hours[i]}" ]; then
            keep+=(! -name "''${patterns[i]}")
          fi
        done
      done
      # Only links into the Nix store with the names of these apps. -mmin is the age
      # of the link itself: find does not follow links.
      exec ${pkgs.findutils}/bin/find . -maxdepth 1 -type l "''${keep[@]}" -lname ${lib.escapeShellArg "${builtins.storeDir}/*"} \
        \( ${lib.concatMapStringsSep " \\\n        -o " test links} \)
    '';
}
