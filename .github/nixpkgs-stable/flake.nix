# The stable NixOS release that CI tests, pinned in flake.lock beside this
# file. It is not an input of the main flake, so it never reaches users' locks.
# Dependabot updates the pin. For a new NixOS release, change the branch here
# and run `nix flake update --flake ./.github/nixpkgs-stable`.
{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  outputs = _: { };
}
