#!/usr/bin/env bash
#
# Show what a refactoring changes. Compares the derivations of all checks, of some
# launchers and of a NixOS and a Home Manager configuration in two commits. Builds nothing.
#
# Usage: scripts/compare-outputs.sh <old commit> [<new commit>]
#
# The new commit is HEAD by default. Changes that are not committed do not count.
# Exits with 1 if something differs. `nix-diff` explains two different .drv files.

set -euo pipefail

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  printf 'Usage: %s <old commit> [<new commit>]\n' "$0" >&2
  exit 2
fi

cd "$(git rev-parse --show-toplevel)"
old=$(git rev-parse --verify "$1^{commit}")
new=$(git rev-parse --verify "${2:-HEAD}^{commit}")
system=$(nix eval --impure --raw --expr builtins.currentSystem)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Usage: expression <commit>
expression() {
  cat <<NIX
let
  flake = builtins.getFlake "git+file://$PWD?rev=$1";
  system = "$system";
NIX
  cat <<'NIX'
  # Some checks contain the path of the whole source, which is another one for each commit
  outputs = (import "${flake}/flake.nix").outputs (
    flake.inputs
    // {
      self = outputs // {
        inherit (flake) inputs;
        outPath = "/deferred-apps";
      };
    }
  );

  inherit (flake.inputs.nixpkgs) lib;
  pkgs = flake.inputs.nixpkgs.legacyPackages.${system};
  inherit (outputs.lib.${system}) mkDeferredApp;

  # As in tests/lib.nix
  homeManager = fetchTarball {
    url = "https://github.com/nix-community/home-manager/archive/${pkgs.home-manager.src.rev}.tar.gz";
    sha256 = pkgs.home-manager.src.outputHash;
  };
  deferredApps = {
    enable = true;
    packages = [ pkgs.firefox ];
    apps = [ "obs-studio" ];
    cliPackages = [ pkgs.jq ];
    cliApps = [ "ripgrep" ];
    cli.enable = true;
    keepFor = "60d";
    updates = "background";
    extraApps = {
      spotify = {
        allowUnfree = true;
        createTerminalCommand = false;
      };
      hello-own = {
        package = pkgs.hello;
        keepDrv = true;
        gcRoot = true;
      };
    };
  };
  nixos = lib.nixosSystem {
    modules = [
      outputs.nixosModules.default
      {
        nixpkgs.pkgs = pkgs;
        boot.loader.grub.enable = false;
        fileSystems."/" = {
          device = "none";
          fsType = "tmpfs";
        };
        system.stateVersion = "25.11";
        programs.deferredApps = deferredApps // {
          keepCompressed = [ "firefox" ];
          systemFetch.enable = true;
          paths.folder = pkgs.hello;
        };
      }
    ];
  };
  home = import "${homeManager}/modules" {
    inherit pkgs;
    configuration = {
      imports = [ outputs.homeManagerModules.default ];
      home = {
        username = "user";
        homeDirectory = "/home/user";
        stateVersion = "25.11";
        enableNixpkgsReleaseCheck = false;
      };
      programs.deferredApps = deferredApps;
    };
  };

  groups = {
    check = outputs.checks.${system};
    package = outputs.packages.${system};
    launcher = {
      by-name = mkDeferredApp { pname = "hello"; };
      by-name-nested = mkDeferredApp { pname = "kdePackages.kate"; };
      by-name-unfree = mkDeferredApp {
        pname = "spotify";
        allowUnfree = true;
      };
      package = mkDeferredApp { package = pkgs.firefox; };
      # nixpkgs refuses to evaluate a real one
      package-unfree = mkDeferredApp {
        package = pkgs.hello // {
          meta.license = lib.licenses.unfree;
        };
      };
      package-options = mkDeferredApp {
        package = pkgs.obs-studio;
        pnameOverride = "obs-own";
        icon = "utilities-terminal";
        keepFor = "60d";
        updates = "background";
        openAfterDownload = "ask";
        confirmDownload = "metered";
      };
      terminal = mkDeferredApp {
        package = pkgs.ripgrep;
        cliOnly = true;
      };
    };
    configuration = {
      nixos = nixos.config.system.build.toplevel;
      home-manager = home.activationPackage;
    };
  };
in
lib.concatMapAttrs (group: lib.mapAttrs' (name: lib.nameValuePair "${group} ${name}")) groups
NIX
}

# One "<group> <name> <drvPath>" per line. All at once would need too much memory.
#
# Usage: derivations <commit>
derivations() {
  local part names
  expression "$1" >"$work/expression.nix"
  evaluate 'all: builtins.concatStringsSep "\n" (builtins.attrNames all)' >"$work/names"
  rm -f "$work"/part.*
  split -l 80 "$work/names" "$work/part."
  for part in "$work"/part.*; do
    names=$(sed 's/.*/"&"/' "$part")
    evaluate "all: builtins.concatStringsSep \"\\n\" (map (name: \"\${name} \${all.\${name}.drvPath}\") [ $names ])"
    echo
  done
}

# Usage: evaluate <function>
evaluate() {
  if ! nix eval --raw --expr "$(<"$work/expression.nix")" --apply "$1" 2>"$work/log"; then
    cat "$work/log" >&2
    exit 1
  fi
}

derivations "$old" >"$work/old"
derivations "$new" >"$work/new"
printf '%s derivations in %s, %s in %s\n' \
  "$(wc -l <"$work/old")" "${old:0:12}" "$(wc -l <"$work/new")" "${new:0:12}"

awk '
  { name = $1 " " $2 }
  NR == FNR { old[name] = $3; next }
  !(name in old) { print "new      " name; differs = 1; next }
  old[name] != $3 { print "changed  " name "\n  " old[name] "\n  " $3; differs = 1 }
  { delete old[name] }
  END {
    for (name in old) { print "missing  " name; differs = 1 }
    if (!differs) print "No differences"
    exit differs
  }
' "$work/old" "$work/new"
