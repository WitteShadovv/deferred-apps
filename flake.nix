{
  description = "Deferred Apps - Lightweight application launchers that download packages on first use";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;

      # Systems where deferred-apps makes sense (Linux only - desktop apps)
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      forAllSystems = lib.genAttrs supportedSystems;

      # Create the deferred-apps library for a given pkgs
      mkLib =
        pkgs:
        import ./package.nix {
          inherit pkgs;
          inherit (pkgs) lib;
        };
    in
    {
      # =======================================================================
      # NixOS Module
      # =======================================================================
      # Usage in flake-based NixOS configuration:
      #
      #   inputs.deferred-apps.url = "github:WitteShadovv/deferred-apps";
      #
      #   nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      #     modules = [
      #       deferred-apps.nixosModules.default
      #       {
      #         programs.deferredApps = {
      #           enable = true;
      #           apps = [ "spotify" "discord" "obs-studio" ];
      #         };
      #       }
      #     ];
      #   };
      #
      nixosModules = {
        deferredApps = ./modules/nixos.nix;
        default = self.nixosModules.deferredApps;
      };

      # =======================================================================
      # Home Manager Module
      # =======================================================================
      # Usage in flake-based Home Manager configuration:
      #
      #   inputs.deferred-apps.url = "github:WitteShadovv/deferred-apps";
      #
      #   homeConfigurations.myuser = home-manager.lib.homeManagerConfiguration {
      #     modules = [
      #       deferred-apps.homeManagerModules.default
      #       {
      #         programs.deferredApps = {
      #           enable = true;
      #           apps = [ "spotify" "discord" "obs-studio" ];
      #           allowUnfree = true;
      #         };
      #       }
      #     ];
      #   };
      #
      homeManagerModules = {
        deferredApps = ./modules/home-manager.nix;
        default = self.homeManagerModules.deferredApps;
      };

      # =======================================================================
      # Overlay
      # =======================================================================
      # Adds `pkgs.deferredApps` with mkDeferredApp and mkDeferredApps functions,
      # and `pkgs.deferred-apps`, the command to manage deferred apps
      #
      # Usage:
      #   nixpkgs.overlays = [ deferred-apps.overlays.default ];
      #
      #   # Then in your config:
      #   environment.systemPackages = pkgs.deferredApps.mkDeferredApps [ "spotify" ];
      #
      overlays = {
        deferredApps = final: _prev: {
          deferredApps = mkLib final;
          deferred-apps = final.callPackage ./cli { };
        };
        default = self.overlays.deferredApps;
      };

      # =======================================================================
      # Packages
      # =======================================================================
      # The command to see and manage deferred apps, see docs/cli.md
      #
      #   nix run github:WitteShadovv/deferred-apps#deferred-apps -- status
      #
      packages = forAllSystems (system: {
        deferred-apps = nixpkgs.legacyPackages.${system}.callPackage ./cli { };
      });

      # =======================================================================
      # Library
      # =======================================================================
      # Direct access to the deferred-apps functions per system
      #
      # Usage in nix repl or expressions:
      #   deferred-apps.lib.x86_64-linux.mkDeferredApp { pname = "spotify"; }
      #
      lib = forAllSystems (system: mkLib nixpkgs.legacyPackages.${system});

      # =======================================================================
      # Development
      # =======================================================================
      # `nix fmt` formats every Nix file in the repository.
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);

      # Development shells for local development and CI
      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          # What the recipes in the justfile need
          tools = with pkgs; [
            actionlint
            deadnix
            jq
            just
            nixfmt
            python3
            ruff
            shellcheck
            statix
            zizmor
          ];
        in
        {
          default = pkgs.mkShell {
            name = "deferred-apps-dev";
            packages = tools ++ [ pkgs.nix-diff ];
            shellHook = ''
              echo "deferred-apps development shell"
              just --list
            '';
          };

          # For scripts and CI: the same tools, no greeting
          ci = pkgs.mkShell {
            name = "deferred-apps-ci";
            packages = tools;
          };
        }
      );

      # Comprehensive test suite
      # Run with: nix flake check
      # See tests/default.nix for full documentation of test cases
      checks = forAllSystems (
        system:
        import ./tests {
          pkgs = nixpkgs.legacyPackages.${system};
          inherit lib self system;
        }
      );

      # NixOS VM tests: slow and need KVM, so they are not in `checks`.
      # `nix flake check` does not build legacyPackages.
      # Run with: nix build .#vmTests.first-launch -L
      legacyPackages = forAllSystems (system: {
        vmTests = import ./tests/vm {
          pkgs = nixpkgs.legacyPackages.${system};
          inherit self;
        };
      });
    };
}
