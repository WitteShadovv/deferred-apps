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
      #           allowUnfree = true;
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

        # Trial: search for an app, download it and start it, see get-apps/README.md
        get-apps = nixpkgs.legacyPackages.${system}.callPackage ./get-apps { };
      });

      # =======================================================================
      # Apps
      # =======================================================================
      # What deferring the installed apps of this computer would free. Does not
      # need the module and changes nothing, see docs/cli.md
      #
      #   nix run github:WitteShadovv/deferred-apps#savings
      #
      apps = forAllSystems (system: {
        savings = {
          type = "app";
          program = "${nixpkgs.legacyPackages.${system}.writeShellScript "deferred-apps-savings" ''
            exec ${self.packages.${system}.deferred-apps}/bin/deferred-apps savings "$@"
          ''}";
          meta.description = "Show what deferring the installed apps would free";
        };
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
      # Templates
      # =======================================================================
      # Usage: nix flake init -t github:WitteShadovv/deferred-apps#nixos
      # See templates/README.md
      #
      templates = {
        add = {
          path = ./templates/add;
          description = "Add deferred apps to an existing NixOS or Home Manager flake";
          welcomeText = ''
            Added `deferred-apps.nix`. Now change your `flake.nix` in three places:

            1. In `inputs`:

                    deferred-apps = {
                      url = "github:WitteShadovv/deferred-apps/v0.5.0";
                      inputs.nixpkgs.follows = "nixpkgs";
                    };

            2. Add `deferred-apps` to the arguments of `outputs`.

            3. In `modules` (with Home Manager: `homeManagerModules`):

                    deferred-apps.nixosModules.default
                    ./deferred-apps.nix

            Edit the app list in `deferred-apps.nix` and rebuild.

            If you have no flake yet, use the template `#nixos` or `#home-manager`.
          '';
        };
        nixos = {
          path = ./templates/nixos;
          description = "NixOS flake with deferred apps, for your existing configuration.nix";
          welcomeText = ''
            1. Copy your configuration over the placeholder:

                    cp /etc/nixos/configuration.nix /etc/nixos/hardware-configuration.nix .

            2. The template follows nixos-unstable. If you are on a stable release, change the
               `nixpkgs` input in `flake.nix`. Otherwise your whole system moves to unstable.

            3. Replace `myhost` in `flake.nix` and edit the app list in `deferred-apps.nix`.

            4. Run `sudo nixos-rebuild switch --flake .#myhost`.

            In a Git repository, run `git add` on the copied files first.
          '';
        };
        home-manager = {
          path = ./templates/home-manager;
          description = "Standalone Home Manager flake with deferred apps";
          welcomeText = ''
            1. Replace `myuser` in `flake.nix` and `home.nix`, or copy your own `home.nix` here.

            2. The template follows nixos-unstable. If you are on a stable release, change the
               `nixpkgs` and `home-manager` inputs in `flake.nix`.

            3. Edit the app list in `deferred-apps.nix`.

            4. If flakes are not enabled, run this in the same terminal:

                    export NIX_CONFIG="extra-experimental-features = nix-command flakes"

            5. Run `nix run github:nix-community/home-manager -- switch --flake .#myuser`.

            Outside NixOS, read the comment about menu entries in `home.nix`.
          '';
        };
        default = self.templates.add;
      };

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
        // {
          get-apps = self.packages.${system}.get-apps;
          get-apps-unit-tests = self.packages.${system}.get-apps.tests.unit;
          get-apps-installed = self.packages.${system}.get-apps.tests.installed;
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
