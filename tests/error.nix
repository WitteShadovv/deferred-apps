# Error tests
#
# What the errors of mkDeferredApp say. Nix code cannot read the text of an error, so
# this runs Nix. See app-set-error-texts for the errors of the modules.
#
{ pkgs, self }:

{
  error-texts = pkgs.runCommand "check-error-texts" { nativeBuildInputs = [ pkgs.nix ]; } ''
    export HOME="$PWD" NIX_STATE_DIR="$PWD/state" NIX_LOG_DIR="$PWD/log" NIX_CONF_DIR="$PWD"
    cat > eval.nix <<'EOF'
    argsFor:
    let
      pkgs = import ${self.inputs.nixpkgs} {
        system = "${pkgs.stdenv.hostPlatform.system}";
        config = { };
      };
      inherit (import ${self}/package.nix { inherit pkgs; inherit (pkgs) lib; }) mkDeferredApp;
    in
    (mkDeferredApp (argsFor pkgs)).drvPath
    EOF

    # Usage: stops_with <arguments of mkDeferredApp> <text of the error>
    stops_with() {
      if nix-instantiate --eval --strict -E "import ./eval.nix (pkgs: { $1 })" > out 2> error; then
        echo "FAIL: no error for: $1"
        exit 1
      fi
      grep -qF -- "$2" error || { echo "FAIL: no '$2' for '$1' in:"; cat error; exit 1; }
    }
    nix-instantiate --eval --strict -E 'import ./eval.nix (pkgs: { pname = "hello"; })'

    # Names
    stops_with 'pname = "";' "pname cannot be empty"
    stops_with 'pname = "foo/bar";' "pname cannot contain '/'"
    stops_with 'pname = "foo bar";' "pname cannot contain spaces"
    stops_with 'pname = ".hidden";' "pname cannot start with '.'"
    stops_with 'pname = "-invalid";' "pname segment cannot start with '-'"
    stops_with 'pname = "python313Packages.-invalid";' "pname segment cannot start with '-'"
    stops_with 'pname = "python313Packages..numpy";' "pname segment cannot be empty"
    stops_with 'pname = "python313Packages.numpy.";' "pname cannot end with '.'"
    stops_with 'package = pkgs.hello; pnameOverride = "foo/bar";' "pname cannot contain '/'"
    stops_with 'pname = "hello"; desktopId = "../evil";' "desktopId must be a file name"
    stops_with 'pname = "hello"; desktopId = "my hello";' "desktopId must be a file name"

    # Not a package
    for name in does-not-exist-12345 python313Packages.doesNotExist12345 doesNotExist12345.some; do
      stops_with "pname = \"$name\";" "Package '$name' not found in nixpkgs"
    done
    stops_with 'pname = "kdePackages";' "'kdePackages' in nixpkgs is not a package"
    stops_with 'pname = "kdePackages"; exe = "kate";' "'kdePackages' in nixpkgs is not a package"

    # Name or package
    stops_with "" "Must provide either 'pname' or 'package'"
    stops_with 'pname = "hello"; package = pkgs.hello;' "Cannot provide both 'pname' and 'package'"
    # The launcher looks the app up by its name
    stops_with 'pname = "hello"; pnameOverride = "cowsay";' "'pnameOverride' only works with 'package'"
    # Nix only knows the store path of a content-addressed package after the build. Before,
    # it has a placeholder like this one.
    stops_with 'package = let
        out = pkgs.hello // { outPath = "/1flkvin5jk3wlymgxdq1g3dv2vygywaza3kz397acjrph065fxj8"; };
      in out // { inherit out; };' "'hello' is content-addressed"
    touch $out
  '';
}
