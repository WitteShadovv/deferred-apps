# Collision detection tests
#
# Two apps must not share a command, a name or a desktop entry.
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) deferredAppsLib mkChecks;
  inherit (deferredAppsLib) detectCollisions detectTerminalCollisions;

  finds = text: message: message != null && lib.hasInfix text message;

  # Two apps by name with the same command
  sameCommand = second: [
    {
      pname = "app1";
      exe = "same-cmd";
    }
    (
      {
        pname = "python313Packages.numpy";
        exe = "same-cmd";
      }
      // second
    )
  ];
  sameName = second: [
    {
      pname = "hello";
      exe = "one";
    }
    (
      {
        pname = "hello";
        exe = "two";
      }
      // second
    )
  ];
  sameEntry = second: [
    {
      pname = "one";
      exe = "one";
    }
    (
      {
        pname = "two";
        exe = "two";
        desktopId = "one.desktop";
      }
      // second
    )
  ];
in
{
  collision-terminal = mkChecks "collision-terminal" {
    "different commands" =
      detectTerminalCollisions [
        "hello"
        { pname = "python313Packages.numpy"; }
        {
          pname = "tree";
          exe = null;
        }
        {
          pname = "cowsay";
          exe = null;
        }
      ] == null;
    "same command" = finds "same-cmd" (detectTerminalCollisions (sameCommand { }));
    "one without a command" =
      detectTerminalCollisions (sameCommand {
        createTerminalCommand = false;
      }) == null;
    # hello has the program hello
    "command from nixpkgs" = finds "hello" (detectTerminalCollisions [
      {
        pname = "hello";
        exe = null;
      }
      {
        pname = "app2";
        exe = "hello";
      }
    ]);
    # They share the lowercase name
    "other case" = finds "Terminal command collision" (
      detectCollisions (sameCommand {
        exe = "Same-CMD";
      })
    );
  };

  collision-names = mkChecks "collision-names" {
    "same name" = finds "App name collision" (
      detectCollisions (sameName {
        cliOnly = true;
      })
    );
    "same desktop entry" = finds "Desktop file collision" (
      detectCollisions (sameEntry {
        cliOnly = null;
      })
    );
    "one without a desktop entry" =
      detectCollisions (sameEntry {
        cliOnly = true;
      }) == null;
  };

  # All functions for several apps stop
  collision-batch =
    let
      stops = apps: !(builtins.tryEval (map (app: app.drvPath) apps)).success;
      inherit (deferredAppsLib) mkDeferredAppsAdvanced;
      twice = app: [
        app
        app
      ];
    in
    mkChecks "collision-batch" {
      mkDeferredApps = stops (deferredAppsLib.mkDeferredApps (twice "hello"));
      mkDeferredAppsFrom = stops (deferredAppsLib.mkDeferredAppsFrom "nixpkgs" (twice "hello"));
      mkDeferredPackages = stops (deferredAppsLib.mkDeferredPackages (twice pkgs.hello));
      "mkDeferredAppsAdvanced, same name" = stops (mkDeferredAppsAdvanced (sameName { }));
      "mkDeferredAppsAdvanced, same command" = stops (mkDeferredAppsAdvanced [
        {
          package = pkgs.cowsay;
          exe = "conflict";
        }
        {
          pname = "hello";
          exe = "conflict";
        }
      ]);
      "mkDeferredAppsAdvanced, no collision" =
        !stops (mkDeferredAppsAdvanced [
          { package = pkgs.cowsay; }
          { pname = "hello"; }
        ]);
    };
}
