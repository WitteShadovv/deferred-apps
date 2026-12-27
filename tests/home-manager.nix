# Home Manager module integration tests
#
# Only what differs from NixOS. module-apps in module.nix compares the launchers of both.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers)
    evalHomeModule
    homeManagerSource
    mkCheck
    ;
in
{
  # ===========================================================================
  # ICON THEME TESTS
  # ===========================================================================

  # Test: the icon theme is only installed on request, and no variable pretends
  # to select it (GTK does not read GTK_ICON_THEME)
  hm-module-iconTheme-default-off =
    let
      evalWith =
        extra:
        evalHomeModule {
          programs.deferredApps = {
            enable = true;
            apps = [ "hello" ];
          }
          // extra;
        };
      hasPapirus = eval: lib.any (pkg: lib.hasInfix "papirus" (pkg.name or "")) eval.config.home.packages;
      enabled = evalWith { iconTheme.enable = true; };
    in
    mkCheck "hm-module-iconTheme-default-off" (
      !hasPapirus (evalWith { })
      && hasPapirus enabled
      # Launchers without an icon do not need it
      && !hasPapirus (evalWith {
        apps = [ ];
        cliApps = [ "hello" ];
        iconTheme.enable = true;
      })
      && !(enabled.config.home.sessionVariables ? GTK_ICON_THEME)
    );

  # ===========================================================================
  # REAL HOME MANAGER
  # ===========================================================================

  # Test: the module inside the real Home Manager, up to the finished profile.
  # Home Manager builds the profile without ignoring collisions, so this also
  # proves that a wrapper can be installed next to the real package.
  hm-real-profile =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = { config, ... }: {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
            packages = [ pkgs.hello ];
          };
          # As in docs/options.md
          xdg.autostart = {
            enable = true;
            entries =
              let
                app = config.programs.deferredApps.launchers.cowsay;
              in
              [ "${app}/share/applications/${app.deferred.desktopId}" ];
          };
          # Not needed here and slow to build
          manual.manpages.enable = false;
          programs.man.enable = false;
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
            cliApps = [ "tree" ];
            extraApps.cowsay.desktopName = "Cow";
            keepFor = "60d";
          };
        };
      };
      timer = eval.config.systemd.user.timers.deferred-apps-keep-for-home;
      service = eval.config.systemd.user.services.deferred-apps-keep-for-home;
    in
    assert timer.Install.WantedBy == [ "timers.target" ];
    # The NixOS module has units of this name, which would never run for this user
    assert !(eval.config.systemd.user.services ? deferred-apps-keep-for);
    pkgs.runCommand "check-hm-real-profile" { } ''
      grep -q -- "-name hello -mmin +86400 " ${toString service.Service.ExecStart} ||
        { echo "FAIL: no rule for hello"; exit 1; }
      # Nor may the two overwrite their lists of apps
      grep -q -- " ../keep-for-home.new ../keep-for-home ||$" ${toString service.Service.ExecStart} ||
        { echo "FAIL: writes the list of the NixOS module"; exit 1; }
      grep -q '^Exec=.*/libexec/deferred-cowsay' ${eval.config.xdg.configFile.autostart.source}/cowsay.desktop ||
        { echo "FAIL: cowsay does not start at login"; exit 1; }
      cd ${eval.config.home.path}
      fail() { echo "FAIL: $1"; exit 1; }
      grep -qx 'Name=Cow' share/applications/cowsay.desktop || fail "desktop file not linked"
      for app in hello tree cowsay; do
        test -f share/deferred-apps/apps.d/$app.json || fail "manifest of $app not linked"
      done
      test "$(readlink -f bin/hello)" = ${pkgs.hello}/bin/hello || fail "the wrapper hides the real hello"
      test "$(basename "$(readlink -f bin/tree)")" = deferred-tree || fail "tree is not deferred"
      touch $out
    '';

  # Test: the user has a notify-send of their own. Home Manager fails if two packages of
  # the same priority have the same file.
  hm-real-own-notify-send =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
            packages = [ (pkgs.writeShellScriptBin "notify-send" "echo own") ];
          };
          manual.manpages.enable = false;
          programs.man.enable = false;
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
          };
        };
      };
    in
    pkgs.runCommand "check-hm-real-own-notify-send" { } ''
      [ "$(${eval.config.home.path}/bin/notify-send)" = own ] || { echo "FAIL: not the one of the user"; exit 1; }
      touch $out
    '';

  # Test: warnings reach a real Home Manager
  hm-updates-warning =
    let
      eval = import "${homeManagerSource}/modules" {
        inherit pkgs;
        configuration = {
          imports = [ ../modules/home-manager.nix ];
          home = {
            username = "testuser";
            homeDirectory = "/home/testuser";
            stateVersion = "25.11";
          };
          programs.deferredApps = {
            enable = true;
            packages = [ pkgs.hello ];
            updates = "background";
            showNotification = false;
          };
        };
      };
    in
    mkCheck "hm-updates-warning" (lib.any (lib.hasInfix "off for: hello") eval.config.warnings);

  # Test: with useUserPackages, NixOS builds the profile and does not link the
  # manifests, so they have to be somewhere else
  hm-real-user-packages =
    let
      user =
        useUserPackages:
        (helpers.evalModule {
          imports = [ "${homeManagerSource}/nixos" ];
          users.users.alice.isNormalUser = true;
          home-manager = {
            inherit useUserPackages;
            useGlobalPkgs = true;
            users.alice = {
              imports = [ ../modules/home-manager.nix ];
              home.stateVersion = "25.11";
              manual.manpages.enable = false;
              programs.man.enable = false;
              programs.deferredApps = {
                enable = true;
                packages = [ pkgs.hello ];
                cliApps = [ "tree" ];
              };
            };
          };
        }).config.home-manager.users.alice;
      file = "${(user true).xdg.dataHome}/deferred-apps/apps.d";
      files =
        lib.mapAttrs' (_: file: lib.nameValuePair (toString file.target) file.source)
          (user true).home.file;
      target = lib.removePrefix "/home/alice/" file;
    in
    assert !(lib.any (lib.hasInfix "deferred-apps") (lib.attrNames (user false).home.file));
    pkgs.runCommand "check-hm-real-user-packages" { } ''
      test "$(ls ${files.${target}} | tr '\n' ' ')" = "hello.json tree.json " || \
        { echo "FAIL: manifests missing"; exit 1; }
      touch $out
    '';

  # ===========================================================================
  # MODULE ENABLE/DISABLE TESTS
  # ===========================================================================

  # Test: HM module disabled (enable = false)
  hm-module-disabled =
    let
      eval = evalHomeModule {
        programs.deferredApps = {
          enable = false;
          apps = [ "hello" ];
        };
      };
      # home.packages should not contain deferred-hello
      hasDeferred = lib.any (
        pkg: lib.hasInfix "deferred-hello" (pkg.name or "")
      ) eval.config.home.packages;
    in
    mkCheck "hm-module-disabled" (!hasDeferred);
}
