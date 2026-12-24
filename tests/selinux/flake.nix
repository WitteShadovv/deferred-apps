{
  description = "deferred-apps on an enforcing nixos-selinux machine (VM test)";

  # A flake of its own, so that nixos-selinux and Fedora's policy sources do not
  # end up in the lock files of deferred-apps' users. The workflow `SELinux` runs it
  # weekly. By hand (needs KVM):
  #
  #   nix build ./tests/selinux -L
  #
  # It uses nixos-selinux's own test files, which are no stable interface: change
  # the revision deliberately.
  inputs.nixos-selinux.url = "github:WitteShadovv/nixos-selinux/6734670dea08e6587477c1877d21d7b0e24e3fd9";

  outputs =
    { self, nixos-selinux }:
    let
      system = "x86_64-linux";
      inherit (nixos-selinux.inputs) nixpkgs;
      pkgs = nixpkgs.legacyPackages.${system};
      # The whole repository, not just this directory
      deferred-apps = ../..;
      lab = import "${nixos-selinux}/tests/lib.nix" {
        inherit pkgs nixpkgs;
        module = nixos-selinux.nixosModules.default;
      };
    in
    {
      packages.${system}.default = import ./test.nix {
        inherit
          pkgs
          lab
          nixos-selinux
          deferred-apps
          ;
      };
      checks.${system}.default = self.packages.${system}.default;
    };
}
