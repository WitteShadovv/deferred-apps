# Wrapper runtime tests
#
# These tests run the generated wrapper scripts against fake `nix`, `nix-store`
# and `notify-send` commands, so they need neither a network nor a Nix daemon.
#
# The fakes append their arguments to $CALLS. What they do is controlled by
# environment variables:
#   FAKE_PRESENT=1  the pname-mode package is already in the store
#   FAKE_FAIL=1     every download fails with "error: fake download failure"
#
# Package-mode wrappers are generated for a mock package whose store paths start
# with /@store@. `useWrapper` rewrites that prefix to a writable directory, so a
# test decides whether the package is "in the store".
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) deferredAppsLib mkBuildCheck mkCheck;

  mockPackage = {
    type = "derivation";
    pname = "fake";
    name = "fake-1.0";
    outPath = "/@store@/fake-out";
    drvPath = "/@store@/fake.drv";
    meta.mainProgram = "fake";
  };

  # The executable of this package is not in its default output
  mockMultiOutput = mockPackage // {
    outputs = [
      "out"
      "bin"
    ];
    out = mockPackage;
    bin = mockPackage // {
      outPath = "/@store@/fake-bin";
    };
  };

  packageApp = args: deferredAppsLib.mkDeferredApp ({ package = mockPackage; } // args);
  pnameApp = args: deferredAppsLib.mkDeferredApp ({ pname = "hello"; } // args);

  # Icon theme with one PNG-only and one SVG icon
  fakeIconTheme = pkgs.runCommand "fake-icon-theme" { } ''
    apps="$out/share/icons/Fake/64x64/apps"
    mkdir -p "$apps"
    printf '\211PNG' > "$apps/only-png.png"
    printf '<svg/>' > "$apps/only-svg.svg"
  '';
  fakeIconLib = import ../package.nix {
    inherit pkgs lib;
    iconThemePackage = fakeIconTheme;
    iconThemeName = "Fake";
  };

  harness = ''
    fail() {
      echo "FAIL: $1"
      for log in "$CALLS" stdout stderr; do
        echo "--- $log"
        cat "$log" 2>/dev/null || true
      done
      exit 1
    }
    called() { grep -qF -- "$1" "$CALLS"; }
    count() { grep -cF -- "$1" "$CALLS" || true; }

    export HOME="$PWD/home" CALLS="$PWD/calls" STORE="$PWD/store"
    unset XDG_DATA_HOME
    ROOTS="$HOME/.local/share/deferred-apps/gcroots"
    mkdir -p "$HOME" "$STORE" fakes
    touch "$CALLS"

    # Put a package into the fake store
    install_fake() {
      mkdir -p "$1/bin"
      printf '#!%s\necho "launched: $*"\n' "$BASH" > "$1/bin/fake"
      chmod +x "$1/bin/fake"
    }
    export -f install_fake

    cat > fakes/notify-send <<'FAKE'
    echo "notify-send $*" >> "$CALLS"
    echo "fake notify-send noise" >&2
    FAKE

    cat > fakes/nix-store <<'FAKE'
    echo "nix-store $*" >> "$CALLS"
    root=""
    paths=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --add-root) root="$2"; shift ;;
        --*|-r) ;;
        *) paths+=("$1") ;;
      esac
      shift
    done
    if [ "''${FAKE_FAIL:-}" = 1 ]; then
      echo "error: fake download failure" >&2
      exit 1
    fi
    n=1
    for path in "''${paths[@]}"; do
      case "$path" in *$'\n'*) echo "error: bad path" >&2; exit 1 ;; esac
      [ -n "$root" ] || install_fake "$path"
      if [ -n "$root" ]; then
        if [ "$n" = 1 ]; then ln -sfn "$path" "$root"; else ln -sfn "$path" "$root-$n"; fi
        n=$((n + 1))
      fi
      echo "$path"
    done
    FAKE

    cat > fakes/nix <<'FAKE'
    echo "nix $*" >> "$CALLS"
    case "$1" in
      path-info)
        [ "''${FAKE_PRESENT:-}" = 1 ] || { echo "error: not valid" >&2; exit 1; }
        echo "$STORE/hello"
        ;;
      build)
        if [ "''${FAKE_FAIL:-}" = 1 ]; then
          echo "error: fake download failure" >&2
          exit 1
        fi
        printf '%s\n' "$STORE/hello" "$STORE/hello-man"
        ;;
      shell)
        while [ "$1" != --command ]; do shift; done
        shift 2
        echo "launched: $*"
        ;;
    esac
    FAKE

    for fake in fakes/*; do
      { echo "#!$BASH"; cat "$fake"; } > tmp-fake
      cat tmp-fake > "$fake"
      chmod +x "$fake"
    done
    export PATH="$PWD/fakes:$PATH"

    # Copy the wrapper and point it at the fake store
    useWrapper() {
      sed "s|/@store@|$STORE|g" "$1" > wrapper
      chmod +x wrapper
    }

    # Run the wrapper; the exit status ends up in $status
    launch() {
      status=0
      : > "$CALLS"
      ./wrapper "$@" > stdout 2> stderr || status=$?
      # Notifications are sent in the background
      sleep 0.2
    }
    launched() {
      [ "$status" = 0 ] || fail "wrapper exited with $status"
      [ "$(cat stdout)" = "launched: $1" ] || fail "stdout should only be the app's output"
    }
  '';

  mkRuntimeCheck =
    name: drv: script:
    mkBuildCheck name drv ''
      ${harness}
      useWrapper "$drvPath"/libexec/deferred-*
      ${script}
    '';

  # Checks that hold for both modes
  mkShebangCheck =
    name: drv:
    mkRuntimeCheck name drv ''
      # The kernel only runs a script whose very first bytes are "#!"
      [ "$(head -c 2 wrapper)" = "#!" ] || fail "script does not start with a shebang"
      interpreter=$(head -n 1 wrapper | cut -c3-)
      case "$interpreter" in
        *env*) fail "shebang depends on env: $interpreter" ;;
      esac

      # Works when started by a plain POSIX shell or by bash called "sh"
      launch "a b" c
      launched "a b c"
      (exec -a sh "$BASH" ./wrapper "a b" c) > stdout 2> stderr || fail "bash as sh"
      launched "a b c"
    '';

  mkShellcheck =
    name: drv:
    pkgs.runCommand "check-${name}" { nativeBuildInputs = [ pkgs.shellcheck-minimal ]; } ''
      shellcheck ${drv}/libexec/deferred-*
      touch $out
    '';
  mkManifestCheck =
    name: drv: expected:
    pkgs.runCommand "check-${name}"
      {
        nativeBuildInputs = [ pkgs.jq ];
        # Not toJSON of the whole set: a set with an outPath becomes just that path
        expected = lib.concatLines (
          lib.mapAttrsToList (name: value: "${name}=${builtins.toJSON value}") expected
        );
      }
      ''
        jq -r 'to_entries | sort_by(.key)[] | "\(.key)=\(.value | tojson)"' \
          ${drv}/share/deferred-apps/apps.d/${expected.name}.json > actual
        diff <(printf '%s' "$expected") actual
        touch $out
      '';
in
{
  # ===========================================================================
  # SCRIPT STRUCTURE
  # ===========================================================================

  wrapper-shebang-package = mkShebangCheck "wrapper-shebang-package" (packageApp { });
  wrapper-shebang-pname = mkShebangCheck "wrapper-shebang-pname" (pnameApp { });

  # Lint the scripts exactly as they are installed
  wrapper-shellcheck-package = mkShellcheck "wrapper-shellcheck-package" (packageApp { });
  wrapper-shellcheck-pname = mkShellcheck "wrapper-shellcheck-pname" (pnameApp { });

  # Option values are data: the shell must not expand them
  wrapper-values-are-literal =
    mkRuntimeCheck "wrapper-values-are-literal"
      (packageApp {
        icon = "/icons/$(touch pwned-icon).png";
        notificationTitle = ''"{app}" costs $5 `touch pwned` \ $(touch pwned)'';
      })
      ''
        launch
        launched ""
        called '"fake" costs $5 `touch pwned` \ $(touch pwned)' || fail "title was changed"
        called '/icons/$(touch pwned-icon).png' || fail "icon was changed"
        [ ! -e pwned ] && [ ! -e pwned-icon ] || fail "option value was executed"
      '';

  # ===========================================================================
  # NOTIFICATIONS
  # ===========================================================================

  # "Downloading" is shown when, and only when, there is something to download
  wrapper-notify-package = mkRuntimeCheck "wrapper-notify-package" (packageApp { }) ''
    launch
    launched ""
    [ "$(count notify-send)" = 1 ] || fail "first launch should notify once"
    launch
    launched ""
    [ "$(count notify-send)" = 0 ] || fail "second launch should not notify"
  '';

  wrapper-notify-pname = mkRuntimeCheck "wrapper-notify-pname" (pnameApp { }) ''
    launch
    launched ""
    [ "$(count notify-send)" = 1 ] || fail "first launch should notify once"
    export FAKE_PRESENT=1
    launch
    launched ""
    [ "$(count notify-send)" = 0 ] || fail "should not notify when the package is present"
  '';

  wrapper-notify-disabled =
    mkRuntimeCheck "wrapper-notify-disabled" (pnameApp { showNotification = false; })
      ''
        launch
        launched ""
        FAKE_FAIL=1 launch
        [ "$status" != 0 ] || fail "should fail"
        ! called notify-send || fail "notifications are disabled"
      '';

  # ===========================================================================
  # FAILURES
  # ===========================================================================

  wrapper-failure-package = mkRuntimeCheck "wrapper-failure-package" (packageApp { }) ''
    FAKE_FAIL=1 launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    grep -q "fake download failure" stderr || fail "error of nix-store is hidden"
    [ ! -s stdout ] || fail "stdout should stay clean"
    [ "$(count notify-send)" = 2 ] || fail "expected a start and a failure notification"
    ! grep -q "notify-send noise" stderr || fail "notify-send should be silent"
    called "Failed to start fake" || fail "no failure notification"
  '';

  wrapper-failure-pname = mkRuntimeCheck "wrapper-failure-pname" (pnameApp { }) ''
    FAKE_FAIL=1 launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    grep -q "fake download failure" stderr || fail "error of nix build is hidden"
    [ ! -s stdout ] || fail "stdout should stay clean"
    called "Failed to start hello" || fail "no failure notification"
    ! called "nix shell" || fail "should not go on after a failed download"
  '';

  # The package has no executable with the configured name
  wrapper-failure-missing-exe =
    mkRuntimeCheck "wrapper-failure-missing-exe" (packageApp { exe = "other"; })
      ''
        launch
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        grep -q "bin/other" stderr || fail "message should name the executable"
        called "Failed to start fake" || fail "no failure notification"
      '';

  # ===========================================================================
  # GC ROOTS
  # ===========================================================================

  wrapper-gcroot-package = mkRuntimeCheck "wrapper-gcroot-package" (packageApp { gcRoot = true; }) ''
    # Dangling root: the package is gone and must be reported as a download
    mkdir -p "$ROOTS"
    ln -s "$STORE/fake-out" "$ROOTS/fake"
    launch
    launched ""
    [ "$(count notify-send)" = 1 ] || fail "dangling root counted as available"
    called "--add-root" || fail "root should be registered again after a download"

    launch
    launched ""
    ! called "nix-store" || fail "nothing to do when root and package are present"

    # Root of an older version: the present package needs its own root
    mkdir "$STORE/fake-old"
    ln -sfn "$STORE/fake-old" "$ROOTS/fake"
    launch
    launched ""
    [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "root still points to the old version"
  '';

  wrapper-gcroot-pname = mkRuntimeCheck "wrapper-gcroot-pname" (pnameApp { gcRoot = true; }) ''
    mkdir -p "$ROOTS"
    ln -s "$STORE/gone" "$ROOTS/hello"
    launch
    launched ""
    [ "$(count notify-send)" = 1 ] || fail "dangling root counted as available"

    # `nix build` prints one line for each output
    [ "$(readlink "$ROOTS/hello")" = "$STORE/hello" ] || fail "no root for the first output"
    [ "$(readlink "$ROOTS/hello-2")" = "$STORE/hello-man" ] || fail "no root for the second output"
  '';

  # ===========================================================================
  # MANIFEST
  # ===========================================================================

  wrapper-manifest-package =
    mkManifestCheck "wrapper-manifest-package"
      (deferredAppsLib.mkDeferredApp {
        package = pkgs.hello;
        gcRoot = true;
      })
      {
        schema = 1;
        name = "hello";
        displayName = "Hello";
        mode = "package";
        outPath = builtins.unsafeDiscardStringContext pkgs.hello.outPath;
        drvPath = builtins.unsafeDiscardStringContext pkgs.hello.drvPath;
        flakeRef = null;
        attr = null;
        exe = "hello";
        desktopId = "hello.desktop";
        cliOnly = false;
        gcRoot = true;
      };

  wrapper-manifest-pname =
    mkManifestCheck "wrapper-manifest-pname"
      (deferredAppsLib.mkDeferredApp {
        pname = "python313Packages.numpy";
        exe = "f2py";
        cliOnly = true;
      })
      {
        schema = 1;
        name = "python313Packages.numpy";
        displayName = "Python313Packages.numpy";
        mode = "pname";
        outPath = null;
        drvPath = null;
        flakeRef = "nixpkgs";
        attr = "python313Packages.numpy";
        exe = "f2py";
        desktopId = null;
        cliOnly = true;
        gcRoot = false;
      };

  # ===========================================================================
  # OUTPUTS, ICONS, CATEGORIES
  # ===========================================================================

  wrapper-multi-output =
    mkRuntimeCheck "wrapper-multi-output" (packageApp { package = mockMultiOutput; })
      ''
        launch
        launched ""
        called "fake-bin" || fail "should fetch the bin output"
      '';

  # An output the user picked explicitly is kept
  wrapper-explicit-output =
    mkRuntimeCheck "wrapper-explicit-output"
      (packageApp {
        package = mockMultiOutput // {
          outputSpecified = true;
        };
      })
      ''
        launch
        launched ""
        called "fake-out" || fail "should fetch the output the user picked"
      '';

  wrapper-icon-png =
    mkBuildCheck "wrapper-icon-png"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-png";
      })
      ''
        icon=$(grep '^Icon=' "$drvPath/share/applications/hello.desktop" | cut -d= -f2)
        test "$icon" = "$drvPath/share/icons/hello.png" || { echo "FAIL: PNG icon named $icon"; exit 1; }
        test -f "$icon" || { echo "FAIL: icon missing"; exit 1; }
        grep -qF "ICON=\"$icon\"" "$drvPath/libexec/deferred-hello" || { echo "FAIL: wrapper icon"; exit 1; }
      '';

  wrapper-icon-svg =
    mkBuildCheck "wrapper-icon-svg"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-svg";
      })
      ''
        test -f "$drvPath/share/icons/hello.svg" || { echo "FAIL: SVG icon missing"; exit 1; }
      '';

  # Both modules and the library must agree on the default category
  wrapper-category-module-default =
    let
      eval = helpers.evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps.hello = { };
        };
      };
    in
    mkCheck "wrapper-category-module-default" (
      eval.config.programs.deferredApps.extraApps.hello.categories == [ "Utility" ]
    );
}
