# What a launcher consists of: the script, the chosen output, icon and category.
{
  pkgs,
  lib,
  helpers,
  harness,
  ...
}:

let
  inherit (helpers) mkBuildCheck mkCheck;
  inherit (harness)
    mockPackage
    packageApp
    pnameApp
    mkRuntimeCheck
    mkShellcheck
    ;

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

  # Icon theme with one PNG-only and one SVG icon, a toolbar symbol, and an app
  # icon in the other common directory order
  fakeIconTheme = pkgs.runCommand "fake-icon-theme" { } ''
    apps="$out/share/icons/Fake/64x64/apps"
    mkdir -p "$apps"
    printf '\211PNG' > "$apps/only-png.png"
    printf '<svg/>' > "$apps/only-svg.svg"
    # In two sizes and two formats
    mkdir -p "$out/share/icons/Fake/16x16/apps"
    printf 'large' > "$apps/several.svg"
    printf 'png' > "$apps/several.png"
    printf 'small' > "$out/share/icons/Fake/16x16/apps/several.svg"
    mkdir -p "$out/share/icons/Fake/64x64/actions" "$out/share/icons/Fake/apps/64"
    printf '<svg/>' > "$out/share/icons/Fake/64x64/actions/only-action.svg"
    printf '<svg/>' > "$out/share/icons/Fake/apps/64/other-order.svg"
  '';
  fakeIconLib = import ../../package.nix {
    inherit pkgs lib;
    iconThemePackage = fakeIconTheme;
    iconThemeName = "Fake";
  };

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
in
{
  # ===========================================================================
  # SCRIPT STRUCTURE
  # ===========================================================================

  # Launchers have the same code as ../../wrappers, only without the comments
  wrapper-comments =
    let
      read = import ../../lib/read-script.nix { inherit lib; };
      short = name: pkgs.writeText name (read (../../wrappers + "/${name}"));
    in
    pkgs.runCommand "check-wrapper-comments" { } ''
      ${lib.concatMapStrings
        (name: ''
          "$BASH" --pretty-print ${../../wrappers + "/${name}"} > full
          "$BASH" --pretty-print ${short name} > short
          [ -s full ] && diff -B full short || { echo "FAIL: ${name} has other code"; exit 1; }
          if grep -v "# shellcheck " ${short name} | grep "^[[:space:]]*#"; then
            echo "FAIL: ${name} has comments"; exit 1
          fi
        '')
        [
          "prelude.sh"
          "directories.sh"
          "quick.sh"
          "running.sh"
          "common.sh"
          "open.sh"
          "archive.sh"
          "update.sh"
          "package.sh"
          "pname.sh"
          "flatnix.sh"
          "ask-sandbox.sh"
        ]
      }
      touch $out
    '';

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
        desktopName = ''"Fake" costs $5 `touch pwned` \ $(touch pwned)'';
      })
      ''
        launch
        launched ""
        called 'Starting "Fake" costs $5 `touch pwned` \ $(touch pwned)...' || fail "name was changed"
        called '/icons/$(touch pwned-icon).png' || fail "icon was changed"
        [ ! -e pwned ] && [ ! -e pwned-icon ] || fail "option value was executed"
      '';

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

  # An SVG in the best size
  wrapper-icon-size =
    mkBuildCheck "wrapper-icon-size"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "several";
      })
      ''
        grep -qx large "$drvPath/share/icons/hello.svg" || { echo "FAIL: not the 64x64 SVG"; exit 1; }
      '';

  # A toolbar symbol with the name of the app is not its icon
  wrapper-icon-not-from-actions =
    mkBuildCheck "wrapper-icon-not-from-actions"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-action";
      })
      ''
        grep -qx 'Icon=only-action' "$drvPath/share/applications/hello.desktop" || { echo "FAIL: symbol used as icon"; exit 1; }
        test -z "$(ls "$drvPath/share/icons")" || { echo "FAIL: symbol copied"; exit 1; }
      '';

  wrapper-icon-other-directory-order =
    mkBuildCheck "wrapper-icon-other-directory-order"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "other-order";
      })
      ''
        test -f "$drvPath/share/icons/hello.svg" || { echo "FAIL: icon missing"; exit 1; }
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
