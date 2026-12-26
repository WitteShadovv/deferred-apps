# Deferred Apps - recipe mode for flatnix
#
# flatnix builds its sandbox wrapper from the files of an app, so a normal
# flatnix wrapper needs the app at system build time. A "recipe" stores the
# wrapper's own derivation instead, without the app:
#
#   system build   recipe = flatnix's derivation as JSON, plus flatnix's tools
#   first launch   download the app, build the wrapper from the recipe, check
#                  that it really sandboxes the app, start it
#   later          ask Nix for the same path again (nothing to build), start it
#
# Everything runs outside the sandbox except the app itself. See docs/flatnix.md.
#
# This uses an internal attribute of flatnix (`flatnixSpec`), so it accepts
# only the version of it that it was tested with.
{ pkgs, lib }:

let
  # flatnixSpec.specVersion that recipes were tested with
  supportedSpecVersion = 1;

  inherit (import ../package.nix { inherit pkgs lib; }) keepsRecipe recipeOf;

  plain = builtins.unsafeDiscardStringContext;

  # The name by which flatnix sees the launcher of an app
  launcherName = name: "deferred-${name}";

  # Apply `f` to every string in a JSON-like value
  mapStrings =
    f: v:
    if builtins.isString v then
      f v
    else if builtins.isList v then
      map (mapStrings f) v
    else if builtins.isAttrs v then
      lib.mapAttrs (_: mapStrings f) v
    else
      v;

  # The recipe of one app.
  #
  #   name     launcher name, for messages
  #   package  the real package
  #   wrapped  the same package wrapped by flatnix, for example
  #            config.security.flatnix.wrapPackage package. Never built.
  #   exe      program to start
  #   desktopId  desktop entry to start, or null to pick it by program
  mkRecipe =
    {
      name,
      package,
      wrapped,
      exe,
      desktopId ? null,
    }:
    let
      fail = msg: throw "deferred-apps: '${name}' cannot run in flatnix's recipe mode: ${msg}";
      hint = ''
        Install it without deferred-apps, or add "${name}" to
        programs.deferredApps.flatnix.ignore to leave its launcher alone.'';

      spec = wrapped.flatnixSpec;

      checked =
        if package.flatnixWrapped or false then
          fail ''
            the package is already a flatnix wrapper. Pass the original package and
            set its permissions in security.flatnix.apps.''
        else if !(wrapped.flatnixWrapped or false) || !(wrapped ? flatnixSpec) then
          fail ''
            flatnix does not wrap this package (it is excluded, disabled or skipped in
            the flatnix configuration), so there is no sandbox to start it in.
            ${hint}''
        else if (spec.specVersion or null) != supportedSpecVersion then
          fail ''
            unknown flatnix spec version ${builtins.toJSON (spec.specVersion or null)}, this version of
            deferred-apps knows version ${toString supportedSpecVersion}. Update deferred-apps or flatnix.''
        else if (spec.fhsEnv or null) != null then
          fail ''
            it is an FHS package (buildFHSEnv), whose sandbox is made of parts that
            contain the app.
            ${hint}''
        else if (spec.propagated or [ ]) != [ ] then
          fail ''
            it propagates other packages into the profile (propagatedUserEnvPkgs).
            ${hint}''
        # `drvAttrs` and `flatnixSpec` are plain attributes that a package's
        # passthru could shadow: they must describe this very derivation
        else if
          (derivation wrapped.drvAttrs).drvPath != wrapped.drvPath || wrapped.drvAttrs.flatnix != spec
        then
          fail "its flatnix wrapper does not match its own description. ${hint}"
        else
          true;

      # flatnix's derivation, without the context of the app: that keeps the
      # app and its .drv files out of the closure. The context of everything
      # else stays, so flatnix's tools are on the system before first launch.
      outputPaths = spec.package.outputs;
      appContext = lib.foldl' (acc: p: acc // builtins.getContext p) { } (lib.attrValues outputPaths);
      # One string can mention the app and something else, for example a search path
      dropApp =
        s:
        let
          context = builtins.getContext s;
        in
        if builtins.intersectAttrs appContext context == { } then
          s
        else
          builtins.appendContext (plain s) (removeAttrs context (lib.attrNames appContext));
      recipeAttrs = mapStrings dropApp wrapped.drvAttrs;

      # An output that nothing downloads, for example "''${pkgs.app.dev}" in a
      # setting of the app, would be missing when the wrapper is built
      otherOutputs =
        lib.filter (o: lib.hasInfix (plain o) (plain (builtins.toJSON (removeAttrs spec [ "package" ]))))
          (
            map (o: package.${o}.outPath) (
              lib.subtractLists (lib.attrNames outputPaths) (package.outputs or [ "out" ])
            )
          );

      recipe = {
        wrapper = recipeAttrs;
        appPaths = map plain (lib.attrValues outputPaths);
        check = {
          inherit desktopId;
          exe = plain exe;
          launcher = plain spec.launcher;
          python = "${pkgs.python3}/bin/python3";
          system = pkgs.stdenv.hostPlatform.system;
          name = "deferred-launch-${lib.strings.sanitizeDerivationName name}";
        };
      };
    in
    assert checked;
    assert lib.assertMsg (otherOutputs == [ ])
      "deferred-apps: '${name}' cannot run in flatnix's recipe mode: its flatnix settings refer to outputs of the package that are not downloaded: ${toString (map plain otherOutputs)}";
    pkgs.runCommand "deferred-recipe-${lib.strings.sanitizeDerivationName name}"
      {
        recipe = builtins.toJSON recipe;
        passAsFile = [ "recipe" ];
        preferLocalBuild = true;
        allowSubstitutes = false;
        passthru = {
          inherit (recipe) appPaths;
          # Names of the outputs in appPaths, for system.build.deferredApps
          appOutputs = lib.attrNames outputPaths;
          # Where flatnix itself takes Nix from: never a path that a user can
          # write to, and never PATH
          nixBin = dirOf spec.profileDefaults.tools.nixStore;
        };
      }
      ''
        mkdir "$out"
        cp "$recipePath" "$out/recipe.json"
        cp ${./flatnix-launch.nix} "$out/launch.nix"
        cp ${./flatnix-check.py} "$out/check.py"
      '';

  # Turn a launcher made by mkDeferredApp into one that starts the app through
  # its recipe. Icon, desktop entry and terminal command stay as they are, the
  # script behind them is replaced. A desktop entry keeps only its main action:
  # flatnix's entry of the app, which is not known yet, defines what is started.
  #
  #   launcher  result of mkDeferredApp
  #   recipe    result of mkRecipe for the same package
  #   options   the arguments of that mkDeferredApp call. An option that recipe
  #             mode does not support is an error, not ignored.
  #   ask       ask the user at the first launch whether to use the sandbox, see
  #             ../wrappers/ask-sandbox.sh. Without it, nothing leads out of it.
  useRecipe =
    {
      name,
      launcher,
      recipe,
      package,
      options ? { },
      ask ? false,
    }:
    let
      option =
        attr: default:
        let
          v = options.${attr} or null;
        in
        if v == null then default else v;
      unsupported =
        lib.optional (option "confirmDownload" "never" != "never") "confirmDownload"
        ++ lib.optional (option "minFreeSpaceMb" 0 != 0) "minFreeSpaceMb"
        ++ lib.optional (option "updates" "wait" != "wait") "updates = \"background\""
        ++ lib.optional (option "openAfterDownload" "always" != "always") "openAfterDownload"
        ++ lib.optional (option "actions" { } != { }) "actions";
      flag = b: if b then "1" else "0";
      read = import ./read-script.nix { inherit lib; };
      # The output with the program. A plain string, as in the launcher itself.
      inherit (launcher.deferred) outPath;
      config = {
        PNAME = name;
        DISPLAY_NAME = launcher.deferred.displayName;
        RECIPE = "${recipe}";
        APP_PATHS = recipe.appPaths;
        DRV_PATH =
          if option "recipeInLauncher" true && keepsRecipe (option "keepDrv" "unfree") package then
            recipeOf package
          else
            plain package.drvPath;
        STORE_DIR = builtins.storeDir;
        GC_ROOT = flag (option "gcRoot" false || option "keepFor" null != null);
        KEEP_FOR = flag (option "keepFor" null != null);
        SHOW_NOTIFICATION = flag (option "showNotification" true);
        NOTIFICATION_DETAIL = option "notificationDetail" "full";
        NIX_BIN = "${recipe.nixBin}";
        TOOLS_PATH = lib.makeBinPath (
          [
            pkgs.coreutils
            pkgs.libnotify
          ]
          ++ lib.optional ask pkgs.util-linuxMinimal
        );
      }
      // lib.optionalAttrs ask { PROGRAM = "${outPath}/bin/${launcher.deferred.exe}"; };
      script = pkgs.writeText "${launcherName name}-flatnix" (
        lib.concatStringsSep "\n" (
          [
            # -p: ignore $BASH_ENV and functions from the environment
            "#!${pkgs.bash}/bin/bash -p"
            (lib.toShellVars (lib.mapAttrs' (option: lib.nameValuePair "_deferred_${option}") config))
            ''
              _deferred_ICON="@icon@"
              _deferred_LAUNCH="@launch@"
            ''
            (read ../wrappers/flatnix.sh)
          ]
          ++ lib.optionals ask [
            "_deferred_EXEC_WORDS=(@words@)"
            (read ../wrappers/ask-sandbox.sh)
          ]
          ++ [
            ''
              main "$@"
            ''
          ]
        )
      );
      # For starts without a sandbox. Runs before the entry gets another command.
      readWords = lib.optionalString ask ''
        words=""
        for f in "$out"/share/applications/*.desktop; do
          [ ! -e "$f" ] ||
            words=$(${pkgs.python3}/bin/python3 -I ${./flatnix-exec-words.py} ${./flatnix-check.py} "$f")
        done
      '';
    in
    assert lib.assertMsg (unsupported == [ ])
      "deferred-apps: '${name}': flatnix's recipe mode does not support ${lib.concatStringsSep ", " unsupported}.";
    assert lib.assertMsg (!ask || lib.elem outPath recipe.appPaths)
      "deferred-apps: '${name}': flatnix.ask does not work for this package, because flatnix leaves out the output with its program.";
    launcher.overrideAttrs (old: {
      # The launcher needs all outputs that flatnix wraps, not just the one with
      # the program: tell the deferred-apps command
      manifestJson = "${lib.removeSuffix "}" old.manifestJson},\"outPaths\":${builtins.toJSON recipe.appPaths}${lib.optionalString ask ",\"sandboxQuestion\":true"}}";
      buildCommand = old.buildCommand + ''

        # ---- flatnix recipe mode (lib/flatnix-recipe.nix) ----
        ${readWords}
        recipeLauncher="$out/libexec/"${lib.escapeShellArg (launcherName name)}
        test -x "$recipeLauncher"

        # The icon is an absolute path or a name, see mkDeferredApp
        recipeIcon=""
        for f in "$out"/share/applications/*.desktop; do
          [ -e "$f" ] || continue
          recipeIcon=$(sed -n 's/^Icon=//p' "$f" | head -n 1)
          # Desktop launches use flatnix's desktop command: it hands opened
          # files to the sandbox, the terminal command does not
          grep -qF "Exec=$recipeLauncher" "$f"
          awk -v exec="Exec=$recipeLauncher-desktop %U" '
            /^\[/ { main = ($0 == "[Desktop Entry]") }
            main && /^Exec=/ { print exec; next }
            main && !/^Actions=/ { print }
          ' "$f" > recipe.desktop
          cat recipe.desktop > "$f"
        done
        recipeIcon=$(printf '%s' "$recipeIcon" | sed 's/[\\"$`]/\\&/g')

        rm "$recipeLauncher"
        for launch in terminal desktop; do
          [ "$launch" = terminal ] || [ -d "$out/share/applications" ] || continue
          target="$recipeLauncher"
          [ "$launch" = terminal ] || target="$recipeLauncher-desktop"
          substitute ${script} "$target" \
            --replace-fail '@icon@' "$recipeIcon" \
            --replace-fail '@launch@' "$launch"
          ${lib.optionalString ask ''substituteInPlace "$target" --replace-fail '@words@' "$words"''}
          chmod +x "$target"
        done
      '';
      passthru = (old.passthru or { }) // {
        deferredFlatnixRecipe = recipe;
        deferred =
          old.passthru.deferred
          // {
            outPaths = recipe.appPaths;
          }
          // lib.optionalAttrs ask { sandboxQuestion = true; };
      };
    });
in
{
  inherit
    launcherName
    mkRecipe
    useRecipe
    supportedSpecVersion
    ;
}
