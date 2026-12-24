# System fetch service and confined-login warning: evaluation, and the service
# script run against a fake nix-store. ./vm/system-fetch.nix tests the real thing.
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) evalModule mkCheck;

  modules = [
    ../modules/system-fetch.nix
    ../modules/confined-logins.nix
  ];

  evalWith =
    extra: deferredApps:
    (evalModule {
      imports = modules ++ extra;
      programs.deferredApps = {
        enable = true;
      }
      // deferredApps;
    }).config;
  eval = evalWith [ ];

  basic = eval {
    packages = [ pkgs.hello ];
    cliPackages = [ pkgs.jq ];
    apps = [ "cowsay" ];
    extraApps.my-tree = {
      package = pkgs.tree;
      gcRoot = true;
    };
    systemFetch.enable = true;
  };
  socket = basic.systemd.sockets.deferred-apps-fetch.socketConfig;
  service = basic.systemd.services."deferred-apps-fetch@";
  failed = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  mentions = text: lib.any (lib.hasInfix text);

  # The options of nixos-selinux that the modules look at
  selinuxStub =
    selinux:
    { lib, ... }:
    let
      mk = default: lib.mkOption { inherit default; };
    in
    {
      options.security.selinux = {
        enable = mk true;
        nixForConfinedLogins = mk false;
        logins = mk { bob = "user_u"; };
        policy.extraRules = mk "";
        policy.extraFileContexts = mk "";
        fhsEquivalents = mk [ ];
      };
      config.security.selinux = selinux;
    };
  onSelinux = selinux: evalWith [ (selinuxStub selinux) ];
  confinedWarnings =
    config: lib.filter (lib.hasInfix "confined by SELinux (security.selinux.logins)") config.warnings;

  exec = service.serviceConfig.ExecStart;
