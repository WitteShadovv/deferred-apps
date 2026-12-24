# keepFor: remove the GC roots of apps that were not started for some time.
#
# The date of the link is the only record: launchers renew it (`ensure_gc_root` in
# ../wrappers/common.sh), and the script made here removes links that are older than
# the limit of their app. The next garbage collection then frees the package.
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
  # links: list of { name = "<file name>"; hours = <limit>; }
  # dataHome: XDG_DATA_HOME if it is known at evaluation, otherwise null
  mkExpireScript =
    {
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
      # Only links into the Nix store with the names of these apps. -mmin is the age
      # of the link itself: find does not follow links.
      exec ${pkgs.findutils}/bin/find . -maxdepth 1 -type l -lname ${lib.escapeShellArg "${builtins.storeDir}/*"} \
        \( ${lib.concatMapStringsSep " \\\n        -o " test links} \)
    '';
}
