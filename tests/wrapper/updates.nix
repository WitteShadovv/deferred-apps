# Updates in the background, with updates = "background".
{ harness, ... }:

let
  inherit (harness) packageApp mkUpdateCheck mkShellcheck;
in
{
  wrapper-shellcheck-update = mkShellcheck "wrapper-shellcheck-update" (packageApp {
    updates = "background";
  });

  # Off by default: an update is downloaded before the app starts
  wrapper-update-wait = mkUpdateCheck "wrapper-update-wait" { updates = "wait"; } ''
    launch
    started fake-new
    [ ! -e "$UPDATES" ] || fail "should record nothing"
    ! grep -qF "start_old_version()" wrapper || fail "the code should not be there"
  '';

  wrapper-update-background = mkUpdateCheck "wrapper-update-background" { } ''
    launch
    started fake-out
    settle
    # Told before anything is downloaded, with a popup and both versions
    told=$(grep -n "notify-send --urgency=normal .*-- Old version opened: Fake 1.0 The update to 2.0 is downloading. It opens next time.$" "$CALLS" | cut -d: -f1)
    download=$(grep -n -- "--realise" "$CALLS" | cut -d: -f1)
    [ -n "$told" ] && [ "$told" -lt "$download" ] || fail "the user was not told first"
    # The notification with the size replaces the first one, and still says it
    called "--replace-id=7 -- Old version opened: Fake 1.0 The update to 2.0 is downloading. It opens next time. | Download size: 8.1 MiB" || fail "no size"
    grep -F notify-send "$CALLS" | tail -n 1 | grep -q -- "--urgency=normal .*Fake 2.0 is ready Close and open it again to use it." ||
      fail "the user does not know that it is ready"
    # New, because Plasma shows no popup for a replaced one
    [ "$(count_new)" = 2 ] || fail "the end needs a notification of its own"
    called "--replace-id=7 -- The update of Fake is downloaded" || fail "the first one stays"
    [ ! -s stderr ] || fail "nothing belongs on stderr without a terminal"
    [ ! -e "$ROOTS" ] || fail "should not create GC roots"

    launch
    started fake-new
    [ "$(downloads)" = 0 ] || fail "should not download again"
    ! called notify-send || fail "nothing to say"
    [ ! -e "$UPDATES/fake.waiting" ] || fail "nothing is waiting any more"
    [ "$(head -n 1 "$UPDATES/fake")" = "$NEW|2.0" ] || fail "should remember the new version"
  '';

  # The version number is the same, only the package was built again
  wrapper-update-same-version = mkUpdateCheck "wrapper-update-same-version" { } ''
    use_build
    launch
    started fake-out
    settle
    called "Old version opened: Fake 1.0 An update with the same version number is downloading. It opens next time." || fail "wrong text"
    called "The update of Fake is ready" || fail "should say when it is ready"
    launch
    started fake-build
  '';

  # Nobody runs an old version without being told
  wrapper-update-cannot-tell = mkUpdateCheck "wrapper-update-cannot-tell" { } ''
    # The desktop does not answer or refuses
    cp fakes/notify-send tool
    printf '#!%s\nexit 1\n' "$BASH" > fakes/notify-send
    launch
    started fake-new
    [ "$(downloads)" = 1 ] || fail "should wait for the download"

    # No such command
    forget fake-new
    rm "$UPDATES/fake"
    use_old && launch && use_new
    rm fakes/notify-send
    launch
    started fake-new

    # But a terminal is enough
    forget fake-new
    rm "$UPDATES/fake"
    use_old && launch && use_new
    launch_tty ""
    grep -q "launched: fake-out" stdout || fail "should start the old version"
    grep -B 1 "launched: fake-out" stdout | grep -q "deferred-apps: Old version opened: fake 1.0. The update to 2.0 is downloading. It opens next time." ||
      fail "should say so before the app starts"
    settle

    # Unless nobody sees it
    forget fake-new
    launch_hidden_tty
    started fake-new
    # Also if it is the console behind the desktop
    forget fake-new
    rm "$UPDATES/fake"
    use_old && launch && use_new
    sed 's|/proc/$$/stat|'"$PWD"'/console|' wrapper > on-console
    cat on-console > wrapper
    echo "1 (a) b) S 1 1 1 1025 1" > console
    WAYLAND_DISPLAY=wayland-1 launch_tty ""
    grep -q "launched: fake-new" stdout || fail "counted a console that the desktop covers"
    forget fake-new
    rm "$UPDATES/fake"
    use_old && launch && use_new
    sed 's|/proc/$$/stat|'"$PWD"'/console|' wrapper > on-console
    cat on-console > wrapper
    launch_tty ""
    grep -q "launched: fake-out" stdout || fail "a console without a desktop is enough"
    settle
    launch
    started fake-new
  '';

  wrapper-update-notifications-off =
    mkUpdateCheck "wrapper-update-notifications-off" { showNotification = false; }
      ''
        launch
        started fake-new
        ! called notify-send || fail "notifications are off"
      '';

  wrapper-update-generic =
    mkUpdateCheck "wrapper-update-generic" { notificationDetail = "generic"; }
      ''
        FAKE_FAIL=1 launch
        started fake-out
        settle
        called "Old version opened: an application An update is downloading. It opens next time." || fail "should tell"
        called "The update of an application could not be downloaded You are still using the old version." || fail "should report the failure"
        ! grep notify-send "$CALLS" | grep -i "fake\|--icon\|1\.0\|2\.0" || fail "notification names the app"
        launch
        started fake-out
        settle
        called "The update of an application is ready" || fail "should say when it is ready"
        ! grep notify-send "$CALLS" | grep -i "fake\|--icon\|1\.0\|2\.0" || fail "notification names the app"
      '';

  wrapper-update-failure = mkUpdateCheck "wrapper-update-failure" { } ''
    export FAKE_FAIL=1 FAKE_ERROR="error: unable to download 'http://x': Could not resolve hostname (6)"
    expected="is downloading. It opens next time."
    for _ in 1 2 3; do
      launch
      started fake-out
      settle
      called "Old version opened: Fake 1.0 The update to 2.0 $expected" || fail "should say so every time"
      expected="is downloading again. The last attempt failed: Could not download Fake: no network connection to the server."
      [ "$(count_new)" = 2 ] || fail "the failure needs a notification of its own"
      called "The update of Fake could not be downloaded You are still using 1.0. Could not download Fake: no network connection to the server." ||
        fail "should report the failure with its reason"
      grep -q "Could not resolve hostname" "$LOGS/fake.log" || fail "log lacks the error of Nix"
    done

    # After a week without success, it waits
    since=$(head -n 1 "$UPDATES/fake.waiting" | cut -d "|" -f 3)
    echo "$NEW|2.0|$((since - 8 * 86400))" > "$UPDATES/fake.waiting"
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    day=$(date -d "@$((since - 8 * 86400))" +%F)
    why="The old version is still there, but does not start: its update has been missing since $day, which is too long."
    grep -qF "deferred-apps: The update of fake is downloaded first. $why" stderr || fail "should say why it waits"
    called "Updating Fake before it opens $why" || fail "the notification should say why it waits"
    ! called "first run" || fail "this is not the first run"
    called "Failed to start Fake Could not download Fake: no network connection to the server. $why" || fail "should say why the old one does not start"
    DEFERRED_APPS_OFFLINE=1 launch
    called "offline mode is on. $why" || fail "offline: should say why the old one does not start"
    # A newer update does not start the time again
    use_newer
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    echo "$NEW|2.0|$((since - 6 * 86400))" > "$UPDATES/fake.waiting"
    launch
    started fake-out
    settle
    [ "$(head -n 1 "$UPDATES/fake.waiting")" = "$STORE/fake-newer|3.0|$((since - 6 * 86400))" ] || fail "should keep the time"
    unset FAKE_FAIL FAKE_ERROR
    launch
    started fake-out
    settle
    launch
    started fake-newer
  '';

  wrapper-update-max-age = mkUpdateCheck "wrapper-update-max-age" { updatesMaxAge = "2h"; } ''
    export FAKE_FAIL=1
    launch
    started fake-out
    settle
    since=$(head -n 1 "$UPDATES/fake.waiting" | cut -d "|" -f 3)
    echo "$NEW|2.0|$((since - 7000))" > "$UPDATES/fake.waiting"
    launch
    started fake-out
    settle
    echo "$NEW|2.0|$((since - 7300))" > "$UPDATES/fake.waiting"
    launch
    [ "$status" = 1 ] || fail "should wait after two hours"
    # The clock was wrong
    echo "$NEW|2.0|$((since + 90000))" > "$UPDATES/fake.waiting"
    launch
    [ "$status" = 1 ] || fail "should not trust a time in the future"
    called "does not start: the clock was changed" || fail "should say why"
  '';

  # Only versions that this launcher has started and that Nix calls valid
  wrapper-update-old-version-gone = mkUpdateCheck "wrapper-update-old-version-gone" { } ''
    cp "$UPDATES/fake" record
    # Its directory is there, but Nix does not know it
    : > "$VALID"
    rm "$XDG_RUNTIME_DIR/deferred-apps/fake.valid"
    launch
    started fake-new
    echo "$OLD" >> "$VALID"

    for line in "" "garbage" "/etc|1.0" "$STORE/../store/fake-out|1.0" "$STORE/..|1.0" "$STORE/gone|1.0"; do
      forget fake-new
      echo "$line" > "$UPDATES/fake"
      launch
      started fake-new
    done

    # Nothing recorded, for example because the option is new
    forget fake-new
    rm "$UPDATES/fake"
    launch
    started fake-new

    # Nowhere to note how long the update waits
    forget fake-new
    cp record "$UPDATES/fake"
    mkdir "$UPDATES/fake.waiting"
    launch
    started fake-new
    rmdir "$UPDATES/fake.waiting"

    # The old version has no program with this name
    forget fake-new
    cp record "$UPDATES/fake"
    mv "$OLD/bin/fake" "$OLD/bin/other"
    launch
    started fake-new
  '';

  # The user goes back because the newer version is broken
  wrapper-update-rollback = mkUpdateCheck "wrapper-update-rollback" { } ''
    launch
    settle
    launch
    started fake-new

    # Usually the older version is still there
    use_old
    launch
    started fake-out
    use_new
    launch
    started fake-new

    # And if it is not, the newer one must not start
    forget fake-out
    use_old
    launch
    started fake-out
    [ "$(downloads)" = 1 ] || fail "should wait for the download"

    # An older version that never ran
    use_new && launch
    started fake-new
    rm "$UPDATES/fake"
    launch
    forget fake-out
    use_old
    launch
    started fake-out

    # The same version number: known from the record
    use_build && launch && settle && launch
    started fake-build
    forget fake-out
    use_old
    launch
    started fake-out
  '';

  wrapper-update-offline = mkUpdateCheck "wrapper-update-offline" { } ''
    export DEFERRED_APPS_OFFLINE=1
    launch
    started fake-out
    settle
    [ "$(downloads)" = 0 ] || fail "should not download"
    called "Old version opened: Fake 1.0 The update to 2.0 is not downloaded: offline mode is on." || fail "should say why"
    ! called "is ready" || fail "nothing is ready"
  '';

  # Asked first, so there is nothing to do in the background
  wrapper-update-confirm = mkUpdateCheck "wrapper-update-confirm" { } ''
    sed 's|CONFIRM_DOWNLOAD="never"|CONFIRM_DOWNLOAD="ask"|' wrapper > asking
    cat asking > wrapper
    launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    [ "$(downloads)" = 0 ] || fail "downloaded without consent"
    launch_tty $'y\n'
    grep -q "launched: fake-new" stdout || fail "should wait for the download"
  '';

  wrapper-update-free-space = mkUpdateCheck "wrapper-update-free-space" { } ''
    sed 's|MIN_FREE_SPACE_MB="0"|MIN_FREE_SPACE_MB="1"|' wrapper > small
    cat small > wrapper
    { echo "#!$BASH"; echo "echo Filesystem; echo fs 9 9 1024 1% /"; } > fakes/df
    chmod +x fakes/df
    launch
    started fake-out
    settle
    [ "$(downloads)" = 0 ] || fail "should not download"
    called "You are still using 1.0. Fake was not downloaded: not enough free disk space." || fail "should say why"
  '';

  # A second click finds the download running
  wrapper-update-parallel = mkUpdateCheck "wrapper-update-parallel" { gcRoot = true; } ''
    hold
    launch
    started fake-out
    eventually called "--realise"
    cp "$CALLS" first
    launch
    started fake-out
    called "The update to 2.0 is downloading. It opens next time." || fail "should say it again"
    cat "$CALLS" >> first

    # A newer version is wanted in the meantime
    use_newer
    launch
    started fake-out
    called "Old version opened: Fake 1.0 The update to 3.0 follows at a later start, because another version is still downloading." ||
      fail "names the wrong download"
    go "should not wait"
    settle
    # Opening the app again would not start 2.0
    ! called "is ready" || fail "announces a version that does not open"
    called "An update of Fake is downloaded, but outdated The newer one downloads the next time you open Fake." || fail "should say what comes next"
    use_new
    cat first >> "$CALLS"
    [ "$(downloads)" = 1 ] || fail "should download once"
    ! grep -qxF "$STORE/fake-newer" "$VALID" || fail "this should test a missing version"

    # Both versions are protected until the new one starts
    [ "$(readlink "$ROOTS/fake")" = "$OLD" ] || fail "the running version lost its root"
    [ "$(readlink "$ROOTS/.update-fake")" = "$NEW" ] || fail "the new version has no root"
    launch
    started fake-new
    [ "$(readlink "$ROOTS/fake")" = "$NEW" ] || fail "root was not updated"
    [ "$(ls -A "$ROOTS")" = fake ] || fail "left something behind: $(ls -A "$ROOTS")"
  '';

  wrapper-update-roots = mkUpdateCheck "wrapper-update-roots" { gcRoot = true; } ''
    # Built from a derivation
    touch "$STORE/fake.drv"
    sed -i 's|STORE/fake-out|STORE/fake-new|g' fakes/nix-store
    FAKE_UNCACHED=1 launch
    started fake-out
    settle
    [ "$(readlink "$ROOTS/.update-fake")" = "$NEW" ] || fail "the new version has no root"
    [ "$(ls -A "$ROOTS" | wc -l)" = 2 ] || fail "left something behind: $(ls -A "$ROOTS")"

    # Back to the old version: the update needs no protection any more
    use_old && launch
    started fake-out
    [ "$(ls -A "$ROOTS")" = fake ] || fail "left something behind: $(ls -A "$ROOTS")"

    # Another app is called fake-2
    forget fake-new
    ln -s "$STORE/other" "$ROOTS/fake-2"
    use_new && launch
    settle
    [ "$(readlink "$ROOTS/fake-2")" = "$STORE/other" ] || fail "took the root of another app"
    launch
    started fake-new
    [ "$(readlink "$ROOTS/fake-2")" = "$STORE/other" ] || fail "removed the root of another app"
  '';

  # Notifications are off, so the next launch in a terminal reports the failure
  wrapper-update-failure-terminal =
    mkUpdateCheck "wrapper-update-failure-terminal" { showNotification = false; }
      ''
        FAKE_FAIL=1 launch_tty ""
        grep -q "The update to 2.0 is downloading. It opens next time." stdout || fail "should say what it does"
        settle
        launch_tty ""
        grep -q "The update to 2.0 is downloading again. The last attempt failed: Could not download fake: " stdout ||
          fail "should report the last failure"
        settle
        [ "$(wc -l < "$UPDATES/fake.waiting")" -le 2 ] && [ -z "$(sed -n 2p "$UPDATES/fake.waiting")" ] ||
          fail "should forget the failure after a success"
      '';

  # The status command looks at the lock, which is not a download
  wrapper-update-lock-check = mkUpdateCheck "wrapper-update-lock-check" { } ''
    LOCK="$XDG_RUNTIME_DIR/deferred-apps/fake.lock"
    flock --shared "$LOCK" sleep 0.1 &
    locked() { ! flock --nonblock "$LOCK" true; }
    for _ in $(seq 100); do ! locked || break; done
    launch
    started fake-out
    settle
    [ "$(downloads)" = 1 ] || fail "should download"
    called "The update to 2.0 is downloading. It opens next time." || fail "wrong text"
  '';

  # Damaged files never stop the app
  wrapper-update-damaged-files = mkUpdateCheck "wrapper-update-damaged-files" { } ''
    for time in 0999999999 -5 99999999999999999999 "1 2"; do
      echo "$NEW|2.0|$time" > "$UPDATES/fake.waiting"
      launch
      started fake-out
      settle
      launch
      started fake-new
      forget fake-new
      use_old && launch && started fake-out
      rm "$UPDATES/fake"
      launch
      use_new
    done
    launch
    settle
    chmod 000 "$UPDATES/fake"
    launch
    started fake-new
    echo "$NEW|2.0|0999999999" > "$UPDATES/fake.waiting"
    chmod 000 "$UPDATES/fake.waiting"
    launch
    started fake-new
  '';

  wrapper-update-full-disk = mkUpdateCheck "wrapper-update-full-disk" { } ''
    launch
    settle
    # No file can get any content, as on a full disk
    (trap "" XFSZ; ulimit -f 0; ./wrapper 2> /dev/null) | grep -qx "launched: fake-new " ||
      fail "should start the update"
    [ "$(ls -A "$UPDATES" | grep -vcxE 'fake|fake\.waiting')" = 0 ] || fail "left files behind: $(ls -A "$UPDATES")"
  '';

  # The download outlives the app and its terminal
  wrapper-update-detached = mkUpdateCheck "wrapper-update-detached" { } ''
    hold
    # The terminal closes when the app ends
    launch_tty ""
    go "should not wait"
    settle
    grep -qxF "$NEW" "$VALID" || fail "the download ended with the terminal"

    # Ctrl+C is for the app
    forget fake-new
    hold
    printf '#!%s\necho started; exec sleep 60\n' "$BASH" > "$OLD/bin/fake"
    status=0
    (eventually grep -q started stdout; printf '\003'; sleep 0.5) | TERM=xterm script -qec ./wrapper /dev/null > stdout 2>&1 || status=$?
    grep -q started stdout || fail "app was not started"
    [ "$status" = 130 ] || fail "Ctrl+C did not stop the app"
    go "should not wait"
    settle
    grep -qxF "$NEW" "$VALID" || fail "Ctrl+C stopped the download"

    # Whoever reads the output of the app or another open file does not have to
    # wait. The app has no child that nobody waits for.
    forget fake-new
    printf '%s\n' "#!$BASH" 'ls -l /proc/$$/fd >&2' 'read -r children < /proc/$$/task/$$/children; echo "children: $children"' > "$OLD/bin/fake"
    hold
    ( ./wrapper 3>&1 2> stderr ) | cat > stdout
    go "the download keeps files of the launcher open"
    [ "$(cat stdout)" = "children: " ] || fail "the app has a child of the launcher"
    ! grep -q "fake.lock" stderr || fail "the app inherited the lock"
    settle
  '';

  # For `deferred-apps doctor`: the first line of the log
  wrapper-update-result = mkUpdateCheck "wrapper-update-result" { } ''
    result() {
      [ "$(head -n 1 "$LOGS/fake.log" | sed 's/ *$//')" = "Result: $1" ] || fail "result should be: $1"
    }
    export FAKE_FAIL=1 FAKE_ERROR="error: writing to file: No space left on device"
    launch
    started fake-out
    settle
    result "update-failed disk-full"
    # The old version starts, and the update is still missing
    DEFERRED_APPS_OFFLINE=1 launch
    started fake-out
    result "update-failed disk-full"
    unset FAKE_FAIL FAKE_ERROR
    launch
    started fake-out
    settle
    result "update-downloaded"
    launch
    started fake-new
    result started

    # Nobody can be told about the old version, so the launch waits for the update
    use_newer
    printf '#!%s\nexit 1\n' "$BASH" > fakes/notify-send
    launch
    started fake-newer
    result started
  '';

  # Stopped halfway: the next launch starts again
  wrapper-update-stopped = mkUpdateCheck "wrapper-update-stopped" { gcRoot = true; } ''
    FAKE_SLEEP=30 launch
    started fake-out
    eventually fake_sleeps
    # The download is the only copy of the wrapper that is still running
    stopped=0
    for dir in /proc/[0-9]*; do
      if tr '\0' ' ' 2>/dev/null < "$dir/cmdline" | grep -q "/wrapper $"; then
        kill -TERM "''${dir#/proc/}" && stopped=$((stopped + 1))
      fi
    done
    [ "$stopped" -gt 0 ] || fail "found no download"
    settle
    called "nix-store stopped" || fail "download goes on"
    called "The update of Fake could not be downloaded You are still using 1.0. The download was stopped." || fail "should say so"
    launch
    started fake-out
    settle
    launch
    started fake-new
  '';
}
