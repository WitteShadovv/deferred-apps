# Deferred Apps - NixOS VM tests
#
# These boot a real machine and launch real wrappers, so they are NOT part of
# `nix flake check`. Run them explicitly (needs KVM):
#
#   nix build .#vmTests.first-launch -L
#
# They are exposed as legacyPackages.<system>.vmTests.
{ pkgs, self }:

{
  first-launch = import ./first-launch.nix { inherit pkgs self; };
}
