# Where the modules keep the .drv files of `keepDrv`
#
# Only the system itself may refer to them. If /etc or the profile does, nothing can
# export their closure, for example nixos-selinux: Nix then wants all that the .drv
# files build. These checks read .drv files, so no system is built.
{
  pkgs,
  lib,
  self,
  helpers,
}:

let
  inherit (helpers) evalModule mkCheck;

  homeManagerSource = builtins.fetchTarball {
    url = "https://github.com/nix-community/home-manager/archive/${pkgs.home-manager.src.rev}.tar.gz";
    sha256 = pkgs.home-manager.src.outputHash;
  };

  mkApp =
    name:
    let
      app = pkgs.runCommand "${name}-1.0" {
        pname = name;
        # Nobody has built it, like most of what an unfree app is built from
        source = pkgs.runCommand "${name}-source" { } "echo ${name} > $out";
        meta.mainProgram = name;
      } "mkdir -p $out/bin; cp $source $out/bin/${name}";
    in
    # Afterwards, because nixpkgs would refuse it here
    app
    // {
      meta = app.meta // {
        license = lib.licenses.unfree;
      };
    };
  one = mkApp "recipe-one";
  two = mkApp "recipe-two";
  free = pkgs.hello;

  plain = builtins.unsafeDiscardStringContext;
  recipeOf = drv: builtins.unsafeDiscardOutputDependency drv.drvPath;
  recipes = map recipeOf [
    one
    two
  ];
  sorted = lib.sort lib.lessThan;
  same = a: b: sorted (map plain a) == sorted (map plain b);

  # `kept` refers to both recipes itself, and nothing that `exported` is built from does
  mkRecipeCheck =
    name:
    { kept, exported }:
    pkgs.runCommand "check-${name}"
      {
        nativeBuildInputs = [ pkgs.python3 ];
        kept = recipeOf kept;
        exported = map recipeOf exported;
        apps = map plain recipes;
      }
      ''
        cat > check.py <<'EOF'
        import ast, os, sys

        def inputs(path):
            with open(path) as file:
                fields = ast.literal_eval(file.read().removeprefix("Derive"))
            return [drv for drv, _ in fields[1]], set(fields[2])

        apps = set(os.environ["apps"].split())
        missing = apps - inputs(os.environ["kept"])[1]
        if missing:
            sys.exit(f"FAIL: nothing keeps {missing}")
        todo = os.environ["exported"].split()
        seen = set(todo)
        while todo:
            path = todo.pop()
            drvs, sources = inputs(path)
            if apps & sources:
                sys.exit(f"FAIL: {path} refers to {apps & sources}")
            new = set(drvs) - seen
            seen |= new
            todo += new
        print(f"{len(seen)} files are without a recipe")
        EOF
        python3 check.py
        touch $out
      '';

  nixos = config: (evalModule config).config;
  exportedBy = config: [
    config.system.build.etc
    config.system.path
  ];

  system = nixos {
    programs.deferredApps = {
      enable = true;
      packages = [
        one
        free
      ];
      paths.folder = two;
    };
  };

  user = {
    imports = [ self.homeManagerModules.default ];
    home.stateVersion = "25.11";
    manual.manpages.enable = false;
    programs.man.enable = false;
    programs.deferredApps = {
      enable = true;
      packages = [
        one
        free
      ];
    };
    specialisation.more.configuration.programs.deferredApps.packages = [ two ];
  };
  withUser = {
    imports = [ "${homeManagerSource}/nixos" ];
    users.users.alice.isNormalUser = true;
    home-manager = {
      useGlobalPkgs = true;
      users.alice = user;
    };
  };
in
{
  keep-recipes-nixos = mkRecipeCheck "keep-recipes-nixos" {
    kept = system.system.build.toplevel;
    exported = exportedBy system;
  };

  # The NixOS module is there, but not enabled
  keep-recipes-nixos-home =
    let
      config = nixos withUser;
    in
    mkRecipeCheck "keep-recipes-nixos-home" {
      kept = config.system.build.toplevel;
      exported = exportedBy config ++ [ config.home-manager.users.alice.home.activationPackage ];
    };

  # Without the NixOS module, only the generation can keep them. Not in a VM, see below.
  keep-recipes-home-alone =
    let
      inherit
        (lib.nixosSystem {
          modules = [
            withUser
            {
              nixpkgs = { inherit pkgs; };
              boot.isContainer = true;
              system.stateVersion = "25.11";
            }
          ];
        })
        config
        ;
    in
    mkCheck "keep-recipes-home-alone" (
      same config.home-manager.users.alice.home.extraDependencies [ (recipeOf one) ]
      && (
        let
          inherit (config.virtualisation.vmVariant.home-manager.users.alice) home programs;
        in
        home.extraDependencies == [ ]
        && !builtins.hasContext programs.deferredApps.launchers.recipe-one.wrapperScript.text
      )
    );

  keep-recipes-home =
    let
      inherit
        (import "${homeManagerSource}/modules" {
          inherit pkgs;
          # NixOS does not know this user, whatever it has
          extraSpecialArgs.osConfig = system;
          configuration = {
            imports = [ user ];
            home = {
              username = "testuser";
              homeDirectory = "/home/testuser";
            };
            programs.deferredApps.packages = [ two ];
          };
        })
        config
        ;
    in
    mkRecipeCheck "keep-recipes-home" {
      kept = config.home.activationPackage;
      exported = [ config.home.path ];
    };

  # `nixos-rebuild build-vm` exports the whole system
  keep-recipes-vm = mkCheck "keep-recipes-vm" (
    same system.system.extraDependencies recipes
    && system.virtualisation.vmVariant.system.extraDependencies == [ ]
  );

  # `launchers` also exist without `enable`. Then only they can keep a recipe.
  keep-recipes-disabled =
    let
      launcherOf = config: config.programs.deferredApps.launchers.recipe-one.wrapperScript.text;
      disabled = nixos { programs.deferredApps.packages = [ one ]; };
    in
    mkCheck "keep-recipes-disabled" (
      builtins.hasContext (launcherOf disabled)
      && disabled.system.extraDependencies == [ ]
      && !builtins.hasContext (launcherOf system)
    );

  # What nixos-selinux does with the whole system
  keep-recipes-export =
    let
      closure = pkgs.closureInfo {
        rootPaths = lib.filter (
          package: lib.hasPrefix "deferred-" (package.name or "")
        ) system.environment.systemPackages;
      };
    in
    pkgs.runCommand "check-keep-recipes-export" { } ''
      grep -q deferred-recipe-one ${closure}/store-paths
      ! grep '[.]drv$' ${closure}/store-paths
      touch $out
    '';
}