in
{
  system-fetch-off-by-default =
    let
      config = eval { packages = [ pkgs.hello ]; };
    in
    mkCheck "system-fetch-off-by-default" (
      !(config.systemd.sockets ? deferred-apps-fetch)
      && !(config.systemd.services ? "deferred-apps-fetch@")
      && !(config.users.users ? deferred-apps-fetch)
      && !lib.hasInfix "deferred-apps" config.nix.extraOptions
    );

  # extraApps wins over a name in a list, as in the launchers
  system-fetch-registry =
    let
      inherit (basic.programs.deferredApps.systemFetch) registry;
      # Per-app settings for a package from a list
      overridden =
        (eval {
          packages = [ pkgs.hello ];
          gcRoot = true;
          extraApps.hello.gcRoot = false;
        }).programs.deferredApps.systemFetch.registry;
      # keepFor of an app wins over the global gcRoot, but the service cannot offer it
      expiring = eval {
        packages = [
          pkgs.hello
          pkgs.jq
        ];
        gcRoot = true;
        extraApps.hello.keepFor = "60d";
        systemFetch.enable = true;
      };
      warnings = lib.filter (lib.hasInfix "keepFor does not work");
      global = eval {
        packages = [
          pkgs.hello
          pkgs.jq
        ];
        keepFor = "60d";
        extraApps.jq.gcRoot = true;
        systemFetch.enable = true;
      };
    in
    mkCheck "system-fetch-registry" (
      !expiring.programs.deferredApps.systemFetch.registry.hello.gcRoot
      && expiring.programs.deferredApps.systemFetch.registry.jq.gcRoot
      && lib.length (warnings expiring.warnings) == 1
      && lib.hasInfix "at any time: hello\n" (lib.head (warnings expiring.warnings))
      && lib.hasInfix "at any time: hello\n" (lib.head (warnings global.warnings))
      && warnings basic.warnings == [ ]
      &&
        lib.attrNames registry == [
          "hello"
          "jq"
          "my-tree"
        ]
      && registry.hello.path == "${pkgs.hello}"
      && !(builtins.hasContext registry.hello.path)
      && registry.jq.path == (lib.getBin pkgs.jq).outPath
      && !registry.hello.gcRoot
      && registry.my-tree.gcRoot
      && !overridden.hello.gcRoot
      && basic.environment.etc ? "deferred-apps/registry"
      && failed basic == [ ]
    );

  # The unit must not contain the apps, or they would be installed after all
  system-fetch-closure = helpers.mkClosureCheck "system-fetch-closure" (pkgs.writeText "unit" exec) {
    requiredPatterns = [ "deferred-apps-registry" ];
    forbiddenPatterns = [
      "[-]hello-"
      "[-]tree-"
      "[.]drv$"
    ];
  };

  system-fetch-unprivileged = mkCheck "system-fetch-unprivileged" (
    service.serviceConfig.User == "deferred-apps-fetch"
    && service.serviceConfig.CapabilityBoundingSet == ""
    && service.environment.NIX_REMOTE == "daemon"
    # No way for users to start units
    && !lib.hasInfix "deferred" basic.security.polkit.extraConfig
    && basic.nix.settings.allowed-users == [ "*" ]
    && lib.hasInfix "extra-allowed-users = deferred-apps-fetch" basic.nix.extraOptions
  );

  system-fetch-group =
    let
      restricted =
        (eval {
          packages = [ pkgs.hello ];
          systemFetch = {
            enable = true;
            group = "users";
          };
        }).systemd.sockets.deferred-apps-fetch.socketConfig;
    in
    mkCheck "system-fetch-group" (
      socket.SocketMode == "0666"
      && !(socket ? SocketGroup)
      && restricted.SocketMode == "0660"
      && restricted.SocketGroup == "users"
    );

  system-fetch-bad-entries =
    let
      offer =
        name: path:
        failed (eval {
          systemFetch = {
            enable = true;
            registry = lib.mkForce { ${name} = { inherit path; }; };
          };
        });
      good = "${builtins.storeDir}/00000000000000000000000000000000-x";
    in
    mkCheck "system-fetch-bad-entries" (
      offer "x" good == [ ]
      && lib.all (messages: mentions "systemFetch cannot offer" messages) [
        (offer "-x" good)
        (offer "a b" good)
        (offer "a/b" good)
        (offer "a\nb" good)
        (offer "x" "/etc/passwd")
        (offer "x" "${good}/../../etc")
        (offer "x" "${good}\ny\t${good}")
      ]
    );

  system-fetch-selinux-policy =
    let
      config = onSelinux { } {
        packages = [ pkgs.hello ];
        systemFetch.enable = true;
      };
      disabled = onSelinux { enable = false; } {
        packages = [ pkgs.hello ];
        systemFetch.enable = true;
      };
    in
    mkCheck "system-fetch-selinux-policy" (
      lib.hasInfix "deferred_apps_fetch_t" config.security.selinux.policy.extraRules
      && lib.length config.security.selinux.fhsEquivalents == 1
      && disabled.security.selinux.policy.extraRules == ""
    );

  confined-logins-warning =
    let
      warned = selinux: apps: confinedWarnings (onSelinux selinux apps) != [ ];
      package.packages = [ pkgs.hello ];
      fetch.systemFetch.enable = true;
      textFor = selinux: lib.head (confinedWarnings (onSelinux selinux package));
      text = textFor { };
      mixed = textFor {
        logins = {
          bob = "user_u";
          eve = "guest_u";
        };
      };
      guestOnly = textFor { logins.eve = "guest_u"; };
    in
    mkCheck "confined-logins-warning" (
      warned { } package
      && warned { } { apps = [ "hello" ]; }
      && warned { logins.__default__ = "staff_u"; } package
      # The fetch service covers packages, but not names
      && !warned { } (package // fetch)
      # and only the logins that its policy lets connect
      && lib.all (user: warned { logins.bob = user; } (package // fetch)) [
        "guest_u"
        "xguest_u"
        "sysadm_u"
      ]
      && lib.hasInfix "not these logins: eve." mixed
      && lib.hasInfix "2. For bob: list" mixed
      && !lib.hasInfix "2. " guestOnly
      && warned { } (package // fetch // { apps = [ "cowsay" ]; })
      # No reason to warn
      && !warned { } { }
      && !warned { enable = false; } package
      && !warned { nixForConfinedLogins = true; } package
      && !warned { logins = lib.mkForce { alice = "unconfined_u"; }; } package
      && !warned { } (package // { silenceConfinedLoginWarning = true; })
      # Without the module of nixos-selinux
      && confinedWarnings (eval package) == [ ]
      && lib.hasInfix "1. Install what these users need normally" text
      && lib.hasInfix "bob" text
    );

  system-fetch-script =
    pkgs.runCommand "check-system-fetch-script" { nativeBuildInputs = [ pkgs.shellcheck ]; }
      ''
        shellcheck -s bash -e SC2154 \
          ${../wrappers/system-fetch.sh} ${../wrappers/system-fetch-client.sh}

        # The generated script, with its state moved here and a fake nix-store
        mkdir -p fake state/locks
        chmod 0755 state/locks
        cat > fake/nix-store <<'FAKE'
        #!${pkgs.runtimeShell}
        echo "$*" >> calls
        [ ! -e switch ] || ${pkgs.coreutils}/bin/mv switch current
        [ "''${3-}" != --add-root ] || ln -sfn "$2" "$4"
        exit "$(cat status)"
        FAKE
        chmod +x fake/nix-store
        sed -e "s|^STATE_DIR=.*|STATE_DIR=$PWD/state|" \
            -e "s|^CURRENT_REGISTRY=.*|CURRENT_REGISTRY=$PWD/current|" \
            -e "s|^PATH=|PATH=$PWD/fake:|" ${exec} > serve
        grep -q "^CURRENT_REGISTRY=$PWD/current" serve
        cp ${basic.environment.etc."deferred-apps/registry".source} current
        chmod +w current
        grep -q "^PATH=$PWD/fake:" serve
        grep -q "^STATE_DIR=$PWD/state" serve

        request() { : > calls; printf -- "$1" | bash serve 2>log; }
        expect() {
          [ "$answer" = "$1" ] || { echo "got '$answer', expected '$1'"; cat log; exit 1; }
        }

        echo 0 > status
        answer=$(request 'hello\n'); expect ok
        [ "$(cat calls)" = "--realise ${builtins.unsafeDiscardStringContext pkgs.hello.outPath}" ]
        answer=$(request 'my-tree\n'); expect ok
        grep -q -- "--add-root $PWD/state/gcroots/my-tree\$" calls
        [ -L state/gcroots/my-tree ]
        # Also when an earlier version left the directory open
        [ "$(stat -c %a state/locks)" = 700 ]

        # Taken off the list, or updated, while the download was running
        cp current saved
        grep -v '^my-tree' saved > switch
        answer=$(request 'my-tree\n'); expect ok
        grep -q -- --add-root calls
        [ -z "$(ls state/gcroots)" ]
        cp saved current
        sed 's|^\(my-tree\t\)[^\t]*|\1/nix/store/new|' saved > switch
        answer=$(request 'my-tree\n'); expect ok
        grep -q -- --add-root calls
        [ -z "$(ls state/gcroots)" ]
        # Updated while the request waited, and a newer request was first: its root stays
        ln -s /nix/store/new state/gcroots/my-tree
        answer=$(request 'my-tree\n'); expect ok
        [ "$(readlink state/gcroots/my-tree)" = /nix/store/new ] || { echo "the root of the new version is gone"; exit 1; }
        rm state/gcroots/my-tree
        cp saved current

        for name in cowsay ../hello /hello hell 'hello ' ' hello' 'hello\t' -r --help . .. '*' 'h*' \
          'hello;id' '$(id)' "$(printf 'a%.0s' {1..129})" "$(printf 'a%.0s' {1..5000})"; do
          answer=$(request "''${name//%/%%}\n")
          case "$answer" in "error "*) ;; *) echo "accepted '$name': $answer"; exit 1 ;; esac
          [ ! -s calls ] || { echo "'$name' reached nix-store"; exit 1; }
        done
        answer=$(request '\n'); expect "error not a valid app name"
        answer=$(request ""); expect "error no app name received"
        answer=$(request 'hello'); expect "error no app name received"
        # Only the first line counts
        answer=$(request 'hello\n--option\n'); expect ok
        [ "$(wc -l < calls)" = 1 ]

        echo 1 > status
        if answer=$(request 'hello\n'); then echo "failure not reported"; exit 1; fi
        expect "error the download failed, the system journal has the details"

        # Roots of removed and updated apps go, others stay
        ln -s ${builtins.unsafeDiscardStringContext pkgs.tree.outPath} state/gcroots/my-tree
        ln -s ${builtins.unsafeDiscardStringContext pkgs.tree.outPath} state/gcroots/hello
        ln -s /nix/store/gone state/gcroots/gone
        bash serve clean
        [ "$(ls state/gcroots)" = my-tree ]
        ln -sfn /nix/store/old state/gcroots/my-tree
        bash serve clean
        [ -z "$(ls state/gcroots)" ]
        touch $out
      '';
}
