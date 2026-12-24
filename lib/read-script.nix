# The text of a script in ../wrappers for a launcher. Every app has a copy, so it
# leaves out the comments, which are more than a third of it. No script has a line
# that starts with "#" and is not a comment: see the test wrapper-comments.
{ lib }:

file:
lib.concatStringsSep "\n" (
  lib.filter (
    # Those for shellcheck stay, because the tests check the finished launchers
    line: builtins.match "[[:space:]]*#.*" line == null || lib.hasInfix "# shellcheck " line
  ) (lib.splitString "\n" (builtins.readFile file))
)
