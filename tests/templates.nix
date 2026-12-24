# Flake template and example tests
#
# Evaluates the files in ./templates and ./examples with this version of the
# modules. Home Manager is not an input of this flake, so it is replaced by a stub.
# scripts/check-templates.sh runs `nix flake init` and the real Home Manager.
#
{
  pkgs,
  lib,
  self,
  system,
  helpers,
}:

let
  inherit (helpers) mkCheck minimalNixosConfig;
  inherit (self.inputs) nixpkgs;

  wrappersOf = builtins.filter (p: lib.hasPrefix "deferred-" (p.name or ""));

  # Names of the wrappers, after evaluating each of them completely
  wrapperNames =
    packages:
    lib.sort lib.lessThan (map (p: builtins.seq p.drvPath (lib.getName p)) (wrappersOf packages));

  homeManagerStub.lib.homeManagerConfiguration =
    { pkgs, modules }:
    lib.evalModules {
      specialArgs = { inherit pkgs; };
      modules = modules ++ [
        {
          options.home = lib.mkOption {
            type = lib.types.submodule {
              freeformType = lib.types.attrsOf lib.types.anything;
              options.packages = lib.mkOption { type = lib.types.listOf lib.types.package; };
            };
          };
          options.programs.home-manager.enable = lib.mkEnableOption "Home Manager";
        }
      ];
    };

  nixosTemplate =
    ((import ../templates/nixos/flake.nix).outputs {
      inherit nixpkgs;
      deferred-apps = self;
    }).nixosConfigurations.myhost;

  homeTemplate =
    ((import ../templates/home-manager/flake.nix).outputs {
      inherit nixpkgs;
      home-manager = homeManagerStub;
      deferred-apps = self;
    }).homeConfigurations.myuser;

  templateWrappers = [
    "deferred-blender"
    "deferred-gimp"
    "deferred-obs-studio"
  ];

  examplePackages =
    module:
    (lib.nixosSystem {
      specialArgs.inputs.nixpkgs-unstable = nixpkgs;
      modules = [
        self.nixosModules.default
        minimalNixosConfig
        { nixpkgs.hostPlatform = system; }
        module
      ];
    }).config.environment.systemPackages;

  evalExample = module: wrapperNames (examplePackages module);

  release =
    file: builtins.match ".*github:WitteShadovv/deferred-apps/(v[0-9.]+)\".*" (builtins.readFile file);
in
{
  template-nixos = mkCheck "template-nixos" (
    wrapperNames nixosTemplate.config.environment.systemPackages == templateWrappers
  );

  # The placeholder has no file systems, so nobody may switch to it by accident
  template-nixos-placeholder-stops = mkCheck "template-nixos-placeholder-stops" (
    lib.any (
      a: !a.assertion && lib.hasInfix "still the placeholder" a.message
    ) nixosTemplate.config.assertions
  );

  template-home-manager = mkCheck "template-home-manager" (
    wrapperNames homeTemplate.config.home.packages == templateWrappers
  );

  # One list to maintain: the file is the same in all templates
  template-same-app-file = mkCheck "template-same-app-file" (
    lib.all
      (
        t:
        builtins.readFile (../templates + "/${t}/deferred-apps.nix")
        == builtins.readFile ../templates/add/deferred-apps.nix
      )
      [
        "nixos"
        "home-manager"
      ]
  );

  template-same-release = mkCheck "template-same-release" (
    let
      nixos = release ../templates/nixos/flake.nix;
    in
    nixos != null && nixos == release ../templates/home-manager/flake.nix
  );

  example-occasional-apps = mkCheck "example-occasional-apps" (
    evalExample ../examples/occasional-apps.nix == [
      "deferred-blender"
      "deferred-gimp"
      "deferred-kicad"
      "deferred-libreoffice"
    ]
  );

  example-several-machines = mkCheck "example-several-machines" (
    evalExample (
      import ../examples/several-machines.nix [
        "blender"
        "audacity"
      ]
    ) == [
      "deferred-gimp"
      "deferred-inkscape"
      "deferred-libreoffice"
    ]
  );

  example-stable-system-newer-app = mkCheck "example-stable-system-newer-app" (
    evalExample ../examples/stable-system-newer-app.nix == [
      "deferred-blender"
      "deferred-gimp"
    ]
  );

  example-several-commands = pkgs.symlinkJoin {
    name = "check-example-several-commands";
    paths = wrappersOf (examplePackages ../examples/several-commands.nix);
    postBuild = ''
      for command in adb fastboot; do
        test -L "$out/bin/$command" || { echo "FAIL: $command missing"; exit 1; }
      done
    '';
  };
}
// lib.optionalAttrs (system == "x86_64-linux") {
  # Spotify has no package for aarch64-linux
  example-unfree-apps = mkCheck "example-unfree-apps" (
    evalExample ../examples/unfree-apps.nix == [
      "deferred-discord"
      "deferred-spotify"
    ]
  );
}
