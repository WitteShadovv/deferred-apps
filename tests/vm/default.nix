# Deferred Apps - NixOS VM tests
#
# These boot a real machine and launch real wrappers, so they are NOT part of
# `nix flake check`. Run them explicitly (needs KVM):
#
#   nix build .#vmTests.first-launch -L
#   nix build .#vmTests.system-fetch -L
#   nix build .#vmTests.updates -L
#   nix build .#vmTests.deferred-paths -L
#   nix build .#vmTests.keep-compressed -L
#   nix build .#vmTests.gnome -L
#   nix build .#vmTests.plasma -L
#   nix build .#vmTests.search-gnome -L
#   nix build .#vmTests.search-plasma -L
#   nix build .#vmTests.open-file-gnome -L
#   nix build .#vmTests.open-file-plasma -L
#
# They are exposed as legacyPackages.<system>.vmTests.
{ pkgs, self }:

{
  first-launch = import ./first-launch.nix { inherit pkgs self; };
  deferred-paths = import ./deferred-paths.nix { inherit pkgs self; };
  keep-compressed = import ./keep-compressed.nix { inherit pkgs self; };
  system-fetch = import ./system-fetch.nix { inherit pkgs self; };
  updates = import ./updates.nix { inherit pkgs self; };
  # On real desktops
  gnome = import ./desktop/gnome.nix { inherit pkgs self; };
  plasma = import ./desktop/plasma.nix { inherit pkgs self; };
  search-gnome = import ./desktop/search-gnome.nix { inherit pkgs self; };
  search-plasma = import ./desktop/search-plasma.nix { inherit pkgs self; };
  open-file-gnome = import ./desktop/open-file.nix {
    inherit pkgs self;
    desktop = "gnome";
  };
  open-file-plasma = import ./desktop/open-file.nix {
    inherit pkgs self;
    desktop = "plasma";
  };
}
