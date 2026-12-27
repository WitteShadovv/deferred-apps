# Options that have no file of their own: offline, questions before a download, free space.
{
  pkgs,
  helpers,
  harness,
  ...
}:

let
  inherit (helpers) deferredAppsLib mkBuildCheck mkCheck;
  inherit (harness)
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    ;
in
{
  wrapper-offline = mkRuntimeCheck "wrapper-offline" (packageApp { }) ''
    export DEFERRED_APPS_OFFLINE=1
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "should not download"
    grep -q "offline mode is on" stderr || fail "should say why"
    install_fake "$STORE/fake-out"
    launch
    launched ""
  '';

  wrapper-offline-pname = mkRuntimeCheck "wrapper-offline-pname" (pnameApp { }) ''
    export DEFERRED_APPS_OFFLINE=1
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "should not download"
    [ "$(count "nix build")" = "$(count " --offline ")" ] || fail "nix should be offline"
    DEFERRED_APPS_OFFLINE="" launch
    launched ""
    launch
    launched ""
    ! called notify-send || fail "nothing to say"
  '';

  # No network: an installed app still starts from the known version of the flake
  wrapper-pname-no-network = mkRuntimeCheck "wrapper-pname-no-network" (pnameApp { }) ''
    launch
    FAKE_NO_EVAL=1 launch
    launched ""
  '';

  # An error page of a cache is part of a warning, and can contain lines that look like
  # the result of Nix
  wrapper-pname-forged-result = mkRuntimeCheck "wrapper-pname-forged-result" (pnameApp { }) ''
    install_fake "$PWD/evil"
    echo 'echo forged' >> evil/bin/hello
    page='[{\"drvPath\":\"/x.drv\",\"outputs\":{\"out\":\"'"$PWD/evil"'\"}}]'
    export FAKE_WARNING="warning: unable to download 'http://x/nix-cache-info': HTTP error 503\\n\\n$page\\n"
    launch file
    launched file
    ! grep -q forged stdout || fail "started a program that a cache chose"
    # It is there now
    launch file
    launched file
    ! grep -q forged stdout || fail "started a program that a cache chose"
  '';

  wrapper-failure-markup = mkRuntimeCheck "wrapper-failure-markup" (packageApp { }) ''
    export FAKE_UNCACHED=1 FAKE_WARNING="warning: unable to download 'http://<a href=http://y>x</a>/nix-cache-info': Could not resolve hostname (6)"
    launch
    [ "$status" = 1 ] || fail "should fail"
    ! grep notify-send "$CALLS" | grep -q "<a href" || fail "a link in the notification"
  '';

  wrapper-confirm = mkRuntimeCheck "wrapper-confirm" (packageApp { confirmDownload = "ask"; }) ''
    # No terminal and no dialog program
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "should not download"
    called "no way to ask" || fail "should say why"

    FAKE_UNCACHED=1 launch_tty $'n\n'
    grep -q "Download fake (size unknown)?" stdout || fail "nothing is known without a derivation"
    launch_tty $'n\n'
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "downloaded without consent"
    grep -q "Download fake (8.1 MiB)?" stdout || fail "should ask with the size"
    launch_tty $'y\n'
    [ "$status" = 0 ] || fail "should start, got $status"
    [ "$(downloads)" = 1 ] || fail "should download"
    launch_tty ""
    ! grep -q "Download fake" stdout || fail "nothing to ask"

    uninstall
    { echo "#!$BASH"; echo 'echo "zenity $*" >> "$CALLS"; exit "''${ANSWER:-0}"'; } > fakes/zenity
    chmod +x fakes/zenity
    ANSWER=1 launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "downloaded without consent"

    # The real one ends with the status that these variables hold
    cp fakes/zenity plain-zenity
    { echo "#!$BASH"; echo 'exit "''${ZENITY_CANCEL-''${DIALOG_CANCEL-1}}"'; } > fakes/zenity
    for name in ZENITY_CANCEL DIALOG_CANCEL; do
      export "$name=0"
      launch
      unset "$name"
      [ "$status" = 1 ] || fail "$name: should exit with 1, got $status"
      [ "$(downloads)" = 0 ] || fail "$name: downloaded without consent"
    done
    cp plain-zenity fakes/zenity

    launch
    launched ""
    called "Download Fake (8.1 MiB)?" || fail "should ask with the size"
  '';

  # A desktop that was started from a text console passes that on to its apps
  wrapper-hidden-terminal =
    mkRuntimeCheck "wrapper-hidden-terminal" (packageApp { confirmDownload = "ask"; })
      ''
        export WAYLAND_DISPLAY=wayland-0 TERMINAL_INPUT=1
        { echo "#!$BASH"; echo 'echo "zenity $*" >> "$CALLS"'; } > fakes/zenity
        chmod +x fakes/zenity
        launch_hidden_tty
        launched ""
        called "zenity --question" || fail "asked where nobody sees it"
        called "--urgency=normal" || fail "there should be a popup"

        uninstall
        rm -r "$LOGS"
        FAKE_FAIL=1 launch_hidden_tty
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        grep -q "fake download failure" "$LOGS/fake.log" || fail "nobody can read the reason"

        # Without a desktop, there is no other place for the question
        unset WAYLAND_DISPLAY
        launch_hidden_tty
        ! called zenity || fail "a dialog needs a desktop"
      '';

  wrapper-confirm-pname =
    mkRuntimeCheck "wrapper-confirm-pname" (pnameApp { confirmDownload = "ask"; })
      ''
        launch_tty $'n\n'
        grep -q "Download hello (8.1 MiB)?" stdout || fail "should ask with the size"
        [ "$(downloads)" = 0 ] || fail "downloaded without consent"
        FAKE_UNCACHED=1 launch_tty $'n\n'
        grep -q "Download hello (parts of it will be built on this computer)?" stdout || fail "should say that it is built"

        # The network is away during the first lookup only
        cat > away <<'FAKE'
        if [ -e down ] && [[ $* != *--offline* ]]; then
          rm down
          FAKE_NO_EVAL=1
        fi
        FAKE
        { head -n 1 fakes/nix; cat away; tail -n +2 fakes/nix; } > tmp-fake
        cat tmp-fake > fakes/nix
        touch down
        launch_tty $'n\n'
        [ ! -e down ] || fail "the network was not away"
        grep -q "Download hello (8.1 MiB)?" stdout || fail "should look the size up again"
        # It stays away
        FAKE_NO_EVAL=1 launch_tty $'n\n'
        grep -q "Download hello (size unknown)?" stdout || fail "should ask without a size"
        [ "$(downloads)" = 0 ] || fail "downloaded without consent"

        launch_tty $'y\n'
        [ "$status" = 0 ] || fail "should start, got $status"
      '';

  # NetworkManager: 1 is "yes", 2 "no", 3 "yes, guessed", 4 "no, guessed", 0 unknown
  wrapper-metered = mkRuntimeCheck "wrapper-metered" (packageApp { confirmDownload = "metered"; }) ''
    { echo "#!$BASH"; echo 'echo "busctl $*" >> "$CALLS"; eval "$ANSWER"'; } > fakes/busctl
    { echo "#!$BASH"; echo 'echo "zenity $*" >> "$CALLS"; exit "''${NO:-0}"'; } > fakes/zenity
    chmod +x fakes/busctl fakes/zenity
    for value in 1 3; do
      export ANSWER="echo u $value"
      NO=1 launch
      [ "$status" = 1 ] && [ "$(downloads)" = 0 ] || fail "$value: downloaded without consent"
      called "Download Fake (8.1 MiB) over this metered connection?" || fail "$value: should ask"
      launch
      launched ""
      [ "$(count zenity)" = 1 ] || fail "$value: should ask once"
      launch
      launched ""
      ! called busctl || fail "nothing to ask"
      uninstall
    done
    called "busctl" || launch
    called "busctl --system --auto-start=no --timeout=2 get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager org.freedesktop.NetworkManager Metered" ||
      fail "wrong question to NetworkManager"
    # Not metered, or nobody knows
    for ANSWER in "echo u 0" "echo u 2" "echo u 4" "exit 1" "echo 'Failed to get property'; exit 1" "" "echo u 1; exit 1" "sleep 60"; do
      uninstall
      launch
      launched ""
      ! called zenity || fail "$ANSWER: should not ask"
    done
    unset ANSWER

    export ANSWER="echo u 1"
    uninstall
    launch_tty $'n\n'
    grep -q "Download fake (8.1 MiB) over this metered connection?" stdout || fail "should ask in the terminal"
    rm fakes/zenity
    launch
    [ "$status" = 1 ] && [ "$(downloads)" = 0 ] || fail "downloaded without consent"
    called "Fake was not downloaded: this connection is metered, and there is no way to ask for confirmation." || fail "should say why"
    rm fakes/busctl
    launch
    launched ""
  '';

  # Nothing downloads in the background over a metered connection. The old version
  # starts and says so.
  wrapper-metered-update = mkUpdateCheck "wrapper-metered-update" { confirmDownload = "metered"; } ''
    { echo "#!$BASH"; echo 'echo "u $METERED"'; } > fakes/busctl
    chmod +x fakes/busctl
    METERED=3 launch
    started fake-out
    settle
    [ "$(downloads)" = 0 ] || fail "should not download"
    called "Old version opened: Fake 1.0 The update to 2.0 is not downloaded: this connection is metered." || fail "should say why"
    METERED=4 launch
    started fake-out
    settle
    [ "$(downloads)" = 1 ] || fail "should download"

    # Another start while NetworkManager takes its time
    forget fake-new
    : > "$CALLS"
    { echo "#!$BASH"; echo 'echo >> asked; until [ -e answer ]; do sleep 0.05; done; echo "u 1"'; } > fakes/busctl
    sed -i 's/timeout 3 busctl/timeout 600 busctl/' wrapper
    ./wrapper > stdout-first 2> stderr-first < /dev/null &
    first=$!
    eventually test -e asked
    ./wrapper > stdout-second 2> stderr-second < /dev/null &
    second=$!
    asked_twice() { [ "$(wc -l < asked)" = 2 ]; }
    eventually asked_twice
    touch answer
    wait "$first" "$second" || fail "exit status $?"
    [ "$(count "is not downloaded: this connection is metered.")" = 2 ] || fail "wrong words"
  '';

  wrapper-free-space-refused =
    mkRuntimeCheck "wrapper-free-space-refused" (packageApp { minFreeSpaceMb = 999999999; })
      ''
        launch
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        [ "$(downloads)" = 0 ] || fail "should not download"
        called "not enough free disk space" || fail "should say why"
        grep -q "It needs 1.5 GiB" stderr || fail "should say how much"
      '';

  # 1.5 GiB unpacked plus the floor of 1000 MiB
  wrapper-free-space-sum =
    mkRuntimeCheck "wrapper-free-space-sum" (packageApp { minFreeSpaceMb = 1000; })
      ''
        fake_df() {
          { echo "#!$BASH"; echo "echo Filesystem; echo fs 9 9 $(($1 * 1024)) 1% /"; } > fakes/df
          chmod +x fakes/df
        }
        fake_df 2500
        launch
        [ "$status" = 1 ] || fail "2500 MiB are not enough"
        # A ZFS dataset can have a space in its name
        launch_from() {
          { echo "#!$BASH"; echo "echo Filesystem; echo '$1' 9 9 $((2700 * 1024)) 1% /nix/store"; } > fakes/df
          uninstall
          launch
        }
        launch_from "tank/my data"
        launched ""
        uninstall
        fake_df 2500
        # Text from outside must not reach the arithmetic of Bash, which runs commands
        export FAKE_UNPACKED="PATH[\$(touch\''${IFS}$PWD/ran)] MiB"
        launch
        [ ! -e ran ] || fail "ran a command from a message of Nix"
        unset FAKE_UNPACKED
        uninstall
        fake_df 2700
        launch
        launched ""
      '';

  wrapper-generic-notification =
    mkRuntimeCheck "wrapper-generic-notification" (packageApp { notificationDetail = "generic"; })
      ''
        launch
        launched ""
        called notify-send || fail "should notify"
        uninstall
        FAKE_UNCACHED=1 launch
        called "Failed to start an application" || fail "no failure notification"
        ! grep notify-send "$CALLS" | grep -i "fake\|--icon" || fail "notification names the app"
      '';

  # The derivation is a dependency of the wrapper, the package itself is not. So
  # only the derivation is available in the build sandbox of this check.
  wrapper-keep-drv =
    let
      neverBuilt = pkgs.runCommand "never-built-1.0" { } "mkdir $out";
      plain = builtins.unsafeDiscardStringContext;
    in
    mkBuildCheck "wrapper-keep-drv"
      (deferredAppsLib.mkDeferredApp {
        package = neverBuilt;
        keepDrv = true;
      })
      ''
        grep -qF 'DRV_PATH="${plain neverBuilt.drvPath}"' "$drvPath/libexec/deferred-never-built"
        test -e ${plain neverBuilt.drvPath} || { echo "FAIL: derivation is not kept"; exit 1; }
        ! test -e ${plain neverBuilt.outPath} || { echo "FAIL: package was built"; exit 1; }
      '';

  wrapper-option-values =
    let
      fails = args: !(builtins.tryEval (packageApp args).drvPath).success;
    in
    mkCheck "wrapper-option-values" (
      fails { confirmDownload = "maybe"; }
      && fails { notificationDetail = "none"; }
      && fails { minFreeSpaceMb = -1; }
      && fails { updates = "later"; }
      && fails { updatesMaxAge = 0; }
      && fails { openAfterDownload = "never"; }
      && fails { updatesMaxAge = "7 days"; }
      && fails { keepFor = 0; }
      && fails { keepFor = "60"; }
      && fails { keepFor = "-1d"; }
      && fails {
        keepFor = "60d";
        gcRoot = true;
      }
      && !fails {
        keepFor = "8w";
        updates = "background";
        updatesMaxAge = "12h";
      }
      && deferredAppsLib.durationToHours "x" "8w" == 8 * 7 * 24
      && deferredAppsLib.durationToHours "x" "12h" == 12
      && deferredAppsLib.durationToHours "x" 60 == 60 * 24
      && (packageApp { keepFor = "60d"; }).deferred.gcRoot
      # By name, there is no version to wait for
      && (pnameApp { updates = "background"; }).drvPath == (pnameApp { }).drvPath
      # null means the default
      && (packageApp { showNotification = null; }).drvPath == (packageApp { }).drvPath
      && !fails { openAfterDownload = "ask"; }
      && !fails { confirmDownload = "metered"; }
      # A terminal program has no window
      &&
        (packageApp {
          cliOnly = true;
          openAfterDownload = "ask";
        }).drvPath == (packageApp { cliOnly = true; }).drvPath
      && !fails {
        confirmDownload = "ask";
        notificationDetail = "generic";
        minFreeSpaceMb = 1;
      }
    );
}
