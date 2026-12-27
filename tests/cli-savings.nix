# Tests of "deferred-apps savings" (../cli)
#
# A real Nix answers from a database that knows the small packages below. The
# commands in front of it add what such a database cannot have: signatures, the
# recipe of a package, nixpkgs and binary caches.
#
{
  pkgs,
  self,
  system,
  helpers,
}:

let
  inherit (pkgs) lib;
  inherit (helpers) mkCheck;

  cli = pkgs.callPackage ../cli { };

  # A package of about this many KiB that needs `needs`
  mkFixture =
    name:
    {
      size ? 1,
      entry ? null,
      needs ? [ ],
      extra ? "",
      outputs ? [ "out" ],
    }:
    pkgs.runCommandLocal name { inherit outputs; } ''
      mkdir -p "$out/share"
      head -c ${toString (size * 1024)} /dev/zero > "$out/share/${name}.data"
      echo ${toString needs} > "$out/share/${name}.needs"
      ${lib.optionalString (entry != null) ''
        mkdir -p "$out/share/applications"
        printf '[Desktop Entry]\nType=Application\nName=x\n%s\n' ${lib.escapeShellArg entry} \
          > "$out/share/applications/${lib.getName name}.desktop"
      ''}
      ${extra}
    '';

  shared = mkFixture "shared-1.0" { size = 4096; };
  library = mkFixture "library-1.0" { size = 2048; };

  # The menu entry is in the package that the wrapper wraps
  big-unwrapped = mkFixture "big-unwrapped-1.0" {
    size = 3072;
    needs = [
      shared
      library
    ];
    extra = ''
      mkdir "$out/share/applications"
      printf '[Desktop Entry]\nType=Application\n' > "$out/share/applications/org.big.desktop"
    '';
  };
  big = mkFixture "big-1.0" {
    outputs = [
      "out"
      "terminfo"
    ];
    extra = ''
      ln -s ${big-unwrapped}/share/applications "$out/share/applications"
      mkdir -p "$terminfo/share/terminfo"
      echo ${library} > "$terminfo/share/terminfo/big"
    '';
  };
  twin = mkFixture "twin-2.0" {
    size = 1024;
    entry = "";
    needs = [ shared ];
  };
  small = mkFixture "small-1.0" { entry = ""; };
  # A setting refers to it, so it stays without its menu entry
  held = mkFixture "held-1.0" {
    size = 2048;
    entry = "";
  };
  # Built on this computer
  vendor = mkFixture "vendor-1.0" {
    size = 11 * 1024;
    entry = "";
  };
  driver = mkFixture "driver-1.0" {
    size = 1024;
    entry = "";
    extra = ''mkdir -p "$out/lib/udev/rules.d"'';
  };
  hidden = mkFixture "hidden-1.0" {
    size = 2048;
    entry = "NoDisplay=true";
  };
  launcher = mkFixture "deferred-other" { entry = ""; };

  apps = [
    big
    big.terminfo
    twin
    small
    held
    vendor
    driver
    hidden
    launcher
  ];

  # Like standalone Home Manager installs apps: a profile in a profile, and a
  # generation with settings
  mkHome = packages: rec {
    path = pkgs.buildEnv {
      name = "home-manager-path";
      paths = packages;
    };
    profile = pkgs.buildEnv {
      name = "profile";
      paths = [ path ];
    };
    index = pkgs.writeText "man-paths" (toString packages);
    generation = pkgs.runCommandLocal "home-manager-generation" { } ''
      mkdir "$out"
      ln -s ${path} "$out/home-path"
      ln -s ${index} "$out/index"
      echo "setting = ${held}/share" > "$out/config"
    '';
  };
  home = mkHome apps;
  without = removed: mkHome (lib.subtractLists removed apps);

  # What is really gone after these apps have been removed from the configuration
  homes = {
    BIG = without [
      big
      big.terminfo
    ];
    TWIN = without [ twin ];
    BOTH = without [
      big
      big.terminfo
      twin
    ];
  };

  mkSavingsCheck =
    name: script:
    pkgs.runCommand "check-${name}"
      (
        {
          nativeBuildInputs = [
            cli
            pkgs.nix
            pkgs.jq
          ];
          inherit (home) profile generation;
          vendor = vendor.outPath;
        }
        // lib.mapAttrs (_: h: "${h.profile} ${h.generation}") homes
      )
      ''
        fail() {
          echo "FAIL: $1"
          for log in calls stdout stderr; do
            echo "--- $log"
            cat -v "$log" 2>/dev/null || true
          done
          exit 1
        }
        export HOME="$PWD/home" USER=nobody-here CALLS="$PWD/calls" STATE="$PWD/fakes"
        export NIX_STATE_DIR="$PWD/nix-state" NIX_LOG_DIR="$PWD/nix-log" NIX_CONF_DIR="$PWD/conf"
        unset XDG_STATE_HOME
        mkdir -p "$HOME/.local/state/home-manager/gcroots" "$NIX_CONF_DIR" fakes
        echo "experimental-features =" > "$NIX_CONF_DIR/nix.conf"
        nix-store --load-db < ${
          pkgs.closureInfo {
            rootPaths = [
              home.profile
              home.generation
            ]
            ++ lib.concatMap (h: [
              h.profile
              h.generation
            ]) (lib.attrValues homes);
          }
        }/registration
        ln -s "$profile" "$HOME/.nix-profile"
        ln -s "$generation" "$HOME/.local/state/home-manager/gcroots/current-home"

        cat > fakes/nix <<FAKE
        #!$BASH
        echo "nix \$*" >> "\$CALLS"
        case "\$1" in
          path-info)
            [ -z "\''${OLD_NIX:-}" ] || [ "\$3" != --json-format ] || { echo "error: unrecognised flag" >&2; exit 1; }
            $(command -v nix) "\$@" | jq 'with_entries(
              if .key | test("-big-1.0") then .value.deriver = "/nix/store/${
                lib.fixedWidthString 32 "0" "1"
              }-big.drv" else . end
              | if .key | test("-vendor-") then .value.ultimate = true
                elif .key | test("-twin-") then .
                else .value.signatures = ["cache-1:x"] end)
              | if env.OLD_NIX then to_entries | map({ path: .key } + .value) else . end' ;;
          eval) cat "\$STATE/eval.json" ;;
          config) echo '{"substituters":{"value":["https://user:secret@cache.example"]}}' ;;
          *) exit 1 ;;
        esac
        FAKE
        cat > fakes/nix-store <<FAKE
        #!$BASH
        echo "nix-store \$*" >> "\$CALLS"
        [ -z "\''${FAKE_OFFLINE:-}" ] || { echo "error: no network for 'https://user:secret@cache.example/nar'" >&2; exit 1; }
        for path in "\$@"; do
          case "\$path" in *-twin-*) echo "\$path" ;; esac
        done
        FAKE
        chmod +x fakes/*

        # Bytes in the store without these paths, counted by Nix itself
        gone() {
          nix-store -qR "$profile" "$generation" | sort -u > before
          nix-store -qR $1 | sort -u > after
          comm -23 before after | grep -v -e -home-manager- -e -profile -e -man-paths |
            xargs nix-store -q --size | jq -s add
        }
        gone "$BIG" > big; gone "$TWIN" > twin; gone "$BOTH" > both

        run() {
          status=0
          : > calls
          PATH="$PWD/fakes:$PATH" deferred-apps savings "$@" > stdout 2> stderr < /dev/null || status=$?
        }
        expect() { [ "$status" = "$1" ] || fail "expected exit status $1, got $status"; }
        json() { jq -e "$1" stdout > /dev/null || fail "JSON: $1"; }
        ${script}
        touch "$out"
      '';
in
{
  cli-savings = mkSavingsCheck "cli-savings" ''
    run --min-size 1 --json
    expect 0
    json '.schema == 1 and .deferredApps == 1'
    json '[.apps[].name] | sort == ["big", "driver", "held", "small", "twin", "vendor"]'
    json '.apps | map({ key: .name, value: .verdict }) | from_entries == {
      big: "defer", twin: "defer", small: "small", held: "needed",
      vendor: "not-cached", driver: "integration" }'
    json '.apps[] | select(.name == "big") | .desktopIds == ["org.big.desktop"] and .profiles == ["user"]'
    json '.apps[] | select(.name == "held") | .freedSize == 0 and .neededBy == ["home-manager-generation"]'
    json '.apps[0] | keys == ["attr", "desktopIds", "freedSize", "name", "neededBy", "profiles",
      "reason", "source", "storePath", "unfree", "verdict"]'

    # The same as removing them from the configuration, also what only both share
    [ "$(jq '.apps[] | select(.name == "big").freedSize' stdout)" = "$(cat big)" ] || fail "big"
    [ "$(jq '.apps[] | select(.name == "twin").freedSize' stdout)" = "$(cat twin)" ] || fail "twin"
    [ "$(jq .chosenFreedSize stdout)" = "$(cat both)" ] || fail "both"
    [ "$(cat both)" -gt "$(($(cat big) + $(cat twin) + 4000000))" ] || fail "no shared library"
    json '.worthIt and .chosen == ["big", "twin"]'

    # Nothing is asked over the network, and the store is only read
    ! grep -q -- "nix-store\|--store" calls || fail "used the network"
    grep "^nix eval" calls | grep -q -- "--offline" || fail "the lookup must be offline"

    cp stdout new
    OLD_NIX=1 run --min-size 1 --json
    expect 0
    cmp stdout new || fail "output of an older Nix"
  '';

  cli-savings-text = mkSavingsCheck "cli-savings-text" ''
    run --min-size 1
    expect 0
    grep -Eq '^big +5\.[0-9] MiB +defer if you rarely open it$' stdout || fail "big"
    grep -Eq '^vendor +11\.[0-9] MiB +keep, no binary cache has it$' stdout || fail "vendor"
    ! grep -q "^small\|^held" stdout || fail "small apps are listed"
    grep -q "^2 other app(s) would free less than 1 MiB each" stdout || fail "no hint at small apps"
    grep -q "^Deferring 2 large apps frees 1[0-9.]* MiB together" stdout || fail "together"
    grep -q "does not know how often you open" stdout || fail "says nothing about usage"
    grep -qF "      big # check this name" stdout || fail "configuration"
    ! grep -q "      vendor" stdout || fail "vendor should not be suggested"
    run --min-size 1 --all
    grep -Eq '^held +0 B +keep, stays on the disk because of home-manager-generation$' stdout || fail "held"

    # Names from the nixpkgs of the computer
    echo '{"big":[{"attr":"kdePackages.big","unfree":false}],"twin":[{"attr":"twin","unfree":true}]}' \
      > fakes/eval.json
    run --min-size 1
    grep -qxF "      kdePackages.big" stdout || fail "attribute"
    grep -Eq "^twin .* keep, unfree, no binary cache has it" stdout || fail "unfree"
    echo '{"big":[{"attr":"x; evil","unfree":false}]}' > fakes/eval.json
    run --min-size 1
    ! grep -q evil stdout || fail "attribute is not checked"

    # Apps by name or by menu entry, whatever their size
    run org.big small
    expect 0
    grep -q "      big" stdout && grep -q "      small" stdout || fail "configuration of named apps"
    grep -q "not worth it" stdout || fail "should be honest"
    run held
    expect 0
    ! grep -q "programs.deferredApps" stdout || fail "held cannot be freed"
    run nope
    expect 3
    run --min-size x
    expect 2

    # Nothing is large
    run
    expect 0
    grep -q "Deferred Apps is not worth it here" stdout || fail "should be honest"
    ! grep -q "programs.deferredApps" stdout || fail "configuration without a use"
    run --json
    json '.worthIt == false and .config == null'
  '';

  cli-savings-cache = mkSavingsCheck "cli-savings-cache" ''
    run --min-size 1 --check-cache --json
    expect 0
    grep -q -- "nix-store --store https://user:secret@cache.example --check-validity" calls || fail "cache was not asked"
    # vendor is in the cache after all, twin is not, but that is a small build
    json '.apps | map({ key: .name, value: .source }) | from_entries | .vendor == "cache" and .twin == "local"'
    json '.apps[] | select(.name == "vendor") | .verdict == "defer"'

    FAKE_OFFLINE=1 run --min-size 1 --check-cache
    expect 1
    grep -q "https://cache.example: error: no network for 'https://cache.example/nar'" stderr || fail "reason"
    ! grep -q secret stdout stderr || fail "secret in the output"
  '';

  # The names of apps in nixpkgs, evaluated by a real Nix
  cli-savings-names =
    pkgs.runCommand "check-cli-savings-names"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.python3
        ];
      }
      ''
        export HOME="$PWD" NIX_STATE_DIR="$PWD/state" NIX_REMOTE=dummy://
        cat > names.py <<'EOF'
        import importlib.machinery, subprocess, sys, types
        loader = importlib.machinery.SourceFileLoader("cli", sys.argv[1])
        cli = types.ModuleType("cli")
        sys.modules["cli"] = cli
        loader.exec_module(cli)

        PACKAGES = """{
          lib = import ${pkgs.path + "/lib"};
          good = { type = "derivation"; pname = "good"; meta.unfree = true; };
          other = { type = "derivation"; pname = "else"; };
          set = { good = 1; };
          function = x: x;
          text = "text";
          removed = throw "removed";
          kdePackages.kate = { type = "derivation"; name = "kate-1.0"; };
        }"""

        class FakeNix:
            def run(self, tool, *args, **options):
                expression = args[args.index("--apply") + 1]
                return subprocess.run(
                    ["nix-instantiate", "--eval", "--strict", "--json", "--expr",
                     f"({expression}) {PACKAGES}"],
                    stdout=subprocess.PIPE, encoding="utf-8")

        names = ["good", "other", "set", "function", "text", "removed", "kate", "missing"]
        apps = [cli.InstalledApp(name, "", set()) for name in names]
        cli.look_up_attributes(FakeNix(), apps)
        found = {app.name: (app.attr, app.unfree) for app in apps if app.attr}
        assert found == {"good": ("good", True), "kate": ("kdePackages.kate", False)}, found
        EOF
        python3 -B names.py ${cli}/bin/deferred-apps
        touch "$out"
      '';

  cli-savings-empty = mkSavingsCheck "cli-savings-empty" ''
    # A home directory that was copied from another computer
    ln -sfn /nix/store/${lib.fixedWidthString 32 "0" "2"}-home-manager-generation \
      "$HOME/.local/state/home-manager/gcroots/current-home"
    run
    expect 0

    rm -r "$HOME"
    run
    expect 1
    grep -q "found neither" stderr || fail "no explanation"
  '';

  cli-savings-app = mkCheck "cli-savings-app" (
    let
      app = self.apps.${system}.savings;
    in
    app.type == "app" && lib.hasInfix "savings" app.program
  );
}
