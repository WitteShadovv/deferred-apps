# Tests of the "deferred-apps" command (../cli)
#
# Most tests run it on fixture manifests with fake `nix` and `nix-store`
# commands. The fakes append their arguments to $CALLS and take their state from
# files, one store path per line:
#   $VALID    paths in the local store
#   $CACHED   paths that a binary cache has
#
# cli-real-nix runs a real Nix on a store of its own, with a binary cache in a
# directory. No test needs a network or the Nix daemon.
#
{ pkgs, helpers }:

let
  inherit (helpers) mkClosureCheck;

  cli = pkgs.callPackage ../cli { };

  hash = lib: lib.fixedWidthString 32 "0";
  storePath = digit: name: "/nix/store/${hash pkgs.lib digit}-${name}";

  paths = {
    ALPHA = storePath "1" "alpha-1.0";
    ALPHA_OLD = storePath "2" "alpha-0.9";
    BETA = storePath "3" "beta-1.0";
    GAMMA = storePath "4" "gamma-1.0";
    GAMMA_MAN = storePath "5" "gamma-1.0-man";
    SHARED = storePath "6" "shared-1.0";
    OTHER = storePath "7" "other-1.0";
  };

  manifest =
    args:
    {
      schema = 1;
      name = "alpha";
      displayName = "Alpha";
      mode = "package";
      outPath = paths.ALPHA;
      drvPath = "/nix/store/${hash pkgs.lib "8"}-alpha-1.0.drv";
      flakeRef = null;
      attr = null;
      exe = "alpha";
      desktopId = "alpha.desktop";
      cliOnly = false;
      gcRoot = false;
    }
    // args;

  gamma = {
    name = "gamma";
    displayName = "Gamma";
    mode = "pname";
    outPath = null;
    drvPath = null;
    flakeRef = "nixpkgs";
    attr = "sets.gamma";
  };

  # builtins.toJSON turns a set with an outPath into just that path
  toManifestJSON =
    set:
    "{${
      pkgs.lib.concatStringsSep "," (
        pkgs.lib.mapAttrsToList (key: value: "${builtins.toJSON key}:${builtins.toJSON value}") set
      )
    }}";

  # A profile with one manifest for each argument
  mkProfile =
    manifests:
    pkgs.linkFarm "cli-test-profile" (
      map (args: {
        name = "share/deferred-apps/apps.d/${args.file or (manifest args).name}.json";
        path = pkgs.writeText "manifest.json" (
          args.text or (toManifestJSON (manifest (removeAttrs args [ "file" ])))
        );
      }) manifests
    );

  # alpha and gamma have gcRoot, beta does not
  profile = mkProfile [
    {
      gcRoot = true;
      updates = "background";
    }
    {
      name = "beta";
      outPath = paths.BETA;
      drvPath = null;
    }
    (gamma // { gcRoot = true; })
  ];

  # A normal install of alpha
  installedAlpha = pkgs.writeTextDir "share/applications/alpha.desktop" ''
    [Desktop Entry]
    Type=Application
    Exec=${pkgs.runtimeShell}
  '';

  # Launchers with menu entries, for `doctor NAME`
  doctorProfile = pkgs.symlinkJoin {
    name = "cli-test-doctor-profile";
    paths = [
      (mkProfile [
        { outPath = builtins.unsafeDiscardStringContext installedAlpha.outPath; }
        {
          name = "a-b";
          desktopId = "a-b.desktop";
        }
        {
          name = "tool";
          desktopId = null;
          cliOnly = true;
        }
      ])
      (pkgs.runCommand "launchers" { } ''
        mkdir -p "$out/share/applications" "$out/libexec"
        for name in alpha a-b; do
          printf '#!/bin/sh\n' > "$out/libexec/deferred-$name"
          chmod +x "$out/libexec/deferred-$name"
          printf '%s\n' "[Desktop Entry]" Type=Application "Exec=$out/libexec/deferred-$name %U" \
            > "$out/share/applications/$name.desktop"
        done
      '')
    ];
  };

  harness = ''
    fail() {
      echo "FAIL: $1"
      for log in "$CALLS" stdout stderr; do
        echo "--- $log"
        cat -v "$log" 2>/dev/null || true
      done
      exit 1
    }
    called() { grep -qF -- "$1" "$CALLS"; }

    export HOME="$PWD/home" CALLS="$PWD/calls" VALID="$PWD/valid" CACHED="$PWD/cached"
    export NIX_STATE_DIR="$PWD/state" USER=tester
    unset XDG_DATA_HOME XDG_STATE_HOME
    ROOTS="$HOME/.local/share/deferred-apps/gcroots"
    mkdir -p "$HOME" "$NIX_STATE_DIR/gcroots/auto" fakes
    touch "$CALLS" "$VALID" "$CACHED"

    cat > fakes/nix-store <<'FAKE'
    echo "nix-store $*" >> "$CALLS"
    root="" mode="" paths=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --version) echo "nix-store (Nix) 2.99"; exit ;;
        --add-root) root="$2"; shift ;;
        --option) copy=1; shift 2 ;;
        --print-invalid|--indirect|-q) ;;
        --dry-run|--size|-qR|--check-validity) mode="$1" ;;
        -r|--realise) mode="''${mode:--r}" ;;
        *) paths+=("$1") ;;
      esac
      shift
    done
    [ -z "''${FAKE_NO_DAEMON:-}" ] || { echo "error: cannot connect to socket" >&2; exit 1; }
    case "$mode" in
      --check-validity)
        for p in "''${paths[@]}"; do grep -qxF "$p" "$VALID" || echo "$p"; done ;;
      -qR)
        printf '%s\n' "''${paths[@]}" "$SHARED"
        # flatnix's recipe mode: the launch command depends on the app
        [ "''${paths[0]}" != "''${LAUNCH-}" ] || echo "$LAUNCHES" ;;
      --size) for p in "''${paths[@]}"; do echo 1048576; done ;;
      --dry-run)
        n=0
        for p in "''${paths[@]}"; do
          grep -qxF "$p" "$VALID" && continue
          if ! grep -qxF "$p" "$CACHED"; then
            printf "don't know how to build these paths:\n  %s\n" "$p" >&2
            exit 0
          fi
          n=$((n + 1))
        done
        echo "these $n paths will be fetched ($n.5 MiB download, $((n * 2)).0 GiB unpacked):" >&2 ;;
      -r)
        n=1
        for p in "''${paths[@]}"; do
          if ! grep -qxF "$p" "$VALID"; then
            [ -n "''${copy:-}" ] || grep -qxF "$p" "$CACHED" || { echo "error: not in a cache" >&2; exit 1; }
            echo "$p" >> "$VALID"
          fi
          if [ -n "$root" ]; then
            link="$root"; [ "$n" = 1 ] || link="$root-$n"
            ln -sfn "$p" "$link"
            ln -sfn "$link" "$NIX_STATE_DIR/gcroots/auto/$(basename "$link")"
            n=$((n + 1))
          fi
          echo "$p"
        done ;;
    esac
    FAKE

    cat > fakes/nix <<'FAKE'
    echo "nix $* [proxy=''${https_proxy:-} unfree=''${NIXPKGS_ALLOW_UNFREE:-}]" >> "$CALLS"
    case "$*" in
      --version) echo "nix (Nix) 2.99" ;;
      "config show --json"*)
        echo '{"substitute":{"value":true},
          "substituters":{"value":["https://user:secret@cache.example/x?token=secret"]}}' ;;
      "store info"*) [ -z "''${FAKE_OFFLINE:-}" ] ;;
      build*)
        if [ -n "''${FAKE_UNFREE:-}" ] && [ -z "''${NIXPKGS_ALLOW_UNFREE:-}" ]; then
          echo 'error: unfree, set NIXPKGS_ALLOW_UNFREE=1' >&2; exit 1
        fi
        [ -z "''${FAKE_EVAL_FAIL:-}" ] || { printf 'error:\n  error: no \033]0;evil\007flake\n' >&2; exit 1; }
        case "$*" in
          *--dry-run*)
            printf '[{"drvPath":"%s","outputs":{"man":"%s","out":"%s"}}]\n' \
              "/nix/store/00000000000000000000000000000009-gamma.drv" "$GAMMA_MAN" "$GAMMA" ;;
          *) printf '%s\n' "$GAMMA" "$GAMMA_MAN" | tee -a "$VALID" ;;
        esac ;;
    esac
    FAKE
    for fake in fakes/*; do
      { echo "#!$BASH"; cat "$fake"; } > tmp-fake
      cat tmp-fake > "$fake"
      chmod +x "$fake"
    done
    export PATH="$PWD/fakes:$PATH"

    # The exit status ends up in $status
    run() {
      status=0
      : > "$CALLS"
      deferred-apps "$@" > stdout 2> stderr < /dev/null || status=$?
    }
    expect() { [ "$status" = "$1" ] || fail "expected exit status $1, got $status"; }
    json() { jq -e "$1" stdout > /dev/null || fail "JSON: $1"; }
    # A GC root like Nix makes it
    root() {
      mkdir -p "$ROOTS"
      ln -sfn "$2" "$ROOTS/$1"
      ln -sfn "$ROOTS/$1" "$NIX_STATE_DIR/gcroots/auto/$1"
    }
  '';

  mkCliCheck =
    name:
    {
      profiles ? [ profile ],
      packages ? [ ],
      env ? { },
    }:
    script:
    pkgs.runCommand "check-${name}"
      (
        paths
        // env
        // {
          nativeBuildInputs = [
            cli
            pkgs.jq
          ]
          ++ packages;
        }
      )
      ''
        ${harness}
        export XDG_DATA_DIRS="${pkgs.lib.concatMapStringsSep ":" (p: "${p}/share") profiles}"
        ${script}
        touch "$out"
      '';
in
{
  cli-lint =
    mkCliCheck "cli-lint"
      {
        packages = [
          pkgs.python3Packages.pyflakes
          pkgs.shellcheck-minimal
          pkgs.zsh
          pkgs.fish
        ];
      }
      ''
        pyflakes ${cli}/libexec/deferred-apps/*.py
        completion=${cli}/share/bash-completion/completions/deferred-apps
        shellcheck "$completion"
        zsh -n ${cli}/share/zsh/site-functions/_deferred-apps
        fish --no-execute ${cli}/share/fish/vendor_completions.d/deferred-apps.fish
        # The commands of the app search do not take another command
        for words in "" "search " "run " "open "; do
          fish --no-config -c 'source $argv[1]; complete --do-complete "deferred-apps $argv[2]"' \
            ${cli}/share/fish/vendor_completions.d/deferred-apps.fish "$words" > offered
          if [ -z "$words" ]; then
            grep -q "^fetch" offered || fail "fish offers no commands"
          else
            [ ! -s offered ] || fail "fish offers this after $words: $(cat offered)"
          fi
        done

        complete() { :; } # the bash of the build sandbox does not have it
        compgen() { printf '%s\n' $2 | grep -- "^$4"; }
        . "$completion"
        for command in fetch sandbox doctor; do
          COMP_WORDS=(deferred-apps "$command" al) COMP_CWORD=2
          _deferred_apps
          [ "''${COMPREPLY[*]}" = alpha ] || fail "bash completion of $command: ''${COMPREPLY[*]}"
        done
        COMP_WORDS=(deferred-apps sandbox alpha o) COMP_CWORD=3
        _deferred_apps
        [ "''${COMPREPLY[*]}" = "on off" ] || fail "bash completion of an answer: ''${COMPREPLY[*]}"

        run --help
        expect 0
        for command in status size savings fetch stop sandbox clean rescue doctor; do
          grep -q "$command" stdout || fail "$command is not in --help"
          deferred-apps "$command" --help > /dev/null
        done
        run
        expect 2
        run status --bogus
        expect 2
      '';

  # Nix itself and the full Python must stay out
  cli-closure = mkClosureCheck "cli-closure" cli {
    maxPaths = 10;
    forbiddenPatterns = [
      "-nix-[0-9]"
      "-python3-3"
      ".drv$"
    ];
  };

  # keepCompressed: the marker of the service says if the app can be unpacked
  cli-compressed =
    mkCliCheck "cli-compressed"
      {
        profiles = [
          (mkProfile [
            { compressedCopy = "/tmp/deferred-apps-archives/ready/${baseNameOf paths.ALPHA}"; }
            {
              name = "beta";
              outPath = paths.BETA;
            }
          ])
        ];
      }
      ''
        run status
        expect 0
        grep -Eq '^alpha +not downloaded, compressed copy missing +-$' stdout || fail "alpha"
        grep -Eq '^beta +not downloaded +-$' stdout || fail "beta"
        run doctor
        grep -q "no compressed copy yet of alpha, see:" stdout || fail "doctor"

        mkdir -p /tmp/deferred-apps-archives/ready
        touch /tmp/deferred-apps-archives/ready/${baseNameOf paths.ALPHA}
        run status --json
        json '[.apps[].compressedCopy] == ["ready", null]'
        run doctor
        grep -q "compressed copies of 1 app(s) are ready" stdout || fail "doctor"
        run fetch alpha
        expect 0
        called "-r $ALPHA --option substituters file:///tmp/deferred-apps-archives" || fail "should unpack"
        ! grep -q "alpha: downloading" stdout || fail "it was unpacked"
        run status alpha
        grep -Eq '^alpha +downloaded, compressed copy ready' stdout || fail "alpha"
      '';

  cli-status = mkCliCheck "cli-status" { } ''
    run status
    expect 0
    grep -Eq '^alpha +not downloaded +-$' stdout || fail "alpha"

    printf '%s\n' "$ALPHA" "$BETA" "$SHARED" > "$VALID"
    root alpha "$ALPHA"
    run list
    expect 0
    grep -Eq '^alpha +downloaded, protected +2.0 MiB$' stdout || fail "alpha"
    grep -Eq '^beta +downloaded +2.0 MiB$' stdout || fail "beta"
    grep -Eq '^gamma +not downloaded +-$' stdout || fail "gamma"
    grep -q '^Together 3.0 MiB' stdout || fail "shared dependencies count once"

    # Offline: also for the flakes that `nix --offline` would download
    called "--offline" || fail "status must be offline"
    called "proxy=http://127.0.0.1:9" || fail "status must be offline"
    run status --online
    ! called "--offline" && ! called "127.0.0.1" || fail "--online"

    run status alpha --json
    expect 0
    json '.schema == 1 and .totalDiskSize == 2097152 and .problems == []'
    json '.apps | length == 1'
    json '.apps[0] | keys == ["cliOnly","compressedCopy","desktopId","diskSize","displayName","exe","gcRoot",
      "installable","manifest","mode","name","protected","protectedUntil","reason","state","storePaths","update"]'
    json '.apps[0] | .state == "downloaded" and .protected and .diskSize == 2097152'
    json '.apps[0].protectedUntil == null and .folders == []'

    # The launcher starts an older version until the update is there
    updates="$HOME/.local/state/deferred-apps/updates"
    export XDG_RUNTIME_DIR="$PWD/session"
    mkdir -p "$updates" "$XDG_RUNTIME_DIR/deferred-apps"
    echo "$ALPHA|2.0|1700000000" > "$updates/alpha.waiting"
    printf '%s\n' "$ALPHA_OLD|1.0" "$OTHER|0.9" > "$updates/alpha"
    echo "$ALPHA_OLD" >> "$VALID"
    run status alpha --json
    json '.apps[0].update == null'
    : > "$VALID"
    run status alpha --json
    # The older version is gone too, so this is a normal first launch
    json '.apps[0] | .state == "not-downloaded" and .update == null'
    echo "$ALPHA_OLD" > "$VALID"
    run status alpha --json
    json '.apps[0] | .state == "not-downloaded" and .update == {"state": "waiting",
      "usedVersion": "1.0", "version": "2.0", "missingSince": 1700000000, "failure": null}'
    run status
    grep -Eq '^alpha +1[.]0 in use, update to 2[.]0 missing for [0-9]{3,} days +-$' stdout || fail "alpha"
    # The last download failed
    printf '%s\n' "$ALPHA|2.0|$(($(date +%s) - 90000))" "Could not download {app}: reason" > "$updates/alpha.waiting"
    run status
    grep -Eq '^alpha +1[.]0 in use, update to 2[.]0 missing for 1 day, the last download failed +-$' stdout || fail "alpha"
    run status alpha --json
    json '.apps[0].update.failure == "Could not download alpha: reason"'
    # The lock says which version is being downloaded
    lock="$XDG_RUNTIME_DIR/deferred-apps/alpha.lock"
    echo "$ALPHA" > "$lock"
    exec 5>> "$lock"
    ${pkgs.util-linux}/bin/flock 5
    run status
    grep -Eq '^alpha +1[.]0 in use, update to 2[.]0 is downloading +-$' stdout || fail "alpha"
    echo "$OTHER" > "$lock"
    run status alpha --json
    json '.apps[0].update.state == "waiting"'
    exec 5>&-
    # Another version than the installed one, or damaged
    for line in "$ALPHA_OLD|2.0|1700000000" "" $'\xff|' "$ALPHA|2.0|x" "$ALPHA|2.0"; do
      echo "$line" > "$updates/alpha.waiting"
      run status alpha --json
      expect 0
      json '.apps[0].update == null'
    done
    unset XDG_RUNTIME_DIR
    printf '%s\n' "$ALPHA" "$BETA" "$SHARED" > "$VALID"

    # A link that Nix does not know protects nothing, nor does an old version
    rm "$NIX_STATE_DIR/gcroots/auto/alpha"
    run status alpha --json
    json '.apps[0].protected == false'
    root alpha "$ALPHA_OLD"
    run status alpha --json
    json '.apps[0].protected == false'

    # Every output needs a root
    printf '%s\n' "$GAMMA" "$GAMMA_MAN" >> "$VALID"
    root gamma "$GAMMA"
    run status gamma --json
    json '.apps[0] | .state == "downloaded" and .protected == false'
    root gamma-2 "$GAMMA_MAN"
    run status gamma --json
    json '.apps[0].protected'

    FAKE_EVAL_FAIL=1 run status --json
    expect 0
    json '.apps[2] | .state == "unknown" and .reason == "error: no flake"'
    FAKE_UNFREE=1 run status gamma --json
    json '.apps[0].state == "downloaded"'
    called "--impure" || fail "unfree apps need --impure"

    run status nope
    expect 3
    FAKE_NO_DAEMON=1 run status
    expect 4
    grep -q "cannot connect" stderr || fail "error of Nix is hidden"
  '';

  # Each file of the command loads by itself with the Python of the command. Most of them
  # are only loaded when a command needs them, which would hide a missing module.
  cli-imports = mkCliCheck "cli-imports" { } ''
    cat > imports.py <<'PY'
    import importlib, os, runpy, sys
    directory, name = sys.argv[1:]
    assert name not in sys.stdlib_module_names, "the standard library has this name too"
    # Puts the directory into the search path
    program = runpy.run_path(f"{directory}/deferred-apps.py")
    for other in [other for other in sys.modules if other in os.environ["NAMES"].split()]:
        del sys.modules[other]
    if name == "deferred-apps":
        # The commands that build_parser names
        program["build_parser"].__globals__["load"] = lambda module, function: getattr(
            importlib.import_module(module), function
        )
        program["build_parser"]()
    else:
        assert importlib.import_module(name).__file__ == f"{directory}/{name}.py"
    PY
    program=${cli}/libexec/deferred-apps
    read -r interpreter options < ${cli}/bin/deferred-apps
    [ "$options" = -IB ] || fail "wrong options of Python"
    NAMES=$(basename -s .py "$program"/*.py)
    export NAMES
    [ "$(wc -w <<< "$NAMES")" -gt 5 ] || fail "found too few files"
    for name in $NAMES; do
      "''${interpreter#\#!}" -IB imports.py "$program" "$name" 2> stderr || fail "$name"
    done

    # Files of others with these names are not loaded
    mkdir foreign
    for name in $NAMES argparse json; do
      echo 'raise SystemExit("foreign code")' > "foreign/$name.py"
    done
    cd foreign
    for arguments in __names status "size alpha" "doctor alpha" savings; do
      PYTHONPATH=$PWD deferred-apps $arguments > ../stdout 2> ../stderr || true
      ! grep -q "foreign code" ../stderr || fail "$arguments loads foreign code"
    done
  '';

  # A question must not hide a part of itself with the name of a package
  cli-question =
    mkCliCheck "cli-question"
      {
        packages = [
          pkgs.python3
          pkgs.util-linux
        ];
      }
      ''
        cat > ask.py <<'EOF'
        import sys
        sys.path.insert(0, sys.argv[1])
        import common
        common.confirm("Replace tool\x1b]0;evil\x07\x1b[2K\r?", "no terminal")
        EOF
        echo n | script -qec "python3 -B ask.py ${cli}/libexec/deferred-apps" /dev/null > stdout
        grep -qF 'Replace tool\r? [y/N]' stdout || fail "no question"
        ! grep -q $'\x1b' stdout || fail "escape sequences reach the terminal"
      '';

  # keepFor: status says how long, and fetching an app counts like starting it
  cli-keep-for =
    mkCliCheck "cli-keep-for"
      {
        profiles = [
          (mkProfile [
            {
              gcRoot = true;
              keepForHours = 60 * 24;
              updates = "background";
            }
          ])
        ];
      }
      ''
        echo "$ALPHA" > "$CACHED"
        run fetch alpha
        expect 0
        run status
        grep -Eq '^alpha +downloaded, protected for 59 more days +2.0 MiB$' stdout || fail "new"

        expect_state() {
          touch -h -d "$1" "$ROOTS/alpha"
          run status
          grep -Eq "^alpha +downloaded, protected for $2 +2.0 MiB$" stdout || fail "$1"
        }
        expect_state '58 days ago 1 hour' '2 more days'
        expect_state '59 days ago 1 hour' '1 more day'
        expect_state '59 days ago -1 hour' 'less than a day'
        # Until the timer has run
        expect_state '61 days ago' 'less than a day'
        run status --json
        date=$(stat -c %Y "$ROOTS/alpha")
        json ".apps[0] | .protected and .protectedUntil == $((date + 60 * 24 * 3600))"

        run fetch alpha
        expect 0
        ! called "--add-root" || fail "the root was already there"
        run status
        grep -q 'protected for 59 more days' stdout || fail "fetch does not renew the date"

        # An update is no start, or an unused app would stay forever
        : > "$VALID"
        echo "$ALPHA_OLD" > "$VALID"
        root alpha "$ALPHA_OLD"
        touch -h -d '50 days ago 1 hour' "$ROOTS/alpha"
        run fetch --updates
        expect 0
        [ "$(readlink "$ROOTS/alpha")" = "$ALPHA" ] || fail "update"
        run status
        grep -q 'protected for 10 more days' stdout || fail "an update may not renew the date"
        run fetch --updates
        grep -q "No app that you use" stdout || fail "nothing left to do"
        run status
        grep -q 'protected for 10 more days' stdout || fail "still not"

        rm "$ROOTS/alpha"
        run status --json
        json '.apps[0] | .protected == false and .protectedUntil == null'

        # The timer has removed the link. The launcher still knows the app.
        mkdir -p "$HOME/.local/state/deferred-apps/updates"
        echo "$ALPHA_OLD|0.9" > "$HOME/.local/state/deferred-apps/updates/alpha"
        for present in "$ALPHA" "$ALPHA_OLD"; do
          echo "$present" > "$VALID"
          run fetch --updates
          expect 0
          [ ! -L "$ROOTS/alpha" ] || fail "protects an app again that nobody opened"
        done
      '';

  # The folders of programs.deferredApps.paths, with a fake systemctl
  cli-folders = mkCliCheck "cli-folders" { } ''
    mkdir -p bin system mounted roots
    cp -r ${cli}/libexec/deferred-apps program
    chmod -R u+w program
    sed -i -e "s|^FOLDERS_FILE = .*|FOLDERS_FILE = '$PWD/system/paths.json'|" \
        -e "s|^FOLDERS_MOUNTED_DIR = .*|FOLDERS_MOUNTED_DIR = '$PWD/mounted'|" \
        -e "s|^FOLDERS_ROOT_DIR = .*|FOLDERS_ROOT_DIR = '$PWD/roots'|" \
        program/folders.py
    [ "$(grep -c "^FOLDERS_.*$PWD/" program/folders.py)" = 3 ] || fail "paths of the test"
    ln -s ../program/deferred-apps.py bin/deferred-apps
    cat > fakes/systemctl <<FAKE
    #!$BASH
    echo "systemctl \$*" >> "$CALLS"
    cat "$PWD/units"
    FAKE
    chmod +x fakes/systemctl
    export PATH="$PWD/bin:$PATH"
    units() { printf 'ActiveState=%s\n\nActiveState=%s\n' "$1" "$2" > units; }
    mounted() { mkdir -p "mounted/$1"; ln -sfn "$2" "mounted/$1/root"; }
    line() { grep -Eq "^/deferred/$1 +$2$" stdout || fail "$1: $2"; }

    cat > system/paths.json <<JSON
    {"schema": 1, "parent": "/deferred", "folders": [
      {"name": "docs", "storePath": "$OTHER"}, {"name": "outPath", "storePath": "$GAMMA_MAN"}]}
    JSON
    units inactive inactive
    run status
    expect 0
    line docs 'not downloaded +-'
    grep -q '^alpha ' stdout || fail "apps are missing"
    called "-- deferred-path-docs.service deferred-path-outPath.service" || fail "units"

    units activating failed
    run status
    line docs 'downloading +-'
    line outPath 'not downloaded, the last download failed +-'
    run status --json
    json '.folders | map(.download) == ["downloading", "failed"]'
    json '.folders[0] | keys == ["diskSize","download","name","path","protected","state","storePath","update"]'
    run doctor
    grep -q '^warning  folders: /deferred/outPath: the last download failed' stdout || fail "doctor"

    # Mounted, and kept with gcRoot
    units active inactive
    printf '%s\n' "$OTHER" "$GAMMA_MAN" > "$VALID"
    mounted docs "$OTHER"
    run status
    line docs 'downloaded, protected +2.0 MiB'
    line outPath 'downloaded +2.0 MiB'
    grep -q '^Together 3.0 MiB' stdout || fail "shared dependencies count once"
    run status --json
    json '.totalDiskSize == 3145728 and .folders[0].path == "/deferred/docs"'
    ln -s "$GAMMA_MAN" roots/outPath
    run status
    line outPath 'downloaded, protected +2.0 MiB'

    # Still shows the version from before an update
    mounted docs "$SHARED"
    echo "$SHARED" > "$VALID"
    run status
    line docs 'update waiting +-'
    units activating inactive
    run status
    line docs 'downloading +-'
    units failed inactive
    run status
    line docs 'update waiting, the last download failed +-'

    # Names are names of apps
    run status alpha
    ! grep -q /deferred stdout || fail "folders were not asked for"

    # Without systemd, and without apps
    printf '#!%s\nexit 1\n' "$BASH" > fakes/systemctl
    XDG_DATA_DIRS=/missing run status
    expect 0
    line outPath 'not downloaded +-'
    ! grep -q "found no apps" stderr || fail "folders are enough"

    for text in '{' '[]' '{"schema": 2}' \
      '{"schema": 1, "parent": "/x/../y", "folders": []}' \
      '{"schema": 1, "parent": "/x", "folders": [{"name": "../a", "storePath": "'"$OTHER"'"}]}' \
      '{"schema": 1, "parent": "/x", "folders": [{"name": "a", "storePath": "/etc"}]}'; do
      echo "$text" > system/paths.json
      run status --json
      expect 0
      json '.folders == [] and (.problems | length == 1) and (.apps | length == 3)'
      run doctor
      expect 1
      grep -q '^error    manifests: .*paths.json' stdout || fail "doctor: $text"
    done
  '';

  # Nobody reads the output, or there is none
  cli-streams = mkCliCheck "cli-streams" { } ''
    # Usage: unread <argument>...   with an output that nobody reads
    unread() {
      mkfifo pipe
      exec 5<> pipe 6> pipe
      exec 5<&-
      rm pipe
      status=0
      deferred-apps "$@" >&6 2> stderr < /dev/null || status=$?
      exec 6>&-
      ! grep -q Traceback stderr || fail "$1: traceback"
    }
    echo "$ALPHA" > "$CACHED"
    unread status
    expect 0
    unread --help
    expect 0
    [ ! -s stderr ] || fail "--help: $(cat stderr)"
    if [ -c /dev/full ]; then
      status=0
      deferred-apps status > /dev/full 2> stderr || status=$?
      expect 1
      grep -qx "deferred-apps: No space left on device" stderr || fail "full disk: $(cat stderr)"
    fi
    # A full quota. The build sandbox has none, so an output that fails once stands in.
    cat > quota.py <<'PY'
    import errno, io, os, runpy, sys
    class Output(io.StringIO):
        failed = False
        def fileno(self):
            return 1
        def flush(self):
            if not self.failed:
                self.failed = True
                raise OSError(errno.EDQUOT, os.strerror(errno.EDQUOT))
    sys.stdout = Output()
    sys.argv.pop(0)
    runpy.run_path(sys.argv[0], run_name="__main__")
    PY
    read -r interpreter _ < ${cli}/bin/deferred-apps
    status=0
    "''${interpreter#\#!}" -I quota.py ${cli}/bin/deferred-apps status > stdout 2> stderr || status=$?
    expect 1
    grep -qx "deferred-apps: Disk quota exceeded" stderr || fail "full quota: $(cat stderr)"
    FAKE_NO_DAEMON=1 unread doctor
    expect 1
    unread fetch alpha
    expect 1
    [ ! -s "$VALID" ] || fail "should stop before the download"
    root alpha "$ALPHA"
    unread clean --all --yes
    expect 1
    [ -L "$ROOTS/alpha" ] || fail "removed a link without showing it"

    status=0
    deferred-apps clean --all <&- > stdout 2> stderr || status=$?
    expect 2
    grep -q "Add --yes" stderr || fail "no input"
    status=0
    deferred-apps status nope >&- 2> stderr || status=$?
    expect 3
    grep -q "no such app" stderr || fail "no output"
    deferred-apps status >&- 2> stderr || fail "no output"
    status=0
    deferred-apps status nope > stdout 2>&- || status=$?
    expect 3
  '';

  # First profile wins, also over a broken manifest in a later one
  cli-profiles =
    mkCliCheck "cli-profiles"
      {
        profiles = [
          (mkProfile [ { displayName = "First"; } ])
          (mkProfile [
            { displayName = "Second"; }
            {
              name = "beta";
              outPath = paths.BETA;
            }
          ])
        ];
      }
      ''
        mkdir -p "$HOME/.nix-profile" "$HOME/.local/state/nix/profile"
        ln -s ${profile}/share "$HOME/.nix-profile/share"
        XDG_DATA_DIRS="relative:$XDG_DATA_DIRS:$XDG_DATA_DIRS:/missing" run status --json
        expect 0
        json '[.apps[].name] == ["alpha", "beta", "gamma"]'
        json '.apps[0].displayName == "First" and .problems == []'

        env -u XDG_DATA_DIRS deferred-apps __names > stdout
        [ "$(wc -l < stdout)" = 3 ] || fail "~/.nix-profile is not searched"
        rm "$HOME/.nix-profile/share"

        # Home Manager as a NixOS module puts them here
        mkdir -p "$HOME/.local/share"
        ln -s ${profile}/share/deferred-apps "$HOME/.local/share/deferred-apps"
        XDG_DATA_DIRS=/missing run status --json
        json '.apps | length == 3'
        rm "$HOME/.local/share/deferred-apps"

        XDG_DATA_DIRS=/missing run status --json
        expect 0
        json '.apps == []'

        # Some services have no USER
        user=$(id -un)
        unset USER
        XDG_DATA_DIRS=/missing run doctor
        grep -qF "/etc/profiles/per-user/$user/share/" stdout || fail "profile of the user"
      '';

  # Manifests are data from files: nothing in them may reach a path, an option or
  # the terminal
  cli-hostile =
    let
      bad = file: args: args // { inherit file; };
    in
    mkCliCheck "cli-hostile"
      {
        profiles = [
          (mkProfile [
            {
              name = "good";
              displayName = builtins.fromJSON ''"\u001b]0;pwned\u0007\u009b31m\u202eGood"'';
              exe = builtins.fromJSON ''"\u001b[2J"'';
              gcRoot = true;
            }
            (bad "traversal" { name = "../../evil"; })
            (bad "dots" { name = ".."; })
            (bad "-option" { name = "-option"; })
            (bad "newline" { name = "newline\n"; })
            (bad "mismatch" { name = "good"; })
            (bad "out" {
              name = "out";
              outPath = "/etc/passwd";
            })
            (bad "out2" {
              name = "out2";
              outPath = "${paths.ALPHA}/../../etc";
            })
            (bad "out3" {
              name = "out3";
              outPath = "${paths.ALPHA}\n--delete";
            })
            (bad "outs" {
              name = "outs";
              outPaths = [ "/etc/passwd" ];
            })
            (bad "drv" {
              name = "drv";
              drvPath = "--delete";
            })
            (bad "ref" (
              gamma
              // {
                name = "ref";
                flakeRef = "--expr";
              }
            ))
            (bad "attr" (
              gamma
              // {
                name = "attr";
                attr = "x^*";
              }
            ))
            (bad "type" {
              name = "type";
              gcRoot = "yes";
            })
            (bad "hours" {
              name = "hours";
              keepForHours = "1; x";
            })
            (bad "schema" {
              name = "schema";
              schema = 2;
            })
            {
              file = "syntax";
              text = "{";
            }
            {
              file = "deep";
              text = pkgs.lib.concatStrings (builtins.genList (_: "[") 60000);
            }
            {
              file = "huge";
              text = pkgs.lib.concatStrings (builtins.genList (_: " ") 70000);
            }
            {
              file = "list";
              text = "[]";
            }
          ])
        ];
      }
      ''
        mkdir -p extra/deferred-apps/apps.d
        mkfifo extra/deferred-apps/apps.d/fifo.json
        ln -s /missing extra/deferred-apps/apps.d/dangling.json
        touch extra/deferred-apps/apps.d/$'\e[2Jx.json'
        export XDG_DATA_DIRS="$XDG_DATA_DIRS:$PWD/extra"

        # Not UTF-8, and half of a character
        touch extra/deferred-apps/apps.d/$'\xff.json'
        jq -c '.name = "half" | .displayName = "HALF" | .gcRoot = false' \
          "''${XDG_DATA_DIRS%%:*}/deferred-apps/apps.d/good.json" | sed 's/HALF/\\ud800/' > half.json
        run status --json
        json '.problems[-1].file | endswith("/?.json")'
        rm extra/deferred-apps/apps.d/$'\xff.json'
        mkdir -p half/deferred-apps/apps.d
        mv half.json half/deferred-apps/apps.d/
        XDG_DATA_DIRS="$XDG_DATA_DIRS:$PWD/half" run status --json
        json '.apps[1] | .name == "half" and .displayName == "?"'

        run status --json
        expect 0
        json '[.apps[].name] == ["good"]'
        json '.problems | length == 22'
        cp stdout all

        echo "$ALPHA" > "$CACHED"
        for command in status "status --json" "size --all" "size --json" "fetch --all" doctor "doctor --json"; do
          run $command
          cat stdout stderr >> all
          ! called --delete && ! called --expr && ! called evil || fail "$command: bad argument"
        done
        if LC_ALL=C grep -q $'[\e\a\x7f\xc2\xe2]' all; then
          cat -v all
          fail "escape sequence in the output"
        fi
        [ "$(readlink "$ROOTS/good")" = "$ALPHA" ] || fail "no root for the good app"
        [ "$(find "$HOME" -type l)" = "$ROOTS/good" ] || fail "links outside the directory"

        for name in ../../evil .. /etc/passwd $'x\n' ""; do
          run clean --yes -- "$name"
          expect 2
          run fetch -- "$name"
          expect 2
        done
      '';

  cli-size = mkCliCheck "cli-size" { } ''
    printf '%s\n' "$ALPHA" "$GAMMA" "$GAMMA_MAN" > "$CACHED"
    run size --json
    expect 1
    json '.schema == 1 and (.apps | map(.state) == ["download", "unavailable", "download"])'
    json '.apps[0] | .downloadSize == 1572864 and .unpackedSize == 2147483648'
    # One question for all apps: they can share dependencies
    json '.totalDownloadSize == 3670016'

    echo "$ALPHA" > "$VALID"
    run size alpha
    expect 0
    grep -Eq '^alpha +downloaded +0 B +0 B$' stdout || fail "alpha"
    run size gamma
    expect 0
    grep -Eq '^gamma +in a cache +2.5 MiB +4.0 GiB$' stdout || fail "gamma"
    ! called "--offline" || fail "size asks the caches"
    ! grep -qv -- "--dry-run\|--check-validity" "$CALLS" || fail "size must not download"
    run size nope
    expect 3
    run size alpha --all
    expect 2

    # Lix names the cache with its password
    cat > fakes/nix-store <<FAKE
    #!$BASH
    case "\$*" in
      *--dry-run*)
        echo "warning: unable to download 'http://user:secret@cache.example/x': no network" >&2
        echo "don't know how to build these paths:" >&2 ;;
      *) echo "$ALPHA" ;;
    esac
    FAKE
    for option in "" --json; do
      run size alpha $option
      expect 1
      grep -q "http://cache.example/x" stdout stderr || fail "no reason"
      ! grep -q secret stdout stderr || fail "secret in the output"
    done
  '';

  cli-fetch = mkCliCheck "cli-fetch" { } ''
    run fetch
    expect 2
    [ ! -s "$CALLS" ] || fail "nothing was asked for"
    run fetch nope alpha
    expect 3
    [ ! -s "$CALLS" ] || fail "nothing may happen with a wrong name"

    printf '%s\n' "$ALPHA" "$BETA" > "$CACHED"
    run fetch beta
    expect 0
    grep -qxF "$BETA" "$VALID" || fail "beta was not downloaded"
    [ ! -e "$ROOTS" ] || fail "beta has no gcRoot"
    grep -q "can remove beta" stderr || fail "should warn about garbage collection"

    run fetch --all
    expect 0
    [ "$(readlink "$ROOTS/alpha")" = "$ALPHA" ] || fail "alpha has no root"
    [ -L "$ROOTS/gamma" ] && [ -L "$ROOTS/gamma-2" ] || fail "gamma needs two roots"
    run status --json
    json '.apps | map(.protected) == [true, false, true]'
    run fetch --all
    expect 0
    ! called "--add-root" || fail "nothing to do the second time"

    # Repairs a root that Nix forgot
    rm "$NIX_STATE_DIR/gcroots/auto/alpha"
    run fetch alpha
    called "--add-root" || fail "root should be registered again"

    # One failure does not stop the others
    printf '%s\n' "$BETA" > "$CACHED"
    : > "$VALID"
    run fetch alpha beta
    expect 1
    grep -q "not in a cache" stderr || fail "error of Nix is hidden"
    grep -qxF "$BETA" "$VALID" || fail "beta was not downloaded"

    FAKE_UNFREE=1 run fetch gamma
    expect 0
    grep -F -- "--impure" "$CALLS" | grep -qvF -- "--dry-run" || fail "unfree apps need --impure"
    FAKE_EVAL_FAIL=1 run fetch gamma
    expect 1
  '';

  # Only apps of which an older version is there
  cli-fetch-updates = mkCliCheck "cli-fetch-updates" { } ''
    printf '%s\n' "$ALPHA" "$BETA" > "$CACHED"
    run fetch --updates --all
    expect 2
    run fetch --updates
    expect 0
    grep -q "No app that you use" stdout || fail "nobody uses an app"
    [ ! -s "$VALID" ] || fail "downloaded an unused app"
    ! called build || fail "asked for an unused app by name"

    # Known by its root
    echo "$ALPHA_OLD" > "$VALID"
    root alpha "$ALPHA_OLD"
    run fetch --updates beta
    expect 0
    ! grep -qxF "$ALPHA" "$VALID" || fail "alpha was not asked for"
    run fetch --updates
    expect 0
    grep -qxF "$ALPHA" "$VALID" || fail "update was not downloaded"
    ! grep -qxF "$BETA" "$VALID" || fail "beta is not used"
    [ "$(readlink "$ROOTS/alpha")" = "$ALPHA" ] || fail "root of alpha"

    # A root whose package is gone, and one of an app by name
    echo "$ALPHA" > "$VALID"
    root gamma "$OTHER"
    run fetch --updates
    ! called build || fail "gamma is gone, so it is not used"
    echo "$OTHER" >> "$VALID"
    run fetch --updates
    expect 0
    grep -qxF "$GAMMA" "$VALID" || fail "app by name"

    # Known by its launcher, and hostile content
    rm -r "$ROOTS"
    records="$HOME/.local/state/deferred-apps/updates"
    mkdir -p "$records"
    echo "--delete|1|1" > "$records/alpha"
    echo "$ALPHA_OLD" > "$VALID"
    run fetch --updates
    expect 0
    ! called --delete || fail "not a store path"
    ! grep -qxF "$ALPHA" "$VALID" || fail "no old version is known"
    echo "$ALPHA_OLD|1|0.9" > "$records/alpha"
    run fetch --updates
    expect 0
    grep -qxF "$ALPHA" "$VALID" || fail "update in the background"

    # A failure is reported
    : > "$CACHED"
    echo "$ALPHA_OLD" > "$VALID"
    run fetch --updates
    expect 1
    grep -q "failed: alpha" stderr || fail "failure"
  '';

  # Launchers in flatnix's recipe mode need several outputs
  # Real launchers are in wrapper/clicks.nix. This is about what else can be in the files.
  cli-stop = mkCliCheck "cli-stop" { packages = [ pkgs.util-linux ]; } ''
    export XDG_RUNTIME_DIR="$PWD/session"
    base="$XDG_RUNTIME_DIR/deferred-apps/alpha"
    run stop alpha
    expect 0
    grep -qx "alpha: no launcher is downloading it" stdout || fail "nothing runs"
    run stop --all
    expect 0
    grep -qx "No launcher is downloading anything." stdout || fail "nothing runs"
    run stop
    expect 2
    run stop --all alpha
    expect 2
    run stop alpha nope
    expect 3

    mkdir -p "$XDG_RUNTIME_DIR/deferred-apps"
    sleep 300 &
    victim=$!
    start=$(sed 's/.*) //' "/proc/$victim/stat" | cut -d ' ' -f 20)
    exec 8>> "$base.lock"
    flock 8
    # Nothing here is the state of a running download
    refused() {
      run stop alpha
      expect 0
      grep -q "^alpha: no launcher is downloading it" stdout || fail "$1: believed it"
      kill -0 "$victim" || fail "$1: hit a process"
      [ ! -e "$base.stopped" ] || fail "$1: told others that it was stopped"
      rm -f "$base.download"
    }
    for line in "" "$victim" "$victim $start" "$victim $start others" "-$victim $start open" \
      "$victim $((start + 1)) open" "0 0 open" "-1 $start open" "$victim $start open x" $'\xff'; do
      printf '%s\n' "$line" > "$base.download"
      refused "$line"
    done
    echo "$victim $start open" > elsewhere
    ln -s "$PWD/elsewhere" "$base.download"
    refused "a link"
    mkfifo "$base.download"
    refused "a pipe"
    mkdir "$base.download"
    run stop alpha
    expect 0
    rmdir "$base.download"
    # Nobody has the lock of the app
    exec 8>&-
    echo "$victim $start open" > "$base.download"
    refused "no lock"

    # The launcher has this lock while it becomes the app
    exec 8>> "$base.lock"
    flock 8
    echo "$victim $start open" > "$base.download"
    exec 7< "$base.download"
    flock 7
    run stop alpha
    expect 1
    grep -q "another program is using the state" stderr || fail "should say why"
    refused_quietly() {
      kill -0 "$victim" || fail "stopped the app"
      [ ! -e "$base.stopped" ] || fail "told others that it was stopped"
    }
    refused_quietly
    # It gets the lock too late
    deferred-apps stop alpha > stdout 2> stderr 7<&- 8>&- &
    command=$!
    has_opened() {
      local file
      for file in /proc/"$command"/fd/*; do
        [ ! "$file" -ef "$base.download" ] || return 0
      done
      return 1
    }
    for _ in $(seq 600); do ! has_opened || break; sleep 0.05; done
    has_opened || fail "should wait for the lock"
    rm "$base.download"
    exec 7<&-
    wait "$command" || fail "exit status $?"
    grep -qx "alpha: no launcher is downloading it" stdout || fail "believed an old file"
    refused_quietly

    # The real thing. The app does not have to be installed any more.
    echo "$victim $start other" > "$base.download"
    mv "$base.download" "''${base%alpha}removed.download"
    exec 9>> "''${base%alpha}removed.lock"
    flock 9
    run stop removed
    expect 0
    grep -qx "removed: stopped" stdout || fail "should stop it"
    status=0
    wait "$victim" || status=$?
    [ "$status" = 143 ] || fail "not stopped by SIGTERM: $status"
    [ "$(cat "''${base%alpha}removed.stopped")" = "$victim $start" ] || fail "others do not know"
    [ ! -s "$CALLS" ] || fail "should not need Nix"
  '';

  # The answer to flatnix.ask. The launchers read the same file, see flatnix-ask-odd-answers.
  cli-sandbox =
    mkCliCheck "cli-sandbox"
      {
        profiles = [
          (mkProfile [
            { sandboxQuestion = true; }
            {
              name = "beta";
              sandboxQuestion = false;
            }
            (gamma // { sandboxQuestion = null; })
          ])
        ];
      }
      ''
        STATE="$HOME/.local/state/deferred-apps" ANSWER="$HOME/.local/state/deferred-apps/sandbox/alpha"
        # Usage: says <text> <arguments>...
        says() {
          run sandbox alpha "''${@:2}"
          expect 0
          [ "$(cat stdout)" = "alpha: $1" ] || fail "should say: $1"
        }
        ASKS="asks at the next launch" ON="runs in the sandbox" OFF="runs without a sandbox"
        says "$ASKS"
        says "$ASKS" ask
        [ ! -e "$HOME/.local" ] || fail "created something without a need"
        says "$OFF" off
        printf 'off\n' | cmp - "$ANSWER" || fail "wrong content"
        [ "$(stat -c %a "$STATE" "$STATE/sandbox" "$ANSWER")" = $'700\n700\n600' ] || fail "others can read or change it"
        says "$OFF"
        says "$ON" on
        printf 'on\n' | cmp - "$ANSWER" || fail "wrong content"
        says "$ON"
        says "$ASKS" ask
        [ -z "$(ls -A "$STATE/sandbox")" ] || fail "left something behind"
        [ ! -s "$CALLS" ] || fail "needs no Nix"

        # Wrong usage
        for arguments in "" alpha\ yes "alpha on off" "alpha beta" "--all on"; do
          run sandbox $arguments
          expect 2
        done
        run sandbox nope off
        expect 3
        for name in beta gamma; do
          for answer in "" off; do
            run sandbox $name $answer
            expect 1
            grep -q "$name does not ask about a sandbox" stderr || fail "wrong message"
          done
        done
        [ -z "$(ls -A "$STATE/sandbox")" ] || fail "stored an answer that nobody reads"

        # Only two words count
        for text in "" off OFF\\n "off \n" off\\n\\n off\\non\\n 'of\0f\n' 'off\n\0' "off\n              off\n"; do
          printf "$text" > "$ANSWER"
          says "$ASKS"
        done

        # No link is followed
        printf 'off\n' > mine
        ln -sf "$PWD/mine" "$ANSWER"
        says "$ASKS"
        says "$ON" on
        [ "$(cat mine)" = off ] && [ ! -L "$ANSWER" ] || fail "wrote through a link"
        ln -sf "$PWD/mine" "$ANSWER"
        says "$ASKS" ask
        [ -e mine ] && [ ! -L "$ANSWER" ] || fail "should remove the link"
        mkfifo "$ANSWER"
        says "$ASKS"
        rm "$ANSWER"
        mv "$STATE/sandbox" elsewhere
        ln -s "$PWD/elsewhere" "$STATE/sandbox"
        printf 'off\n' > elsewhere/alpha
        says "$ASKS"

        # Failures
        cannot_store() {
          run sandbox alpha off
          expect 1
          grep -q "$1" stderr || fail "wrong message"
          ! grep Traceback stderr || fail "crashed"
        }
        cannot_store "cannot store the answer"
        rm "$STATE/sandbox"
        mkdir -p "$ANSWER"
        cannot_store "cannot store the answer"
        [ "$(ls -A "$STATE/sandbox")" = alpha ] || fail "left something behind"
        says "$ASKS"
        XDG_STATE_HOME=relative cannot_store "no absolute path"
        XDG_STATE_HOME="$PWD/mine" cannot_store "cannot store the answer"
        # An answer of somebody else. This user owns no file in the store.
        export XDG_STATE_HOME=${pkgs.writeTextDir "deferred-apps/sandbox/alpha" "off\n"}
        [ -O "$XDG_STATE_HOME/deferred-apps/sandbox/alpha" ] || says "$ASKS"
        cannot_store "a"
      '';

  cli-several-outputs =
    mkCliCheck "cli-several-outputs"
      {
        profiles = [
          (mkProfile [
            {
              name = "delta";
              outPath = paths.GAMMA;
              outPaths = [
                paths.GAMMA_MAN
                paths.GAMMA
              ];
              drvPath = null;
            }
          ])
        ];
      }
      ''
        printf '%s\n' "$GAMMA" "$GAMMA_MAN" > "$CACHED"
        echo "$GAMMA" > "$VALID"
        run status --json
        json '.apps[0].state == "not-downloaded"'
        run fetch delta
        expect 0
        grep -qxF "$GAMMA_MAN" "$VALID" || fail "the second output was not downloaded"
        run status --json
        json '.apps[0].state == "downloaded"'
        json '.apps[0].storePaths | length == 2'
      '';

  cli-clean = mkCliCheck "cli-clean" { packages = [ pkgs.util-linux ]; } ''
    links() { (cd "$ROOTS" && echo *); }
    setup() {
      rm -rf "$ROOTS"
      printf '%s\n' "$ALPHA" "$ALPHA_OLD" "$BETA" "$GAMMA" "$GAMMA_MAN" "$OTHER" > "$VALID"
      root alpha "$ALPHA"
      root beta "$BETA"
      root gamma "$GAMMA"
      root gamma-2 "$GAMMA_MAN"
      root other "$OTHER"
      root other-2 "$OTHER"
      echo keep > "$ROOTS/file"
      ln -s "$HOME" "$ROOTS/foreign"
      ln -s "$OTHER" "$HOME/outside"
    }
    run clean --all --yes
    expect 0
    setup
    before=$(links)

    run clean
    expect 2
    run clean alpha --all
    expect 2
    run clean nope --yes
    expect 3

    # Shows the links, but does not touch them without a terminal
    run clean gamma
    expect 2
    grep -qF "gamma-2 -> $GAMMA_MAN" stdout || fail "links are not shown"
    [ "$(links)" = "$before" ] || fail "removed without --yes"

    run clean gamma --yes
    expect 0
    [ "$(links)" = "alpha beta file foreign other other-2" ] || fail "links: $(links)"
    # An app that is not installed any more
    run clean other --yes
    expect 0
    [ "$(links)" = "alpha beta file foreign" ] || fail "links: $(links)"
    ! called "gc" && ! called "delete" || fail "must not collect garbage"

    # Stale: beta has no gcRoot, other is not installed
    setup 2>/dev/null || true
    run clean --stale --yes
    expect 0
    [ "$(links)" = "alpha file foreign gamma gamma-2" ] || fail "links: $(links)"
    root alpha "$ALPHA_OLD"
    # The launcher starts this version until the update is there
    updates="$HOME/.local/state/deferred-apps/updates"
    mkdir -p "$updates"
    echo "$ALPHA|2.0|1700000000" > "$updates/alpha.waiting"
    echo "$ALPHA_OLD|1.0" > "$updates/alpha"
    run clean --stale --yes
    [ -L "$ROOTS/alpha" ] || fail "removed the root of a version that is in use"
    # The update that was downloaded behind the app has a link of its own
    root .update-alpha "$ALPHA"
    run clean --stale --yes
    [ -L "$ROOTS/.update-alpha" ] || fail "removed the root of the update"
    ! grep -q "not made by Deferred Apps.*update-alpha" stderr || fail "does not know the link"
    run clean alpha --yes
    [ ! -e "$ROOTS/.update-alpha" ] && [ ! -L "$ROOTS/.update-alpha" ] || fail "left the root of the update"

    # The same after a rebuild, before the first launch: no file says that an update is
    # missing, or it is about an update that was replaced before it was opened
    root alpha "$ALPHA_OLD"
    grep -vxF "$ALPHA" "$VALID" > tmp && cp tmp "$VALID"
    root .update-alpha "$OTHER"
    echo "$OTHER|1.5|1700000000" > "$updates/alpha.waiting"
    run clean --stale --yes
    [ -L "$ROOTS/alpha" ] || fail "removed the root of the version that starts next"
    [ ! -L "$ROOTS/.update-alpha" ] || fail "kept an update that nobody will open"
    rm "$updates/alpha.waiting"
    run clean --stale --yes
    [ -L "$ROOTS/alpha" ] || fail "removed the root of the version that starts next"
    # Without updates = "background", the launcher never starts it
    mkdir -p waits/deferred-apps/apps.d
    for file in ${profile}/share/deferred-apps/apps.d/*.json; do
      jq -c '.updates = "wait"' "$file" > "waits/deferred-apps/apps.d/''${file##*/}"
    done
    echo "$ALPHA|2.0|1700000000" > "$updates/alpha.waiting"
    XDG_DATA_DIRS="$PWD/waits" run clean --stale
    grep -q "alpha -> $ALPHA_OLD.*not the installed version" stdout || fail "kept an unused version"
    rm "$updates/alpha.waiting"
    # A version that ran before is no update
    echo "$ALPHA|0.8" >> "$updates/alpha"
    run clean --stale
    grep -q "alpha -> $ALPHA_OLD.*not the installed version" stdout || fail "kept a version after a rollback"
    # Home Manager comes first and has no gcRoot, but NixOS has the app, too
    mkdir -p unprotected/deferred-apps/apps.d
    jq -c '.gcRoot = false' ${profile}/share/deferred-apps/apps.d/alpha.json > unprotected/deferred-apps/apps.d/alpha.json
    XDG_DATA_DIRS="$PWD/unprotected:$XDG_DATA_DIRS" run clean --stale
    ! grep -q "alpha -> " stdout || fail "wants to remove what gcRoot of NixOS protects"
    XDG_DATA_DIRS="$PWD/unprotected" run clean --stale
    grep -q "alpha -> .*gcRoot is off" stdout || fail "keeps a link without gcRoot"
    echo "$ALPHA_OLD|1.0" > "$updates/alpha"
    echo "$ALPHA" >> "$VALID"
    grep -vxF "$GAMMA_MAN" "$VALID" > tmp && cp tmp "$VALID"
    run clean --stale --yes
    [ "$(links)" = "file foreign gamma" ] || fail "links: $(links)"

    # flatnix's recipe mode: the link leads to a launch command of the app
    export LAUNCH="/nix/store/00000000000000000000000000000001-deferred-launch-alpha"
    echo "$LAUNCH" >> "$VALID"
    echo "$ALPHA" >> "$VALID"
    root alpha "$LAUNCH"
    export LAUNCHES="$ALPHA"
    run clean --stale --yes
    [ -L "$ROOTS/alpha" ] || fail "removed the link of a working launch command"
    run status alpha
    grep -q "protected" stdout || fail "the launch command protects the app"
    export LAUNCHES="$ALPHA_OLD"
    run status alpha
    ! grep -q "protected" stdout || fail "protected by another version"
    run clean --stale --yes
    [ ! -L "$ROOTS/alpha" ] || fail "kept the launch command of another version"

    # Without manifests, no app may look uninstalled
    root other "$OTHER"
    XDG_DATA_DIRS=/missing run clean --stale --yes
    [ "$(links)" = "file foreign gamma other" ] || fail "links: $(links)"

    run clean --all --yes
    expect 0
    [ "$(links)" = "file foreign" ] && [ -L "$HOME/outside" ] || fail "links: $(links)"

    # Ask on a terminal
    root alpha "$ALPHA"
    echo n | script -qec "deferred-apps clean alpha" /dev/null > stdout || true
    [ -L "$ROOTS/alpha" ] || fail "removed after a no"
    grep -q "y/N" stdout || fail "no question"
    echo y | script -qec "deferred-apps clean alpha" /dev/null > stdout
    [ ! -L "$ROOTS/alpha" ] || fail "kept after a yes"

    # The directory itself must not lead somewhere else
    mv "$ROOTS" "$HOME/elsewhere"
    ln -s "$HOME/elsewhere" "$ROOTS"
    ln -s "$ALPHA" "$HOME/elsewhere/alpha"
    run clean --all --yes
    expect 1
    [ -L "$HOME/elsewhere/alpha" ] || fail "followed a link"
  '';

  cli-doctor = mkCliCheck "cli-doctor" { } ''
    run doctor
    expect 0
    ! grep -q "^error\|^warning" stdout || fail "all is well"
    grep -q "https://cache.example/x" stdout || fail "caches are not shown"
    ! grep -q secret stdout || fail "secret in the output"
    ! called "store info" || fail "doctor must be offline"

    run doctor --online
    expect 0
    grep -q "^warning *apps: alpha: cannot start" stdout || fail "alpha cannot start"
    grep -q "^warning *apps: beta: cannot start" stdout || fail "beta cannot start"
    ! grep -q "gamma: cannot start" stdout || fail "gamma is looked up at its launch"
    echo "$ALPHA" > "$CACHED"
    echo "$BETA" > "$VALID"
    run doctor --online
    ! grep -q "cannot start" stdout || fail "a cache has alpha, and beta is there"
    : > "$CACHED"
    FAKE_OFFLINE=1 run doctor --online
    ! grep -q "cannot start" stdout || fail "not known without the caches"
    : > "$VALID"

    run doctor --online --json
    expect 0
    json '.schema == 1 and .ok and (.checks | map(keys == ["id", "message", "status"]) | all)'
    FAKE_OFFLINE=1 run doctor --online
    expect 1
    FAKE_NO_DAEMON=1 run doctor
    expect 1
    grep -q "^error *store: .*cannot connect" stdout || fail "store"

    echo "$ALPHA" > "$VALID"
    root gamma "$GAMMA"
    root alpha "$ALPHA"
    rm "$NIX_STATE_DIR/gcroots/auto/alpha"
    run doctor
    expect 0
    grep -q "^warning *gc-roots: gamma: broken" stdout || fail "broken root"
    grep -q "^warning *gc-roots: alpha: Nix does not know" stdout || fail "unregistered root"

    mkdir -p extra/deferred-apps/apps.d
    echo "{" > extra/deferred-apps/apps.d/bad.json
    XDG_DATA_DIRS="$PWD/extra" run doctor
    expect 1
    grep -q "^error *manifests: .*bad.json: not valid JSON" stdout || fail "manifest"

    # A launcher that downloads has a directory there
    : > "$VALID"
    rm -r "$ROOTS"
    mkdir -p "$ROOTS/.download-alpha-aB3xYz" "$ROOTS/.download-alpha"
    ln -s "$HOME" "$ROOTS/.download-beta-aB3xYz"
    run doctor
    [ "$(grep -c "not made by Deferred Apps" stdout)" = 2 ] || fail "strange files"
    ! grep -q "download-alpha-aB3xYz" stdout || fail "does not know the directory of a download"

    # Without Nix
    rm fakes/nix fakes/nix-store
    run doctor
    expect 1
    run status
    expect 4
  '';

  # Is the menu entry of an app where the desktop looks, and does it show it?
  cli-doctor-menu =
    mkCliCheck "cli-doctor-menu"
      {
        profiles = [ doctorProfile ];
      }
      ''
        # Usage: menu <status> <code> [<part of the message>]
        menu() {
          run doctor alpha --json
          jq -e --arg status "$1" --arg code "$2" '.checks[] | select(.id == "menu")
            | .app == "alpha" and .status == $status and .code == $code' stdout > /dev/null ||
            fail "menu should be: $1 $2"
          grep -qF -- "''${3:-}" stdout || fail "menu should say: $3"
          if [ "$1" = error ]; then expect 1; else expect 0; fi
        }
        # Usage: entry <file> <line>...
        entry() {
          mkdir -p "$(dirname "$1")"
          { printf '%s\n' "[Desktop Entry]" "Type=Application"; printf '%s\n' "''${@:2}"; } > "$1"
        }
        # The program of an entry in the "Exec" line has to exist
        launcher="$PWD/launcher/libexec/deferred-alpha"
        mkdir -p "$(dirname "$launcher")"
        printf '#!%s\n' "$BASH" > "$launcher"
        chmod +x "$launcher"
        profile="$XDG_DATA_DIRS"
        user="$HOME/.local/share/applications/alpha.desktop"
        first="$PWD/first/applications/alpha.desktop"
        export WAYLAND_DISPLAY=wayland-0 XDG_CURRENT_DESKTOP=ubuntu:GNOME

        menu ok visible "$profile/applications/alpha.desktop"
        json '.ok and (.checks | map(.id) == ["menu", "last-start"])'

        # The command still finds the app, but the desktop does not look there
        mkdir -p "$HOME/.nix-profile"
        ln -s "$profile" "$HOME/.nix-profile/share"
        XDG_DATA_DIRS="$PWD/empty" menu error not-searched "$HOME/.nix-profile/share"
        # The same if the manifest is in the home directory, as with useUserPackages of
        # Home Manager
        mkdir -p "$HOME/.local/share/deferred-apps"
        cp -rL "$profile/deferred-apps/apps.d" "$HOME/.local/share/deferred-apps/"
        XDG_DATA_DIRS="$PWD/empty" menu error not-searched "$HOME/.nix-profile/share"
        chmod -R u+w "$HOME/.local/share/deferred-apps"
        rm -r "$HOME/.local/share/deferred-apps"

        # A copy of the user comes first
        for line in NoDisplay=true Hidden=true NoDisplay=1 Hidden=1 TryExec=/no/such/program "OnlyShowIn=KDE;" \
          "NotShowIn=XFCE;GNOME;"; do
          entry "$user" "Exec=$launcher %U" "$line"
          menu error hidden "$user"
        done
        for line in NoDisplay=false "TryExec=$launcher" "OnlyShowIn=KDE;GNOME;" "NotShowIn=KDE;"; do
          entry "$user" "Exec=$launcher %U" "$line"
          menu ok visible "$user"
        done
        # Keys of an action do not count
        entry "$user" "Exec=$launcher %U" "[Desktop Action x]" NoDisplay=true
        menu ok visible
        # An old copy, whose launcher is gone
        entry "$user" "Exec=/no/such/libexec/deferred-alpha %U"
        menu error hidden "its program does not exist"
        # Desktops leave out an entry with an open quote
        entry "$user" "Exec=$launcher it's"
        menu error hidden "quotes"
        # The command for the terminal is a link to the launcher
        mkdir bin
        ln -s "$launcher" bin/alpha-command
        entry "$user" "Exec=alpha-command %U"
        PATH="$PWD/bin:$PATH" menu ok visible "$user"
        menu error replaced "its program does not exist"
        entry "$user" "Exec=$BASH"
        menu warning replaced "The menu starts that one"
        entry "$user" "Exec=$BASH" NoDisplay=true
        menu error replaced "NoDisplay=true"
        rm "$user"
        # The same ID can be a file in a subdirectory
        entry "$PWD/first/applications/a/b.desktop" "Exec=$BASH"
        export XDG_DATA_DIRS="$PWD/first:$profile"
        menu ok visible
        run doctor a-b --json
        json '.checks[] | select(.id == "menu") | .code == "replaced"'

        # A normal install of the app
        mkdir -p "$(dirname "$first")"
        ln -s "${installedAlpha}/share/applications/alpha.desktop" "$first"
        menu warning installed "a normal install of the app"
        rm "$first"

        # The desktop has another search path than this shell
        cat > fakes/systemctl <<FAKE
        #!$BASH
        [ "\$*" = "--user show-environment" ] || exit 1
        echo "WAYLAND_DISPLAY=wayland-0"
        echo "PATH=$PATH"
        echo "XDG_CURRENT_DESKTOP=KDE"
        echo "XDG_DATA_DIRS=\$'$PWD/empty'"
        FAKE
        chmod +x fakes/systemctl
        menu error not-searched
        # Also over SSH, because this is the real session
        SSH_CONNECTION=x menu error not-searched
        rm fakes/systemctl

        # Over SSH or on a console, problems are only warnings
        SSH_CONNECTION=x XDG_DATA_DIRS="$PWD/empty" menu warning not-searched "found no desktop session"
        unset WAYLAND_DISPLAY
        XDG_DATA_DIRS="$PWD/empty" menu warning not-searched "found no desktop session"

        run doctor tool --json
        json '.ok and .checks[0].code == "cli-only" and (.checks | map(.id) == ["menu", "last-start"])'
        run doctor nosuch
        expect 3
        run doctor alpha --online
        expect 2
      '';

  # Why the last start failed, from the first line of the log
  cli-doctor-start =
    mkCliCheck "cli-doctor-start"
      {
        profiles = [ doctorProfile ];
        packages = [ pkgs.util-linux ];
      }
      ''
        export WAYLAND_DISPLAY=wayland-0 XDG_RUNTIME_DIR="$PWD/session"
        log="$HOME/.local/state/deferred-apps/log/alpha.log"
        mkdir -p "$(dirname "$log")" "$XDG_RUNTIME_DIR/deferred-apps"
        # Usage: start <first line of the log> <status> <code or null> [<part of the message>]
        start() {
          printf '%-48s\nsome date\nhttps://user:secret@cache.example\n' "$1" > "$log"
          run doctor alpha --json
          expect 0
          jq -e --arg status "$2" --arg code "$3" '.checks[] | select(.id == "last-start")
            | .status == $status and (.code // "null") == $code' stdout > /dev/null ||
            fail "last start should be: $2 $3"
          grep -qF -- "''${4:-}" stdout || fail "last start should say: $4"
          ! grep -q secret stdout stderr || fail "secret in the output"
        }

        run doctor alpha
        expect 0
        grep -q "^ok *last-start: alpha: there is no log" stdout || fail "no log"
        ! called "store info" || fail "doctor must be offline"

        start "Result: failed disk-full" warning disk-full "the disk was full"
        start "Result: failed no-executable" warning no-executable "see the option exe"
        start "Result: update-failed no-network" warning no-network "download of its update failed"
        start "Result: failed new-word" warning new-word
        start "Result: unfinished" warning unfinished "was cut off"
        exec {lock}> "$XDG_RUNTIME_DIR/deferred-apps/alpha.lock"
        flock "$lock"
        start "Result: unfinished" ok downloading
        start "Result: asking" ok asking "waits for your answer"
        exec {lock}>&-
        start "Result: asking" warning asking "was stopped"
        start "Result: stopped" warning stopped
        start "Result: update-stopped" ok update-stopped "you stopped the download of its update"
        start "Result: declined" ok declined
        start "Result: started" ok started "did not fail"
        # Logs of older launchers, and nonsense
        start "Mon Jan  1 00:00:00 UTC 2024" ok null
        printf 'Result: failed \033]0;evil\007' > "$log"
        run doctor alpha
        expect 0
        ! grep -q evil stdout || fail "printed the content of the log"

        # The disk was full, also for the log
        : > "$log"
        run doctor alpha
        expect 0
        grep -q "^warning *last-start: alpha: .*The disk may be full" stdout || fail "empty log"

        # Downloaded in the meantime: only a problem with the app itself is left
        echo "${installedAlpha}" > "$VALID"
        start "Result: failed disk-full" ok disk-full "By now, the app is downloaded"
        start "Result: unfinished" ok unfinished
        start "Result: failed no-executable" warning no-executable

        # The command knows every reason that a launcher writes
        codes=$(grep -rhoP '_deferred_CODE="\K[a-z-]+' ${../wrappers} | sort -u)
        [ "$(wc -w <<< "$codes")" -gt 20 ] || fail "found too few reasons"
        for code in $codes; do
          grep -q "^    \"$code\": " ${cli}/libexec/deferred-apps/doctor.py || fail "unknown reason: $code"
        done

        FAKE_NO_DAEMON=1 run doctor alpha
        expect 1
        grep -q "^error *nix: .*cannot connect" stdout || fail "Nix does not answer"
      '';

  # A real Nix with a store below $PWD. "alpha" is only in a binary cache.
  cli-real-nix =
    let
      real = pkgs.writeTextDir "bin/alpha" "from the cache";
      realProfile = mkProfile [
        {
          outPath = builtins.unsafeDiscardStringContext real.outPath;
          drvPath = null;
          gcRoot = true;
        }
        { name = "beta"; } # in no cache
        # By name: needs flakes, which the settings below do not enable
        (gamma // { flakeRef = "path:/build/flake"; })
      ];
    in
    mkCliCheck "cli-real-nix"
      {
        profiles = [ realProfile ];
        packages = [ pkgs.nix ];
        env.real = real;
      }
      ''
        rm fakes/*
        export NIX_CONF_DIR="$PWD/conf" NIX_LOG_DIR="$PWD/log" XDG_CACHE_HOME="$PWD/cache-home"
        mkdir "$NIX_CONF_DIR"
        cat > "$NIX_CONF_DIR/nix.conf" <<CONF
        experimental-features =
        substituters = file://$PWD/cache
        substitute = true
        require-sigs = false
        build-users-group =
        sandbox = false
        CONF

        [ "$PWD" = /build ] || ln -s "$PWD" /build
        mkdir flake
        cat > flake/flake.nix <<FLAKE
        {
          outputs = _: {
            packages.${pkgs.stdenv.hostPlatform.system}.sets.gamma = derivation {
              name = "gamma";
              system = "${pkgs.stdenv.hostPlatform.system}";
              builder = "/bin/sh";
            };
          };
        }
        FLAKE

        # Fill the cache from a first store
        first="local?root=$PWD/first"
        mkdir -p first/nix/store
        cp -r "$real" first/nix/store/
        nix-store --store "$first" --load-db < ${pkgs.closureInfo { rootPaths = [ real ]; }}/registration
        nix copy --extra-experimental-features nix-command --from "$first" --to "file://$PWD/cache" --no-check-sigs "$real"

        export NIX_REMOTE="local?root=$PWD/second" NIX_STATE_DIR="$PWD/second/nix/var/nix"
        run doctor --online
        expect 0
        run status --json
        expect 0
        json '.apps | map(.state) == ["not-downloaded", "not-downloaded", "not-downloaded"]'
        run size --json
        expect 1
        json '.apps[0].state == "download" and .apps[0].unpackedSize >= 0'
        json '.apps[1].state == "unavailable"'
        [ ! -e "second$real" ] || fail "size downloaded the package"

        run fetch alpha
        expect 0
        [ "$(cat "second$real/bin/alpha")" = "from the cache" ] || fail "not downloaded"
        run fetch beta
        expect 1
        run status alpha --json
        json '.apps[0] | .state == "downloaded" and .protected and .diskSize > 0'

        # Not a real garbage collection: this build itself mentions the path, and
        # Nix protects what running processes mention
        nix-store --gc --print-roots > roots
        grep -qF "$ROOTS/alpha" roots || fail "Nix does not know the root"
        run clean alpha --yes
        expect 0
        [ -e "second$real" ] || fail "clean must not delete packages"
        nix-store --gc --print-roots > roots
        ! grep -qF "$ROOTS/alpha" roots || fail "still protected after clean"
      '';
}
