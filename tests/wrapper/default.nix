# Launcher scripts with fake `nix` commands and with a real Nix, and shellcheck. Each file
# has the tests of one subject. harness.nix has the fakes and the helpers that they share.
{
  pkgs,
  lib,
  helpers,
}:

let
  args = {
    inherit pkgs lib helpers;
    harness = import ./harness.nix { inherit pkgs lib helpers; };
  };
in
# The same name in two files is an error
lib.foldl' lib.attrsets.unionOfDisjoint { } (
  map (file: import file args) [
    ./structure.nix
    ./notifications.nix
    ./failures.nix
    ./store.nix
    ./start.nix
    ./updates.nix
    ./archives.nix
    ./question.nix
    ./clicks.nix
    ./progress.nix
    ./options.nix
    ./real-nix.nix
  ]
)
