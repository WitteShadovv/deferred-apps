#!/usr/bin/env bash
#
# Follow templates/README.md in temporary directories and evaluate the result
# with the real NixOS and Home Manager. Nothing is installed or switched.
#
# Usage: scripts/check-templates.sh [--override-input <input> <flake>]...
#
# Without options, the inputs are fetched as they are for a user, including the
# pinned Deferred Apps release. To test the working tree instead:
#   scripts/check-templates.sh --override-input deferred-apps "path:$PWD"

set -euo pipefail

repo=$(dirname "$(dirname "$(readlink -f "$0")")")
overrides=("$@")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# evaluate <name> <attribute>: print the derivation of a whole configuration
evaluate() {
  local result
  if result=$(nix eval --raw --no-write-lock-file "${overrides[@]}" "path:$PWD#$2.drvPath" 2>"$work/log"); then
    printf 'ok    %s\n      %s\n' "$1" "$result"
  else
    printf 'FAIL  %s\n' "$1"
    tail -n 20 "$work/log"
    failed=1
  fi
}

init() {
  mkdir "$work/$1" && cd "$work/$1"
  nix flake init -t "path:$repo#$2" 2>/dev/null
}

# What a user has in /etc/nixos
own_nixos_files() {
  cat >configuration.nix <<'NIX'
{
  imports = [ ./hardware-configuration.nix ];
  boot.loader.systemd-boot.enable = true;
  networking.hostName = "myhost";
  users.users.myuser.isNormalUser = true;
  system.stateVersion = "26.05";
}
NIX
  cat >hardware-configuration.nix <<'NIX'
{ lib, ... }:
{
  fileSystems."/" = { device = "/dev/disk/by-label/nixos"; fsType = "ext4"; };
  fileSystems."/boot" = { device = "/dev/disk/by-label/boot"; fsType = "vfat"; };
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
NIX
}

nixos=nixosConfigurations.myhost.config.system.build.toplevel
home=homeConfigurations.myuser.activationPackage

init nixos nixos
if nix eval --raw --no-write-lock-file "${overrides[@]}" "path:$PWD#$nixos.drvPath" >/dev/null 2>"$work/log"; then
  echo 'FAIL  nixos: the placeholder must not build'
  failed=1
elif grep -q 'still the placeholder' "$work/log"; then
  echo 'ok    nixos: the placeholder stops with its message'
else
  echo 'FAIL  nixos: the placeholder stops for another reason'
  tail -n 20 "$work/log"
  failed=1
fi
own_nixos_files
evaluate 'nixos: with own configuration.nix' "$nixos"

init home-manager home-manager
evaluate 'home-manager: as shipped' "$home"

# An existing flake, then the three edits from templates/README.md
existing_flake() {
  cat >flake.nix <<'NIX'
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
  };
  outputs = { nixpkgs, home-manager, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        # nixos modules
        home-manager.nixosModules.home-manager
        {
          home-manager.users.myuser = {
            home.stateVersion = "26.05";
            imports = [
              # home modules
            ];
          };
        }
      ];
    };
  };
}
NIX
}

# edit_flake <nixos|home> <module set>
edit_flake() {
  sed -i \
    -e '/^  inputs = {/a deferred-apps = { url = "github:WitteShadovv/deferred-apps/v0.5.0"; inputs.nixpkgs.follows = "nixpkgs"; };' \
    -e 's/{ nixpkgs, home-manager, /{ nixpkgs, deferred-apps, home-manager, /' \
    -e "/# $1 modules/a deferred-apps.$2.default ./deferred-apps.nix" \
    flake.nix
}

for variant in 'nixos nixosModules' 'home homeManagerModules'; do
  read -r where modules <<<"$variant"
  mkdir "$work/add-$where" && cd "$work/add-$where"
  existing_flake
  own_nixos_files
  before=$(sha256sum flake.nix)
  nix flake init -t "path:$repo" 2>/dev/null
  if [[ ! -f deferred-apps.nix || $(sha256sum flake.nix) != "$before" ]]; then
    echo 'FAIL  add: must add deferred-apps.nix and leave flake.nix alone'
    failed=1
  fi
  edit_flake "$where" "$modules"
  evaluate "add: existing NixOS flake, $modules" "$nixos"
done

exit "$failed"
