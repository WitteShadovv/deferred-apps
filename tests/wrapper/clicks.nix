# A second click while the app is downloading, the Stop button and `deferred-apps stop`.
{
  pkgs,
  lib,
  harness,
  ...
}:

let
  inherit (harness)
    mockPackage
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    clickHarness
    mkClickCheck
    ;

  cli = lib.getExe (pkgs.callPackage ../../cli { });

  # The app is there, but the first launch has not opened it yet
  mkFinishingCheck =
    name: args: script:
    mkClickCheck name args ''
      start_server
      ${lib.optionalString (args ? openAfterDownload) "long_after 45"}
      {
        echo "#!$BASH"
        echo 'case "$*" in *"is ready"*) touch finishing; while [ -e slow ]; do sleep 0.05; done ;; esac'
        echo 'exec ${pkgs.libnotify}/bin/notify-send "$@"'
      } > fakes/notify-send
      chmod +x fakes/notify-send
      # Until the test goes on. The second launch waits as long as the first one is there.
      sed -i 's/timeout 3 notify-send/timeout 600 notify-send/; s/flock --wait 10 /flock --wait 0.2 /' wrapper
      finish_first() {
        uninstall
        rm -f finishing
        touch slow
        start_first
        sleep "''${1:-0}"
        go
        eventually test -e finishing
      }
      click_in_background() {
        ./libexec/deferred-fake "$@" > stdout-second 2> stderr-second < /dev/null &
        second=$!
      }

      finish_first
      click_in_background
      eventually waits "$second"
      sleep 0.5
      rm slow
      end_first
      wait "$second" || fail "exit status $?"
      [ "$(cat stdout-first)" = "launched: " ] || fail "first click"
      [ ! -s stdout-second ] || fail "opened it twice"

      # With a file, it is another start
      finish_first
      click_in_background file
      wait "$second" || fail "exit status $?"
      [ "$(cat stdout-second)" = "launched: file" ] || fail "should open the file"
      rm slow
      end_first

      # The first launch does not get that far
      finish_first
      click_in_background
      eventually waits "$second"
      kill -KILL "$first"
      rm slow
      end_first
      [ ! -s stdout-first ] || fail "this should test a launch that was killed"
      wait "$second" || fail "exit status $?"
      [ "$(cat stdout-second)" = "launched: " ] || fail "the click was lost"
      ${script}
    '';
in
{
  wrapper-click-answer = mkClickCheck "wrapper-click-answer" { } ''
    start_server
    start_first
    click_again
    answered
    stop_button
    line=$(grep "actions=stop" "$NOTIFICATIONS")
    [ "$line" = "notify $id replaces=0 urgency=1 timeout=-1 transient=False actions=stop,Stop Still downloading: Fake | 42% done. It opens by itself when it is ready." ] ||
      fail "wrong answer: $line"
    # The log is about the first click
    grep -q "^Result: unfinished " "$LOGS/fake.log" || fail "wrong result during the download"

    # The answer to the next click takes its place
    old=$id
    click_again
    answered
    eventually grep -qx "close $old" "$NOTIFICATIONS"
    answered_twice() { [ "$(answers)" = 2 ]; }
    eventually answered_twice
    stop_button
    [ "$id" != "$old" ] || fail "no answer to the third click"

    go
    end_first
    [ "$first_status" = 0 ] && [ "$(cat stdout-first)" = "launched: " ] || fail "first click: $first_status"
    [ "$(downloads)" = 1 ] || fail "should download once"
    # What it says is not true any more
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    nothing_running

    # Now it is a normal start
    click_again
    launched ""
  '';

  # GNOME shows one popup at a time, and the progress renews its own. So the progress
  # leaves the screen to the answer for a while.
  wrapper-click-popup = mkClickCheck "wrapper-click-popup" { } ''
    start_server
    for step in 600 700 800; do
      echo '@nix {"action":"result","fields":['$step',1000,0,0],"id":21,"type":105}'
      echo "until $PWD/go$step"
    done >> log
    start_first
    eventually grep -q "Starting Fake" "$NOTIFICATIONS"
    progress=$(sed -n 's/^notify \([0-9]*\) .*Starting.*/\1/p' "$NOTIFICATIONS" | tail -n 1)
    click_again
    answered
    stop_button
    closed=$(grep -nx "close $progress" "$NOTIFICATIONS" | head -n 1 | cut -d: -f1) || true
    [ -n "$closed" ] && [ "$closed" -lt "$(grep -n "actions=stop" "$NOTIFICATIONS" | cut -d: -f1)" ] ||
      fail "the progress is still on the screen"

    # The updates are at least two seconds apart
    sleep 2.1
    go
    eventually grep -qx 60 "$DOWNLOAD"
    sleep 0.5
    ! grep -q "60% done, " "$NOTIFICATIONS" || fail "covers the answer"

    # Later, the progress is back, and the answer stays
    touch -d "1 minute ago" "''${DOWNLOAD%.download}.notice"
    sleep 2.1
    touch go600
    eventually grep -q "70% done, " "$NOTIFICATIONS"
    ! grep -qx "close $id" "$NOTIFICATIONS" || fail "the Stop button is gone"

    # Also if the clock was set back after the click
    touch -d "1 hour" "''${DOWNLOAD%.download}.notice"
    sleep 2.1
    touch go700
    eventually grep -q "80% done, " "$NOTIFICATIONS"

    touch go800
    end_first
    [ "$first_status" = 0 ] || fail "first click: $first_status"
    [ ! -e "''${DOWNLOAD%.download}.shown" ] || fail "left a file behind"
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    nothing_running
  '';

  # The answer to a click may not swallow the message, which comes only once
  wrapper-click-stall = mkClickCheck "wrapper-click-stall" { } ''
    sed -i 's|^_deferred_STALL_AFTER=30|_deferred_STALL_AFTER=1|; s|^_deferred_ANSWER_TIME=10|_deferred_ANSWER_TIME=6|' wrapper
    start_server
    start_first
    click_again
    answered
    grep -q "No progress" "$NOTIFICATIONS" && fail "this should test a click before the message"
    eventually grep -q "No progress for 1 seconds" "$NOTIFICATIONS"
    go
    end_first
    [ "$first_status" = 0 ] || fail "first click: $first_status"
    [ "$(grep -c "No progress" stderr-first)" = 1 ] || fail "should say it once"
    nothing_running
  '';

  # Everything but a plain click on the menu entry waits, and then starts the app
  wrapper-click-waits = mkClickCheck "wrapper-click-waits" { } ''
    start_server
    both_start() {
      go
      end_first
      wait "$waiting" || fail "exit status $?"
      [ "$(cat stdout-first)" = "launched: " ] || fail "first start"
      grep -q "launched: $1" stdout-waiting || fail "second start"
      [ "$(downloads)" = 1 ] || fail "should download once"
      [ "$(answers)" = 0 ] || fail "should not answer"
      uninstall
      : > "$CALLS"
    }
    start_first
    start_waiting ./libexec/deferred-fake "a file"
    both_start "a file"

    # A command, also in a script
    mkdir bin
    ln -s ../libexec/deferred-fake bin/fake
    start_first
    start_waiting ./bin/fake
    both_start ""

    # The entry, in a terminal
    start_first
    TERM=xterm script -qec ./libexec/deferred-fake /dev/null > stdout-waiting 2>&1 < /dev/null &
    waiting=$!
    eventually grep -q "Waiting for another launch" stdout-waiting
    both_start ""

    # Another version, as after a rebuild
    start_first
    sed "s|^_deferred_OUT_PATH=.*|_deferred_OUT_PATH=\"$STORE/fake-new\"|" wrapper > wrapper-new
    chmod +x wrapper-new
    mkdir -p new/libexec
    ln -s ../../wrapper-new new/libexec/deferred-fake
    start_waiting ./new/libexec/deferred-fake
    grep -q "Waiting for an earlier download to end..." "$NOTIFICATIONS" || fail "the user should know"
    go
    end_first
    wait "$waiting" || fail "exit status $?"
    [ "$(downloads)" = 2 ] && [ "$(cat stdout-waiting)" = "launched: " ] || fail "should start what was clicked"
  '';

  # The first launch may not open a window, so the click does it
  wrapper-click-other = mkClickCheck "wrapper-click-other" { } ''
    start_server
    mkdir bin
    ln -s ../wrapper bin/fake
    # Usage: opened_by_click <first launch>...
    opened_by_click() {
      rm -f go
      "$@" > stdout-first 2> stderr-first < /dev/null &
      first=$!
      eventually grep -qsx 42 "$DOWNLOAD"
      start_waiting ./libexec/deferred-fake
      eventually grep -q "Still downloading: Fake | 42% done. It opens by itself when it is ready." "$NOTIFICATIONS"
      # Now there is somebody who opens it
      click_again
      answered
      go
      end_first
      wait "$waiting" || fail "exit status $?"
      [ "$(cat stdout-first)" = "launched: ''${*:2}" ] || fail "first launch"
      [ "$(cat stdout-waiting)" = "launched: " ] || fail "the click should open the app"
      [ "$(downloads)" = 1 ] || fail "should download once"
      nothing_running
      uninstall
      : > "$CALLS"
      : > "$NOTIFICATIONS"
    }
    opened_by_click ./bin/fake --version
    opened_by_click ./bin/fake "a file"
    opened_by_click ./libexec/deferred-fake --quit
    # Without a display, as over SSH
    printf '#!%s\nunset WAYLAND_DISPLAY DISPLAY\nexec ./bin/fake\n' "$BASH" > ssh
    chmod +x ssh
    opened_by_click ./ssh

    # These open a window
    for arguments in "" "a file"; do
      start_first ''${arguments:+"$arguments"}
      click_again
      answered
      go
      end_first
      [ "$(cat stdout-first)" = "launched: $arguments" ] || fail "first launch"
      uninstall
    done
  '';

  wrapper-click-stop = mkClickCheck "wrapper-click-stop" { gcRoot = true; } ''
    start_server
    start_first
    start_waiting ./wrapper file
    click_again
    answered
    stop_button
    user Click "$id" stop
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    called "nix-store stopped" || fail "the download goes on"
    # The user wants none of them
    eventually gone "$waiting"
    status=0
    wait "$waiting" || status=$?
    [ "$status" = 1 ] && [ ! -s stdout-waiting ] || fail "the waiting launch started, or exit status $status"
    grep -q "its download was stopped" stderr-waiting || fail "should say why"
    [ "$(downloads)" = 1 ] || fail "downloads again"
    ! grep -qi "fail\|could not" "$NOTIFICATIONS" || fail "sounds like an error: $(cat "$NOTIFICATIONS")"
    grep -q "Stopped | Fake was not started." "$NOTIFICATIONS" || fail "should confirm it"
    grep -q "^Result: stopped " "$LOGS/fake.log" || fail "wrong result"
    nothing_running
    [ -z "$(ls -A "$ROOTS")" ] || fail "left a root behind"

    # Later starts have nothing to do with that
    start_first
    start_waiting ./wrapper file
    go
    end_first
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-first stdout-waiting)" = "launched: "$'\n'"launched: file" ] || fail "should start both"

    # Stopped by something else, such as the end of a terminal: the next one takes over
    uninstall
    : > "$CALLS"
    start_first
    start_waiting ./wrapper file
    kill -TERM "$first"
    end_first
    eventually downloaded_twice
    go
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-waiting)" = "launched: file" ] || fail "should take over"
  '';

  # The signal comes when a command has started, but the launcher has not noted its ID
  wrapper-click-stop-early = mkRuntimeCheck "wrapper-click-stop-early" (packageApp { }) ''
    sed -i 's/^\( *\)_deferred_CHILD=\$!$/\1sleep 1; &/' wrapper
    grep -q "sleep 1; *_deferred_CHILD" wrapper || fail "could not add a delay"
    FAKE_SLEEP=30 ./wrapper > stdout 2> stderr < /dev/null &
    first=$!
    eventually called "--realise"
    kill -TERM "$first"
    status=0
    wait "$first" || status=$?
    [ "$status" = 143 ] && [ ! -s stdout ] || fail "started, or exit status $status"
    eventually called "nix-store stopped"
    eventually flock --nonblock "$XDG_RUNTIME_DIR/deferred-apps/fake.lock" true
  '';

  # Stopped when the app is there, but does not run yet
  wrapper-click-stop-finished = mkClickCheck "wrapper-click-stop-finished" { } ''
    start_server
    start_first
    start_waiting ./wrapper file
    # As `deferred-apps stop` does it
    exec 8< "$DOWNLOAD"
    flock 8
    read -r pid start _ < "$DOWNLOAD"
    go
    eventually grep -q "Fake is ready" "$NOTIFICATIONS"
    echo "$pid $start" > "''${DOWNLOAD%.download}.stopped"
    kill -TERM "$pid"
    exec 8<&-
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    status=0
    wait "$waiting" || status=$?
    [ "$status" = 1 ] && [ ! -s stdout-waiting ] || fail "the waiting launch started, or exit status $status"
    grep -q "its download was stopped" stderr-waiting || fail "should say why"
    nothing_running
    # The app is there for the next start
    click_again
    launched ""
  '';

  # While a failure is reported, a click is a new attempt
  wrapper-click-failed = mkClickCheck "wrapper-click-failed" { } ''
    start_server
    {
      echo "#!$BASH"
      echo 'case "$*" in *"Failed to"*) touch failing; while [ -e slow ]; do sleep 0.05; done ;; esac'
      echo 'exec ${pkgs.libnotify}/bin/notify-send "$@"'
    } > fakes/notify-send
    chmod +x fakes/notify-send
    sed -i 's/timeout 3 notify-send/timeout 600 notify-send/' wrapper
    touch slow go
    FAKE_FAIL=1 ./libexec/deferred-fake > stdout-first 2> stderr-first < /dev/null &
    first=$!
    eventually test -e failing
    start_waiting ./libexec/deferred-fake
    [ "$(answers)" = 0 ] || fail "nothing is being downloaded"
    rm slow
    end_first
    [ "$first_status" = 1 ] || fail "exit status $first_status"
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-waiting)" = "launched: " ] || fail "the click was lost"
    nothing_running
  '';

  # The app gets the process ID of its launcher. While somebody checks which process
  # to stop, the launcher must not become the app.
  wrapper-click-stop-late = mkClickCheck "wrapper-click-stop-late" { } ''
    start_server
    start_first
    exec 8< "$DOWNLOAD"
    flock 8
    go
    eventually grep -q "Fake is ready" "$NOTIFICATIONS"
    # It has nothing left to do but to start the app
    launcher_waits() { grep -qz -- --wait /proc/$(cat /proc/"$first"/task/"$first"/children 2>/dev/null | tr -d ' ')/cmdline 2>/dev/null; }
    eventually launcher_waits
    [ ! -s stdout-first ] || fail "the app has started"
    kill -TERM "$first"
    exec 8<&-
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "the signal reached the app, or got lost: $first_status"
    nothing_running
  '';

  # The button waits for the same lock, and then looks again who is downloading
  wrapper-click-stop-lock = mkClickCheck "wrapper-click-stop-lock" { } ''
    start_server
    sleep 300 &
    other=$!
    other_start=$(sed 's/.*) //' "/proc/$other/stat" | cut -d ' ' -f 20)
    sender_waits() { grep -qzx -- "[-]-wait" /proc/[0-9]*/cmdline 2>/dev/null; }
    sender_gone() { ! sender_waits; }
    press_while_locked() {
      click_again
      answered
      stop_button
      exec 8< "$DOWNLOAD"
      flock 8
      user Click "$id" stop
      eventually sender_waits
    }
    nobody_stopped() {
      exec 8<&-
      eventually sender_gone
      eventually no_notify_send
      kill -0 "$first" || fail "$1: stopped the first launch"
      kill -0 "$other" || fail "$1: stopped another process"
      [ ! -e "''${DOWNLOAD%.download}.stopped" ] || fail "$1: told others that it was stopped"
      : > "$NOTIFICATIONS"
    }
    start_first

    # The button belongs to an earlier download
    press_while_locked
    cp "$DOWNLOAD" state
    printf '%s\n' "$other $other_start open" "$STORE/fake-out" 42 > "$DOWNLOAD"
    nobody_stopped "another download"
    cat state > "$DOWNLOAD"

    # The launcher is about to become the app
    press_while_locked
    rm "$DOWNLOAD"
    nobody_stopped "download has ended"

    go
    end_first
    [ "$(cat stdout-first)" = "launched: " ] || fail "should start: $first_status"
    kill "$other"
  '';

  # `deferred-apps stop` on real launchers
  wrapper-click-command = mkClickCheck "wrapper-click-command" { } ''
    start_server
    start_first
    start_waiting ./wrapper file
    ${cli} stop fake > stdout || fail "exit status $?"
    grep -qx "fake: stopped" stdout || fail "should say so"
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    eventually gone "$waiting"
    ! wait "$waiting" || fail "the waiting launch started"
    [ "$(downloads)" = 1 ] || fail "downloads again"
    nothing_running

    # The other launches cannot be told, for example because the disk is full
    mkdir "''${DOWNLOAD%.download}.stopped.new"
    start_first
    ${cli} stop fake > stdout || fail "exit status $?"
    grep -qx "fake: stopped" stdout || fail "should say so"
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    rmdir "''${DOWNLOAD%.download}.stopped.new"

    # The launcher was killed. Its download still has the lock.
    start_first
    kill -KILL "$first"
    end_first
    [ -e "$DOWNLOAD" ] || fail "this should test an old file"
    ! flock --nonblock "$LOCK" true || fail "this should test a lock that is held"
    ${cli} stop --all > stdout || fail "exit status $?"
    grep -q "fake: no launcher is downloading it, but a download that was left behind" stdout ||
      fail "should mention the download"
    ! grep -q "stopped" stdout || fail "stopped something"
    # A click waits for that, and says so
    : > "$NOTIFICATIONS"
    start_waiting ./libexec/deferred-fake
    grep -q "Starting Fake... | Waiting for an earlier download to end..." "$NOTIFICATIONS" ||
      fail "the user should know"
    go
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-waiting)" = "launched: " ] || fail "the click was lost"
    eventually flock --nonblock "$LOCK" true

    # Another process has the ID by now
    uninstall
    sleep 60 &
    other=$!
    mkdir -p "$HOME/.local/share/deferred-apps/apps.d"
    exec 8>> "$LOCK"
    flock 8
    printf '%s\n' "$other 1 open" "$STORE/fake-out" 42 > "$DOWNLOAD"
    ${cli} stop fake > stdout || fail "exit status $?"
    grep -q "fake: no launcher is downloading it" stdout || fail "stopped something"
    kill -0 "$other" || fail "hit another process"
    # A click does not believe it either
    start_waiting ./libexec/deferred-fake
    exec 8>&-
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-waiting)" = "launched: " ] || fail "should start the app"
    kill -0 "$other" || fail "hit another process"
    kill "$other"
  '';

  # A stop also ends a launch that has not asked for the lock yet, but not one that
  # starts after it
  wrapper-click-stop-lookup = mkRuntimeCheck "wrapper-click-stop-lookup" (pnameApp { }) ''
    {
      head -n 1 fakes/nix
      echo 'if [[ $* == *--dry-run* ]]; then'
      echo '  [ -z "''${HOLD:-}" ] || { touch resolving; until [ -e resolved ]; do sleep 0.05; done; }'
      echo 'else until [ -e go ]; do sleep 0.05; done; fi'
      tail -n +2 fakes/nix
    } > tmp-fake
    cat tmp-fake > fakes/nix
    ./wrapper > stdout-first 2> stderr-first < /dev/null &
    first=$!
    eventually grep -qsx download "$XDG_RUNTIME_DIR/deferred-apps/hello.download"
    HOLD=1 ./wrapper file > stdout-second 2> stderr-second < /dev/null &
    second=$!
    eventually test -e resolving
    ${cli} stop hello > stdout || fail "exit status $?"
    grep -qx "hello: stopped" stdout || fail "should say so"
    ! wait "$first" || fail "the first launch started"
    touch resolved go
    status=0
    wait "$second" || status=$?
    [ "$status" = 1 ] && [ ! -s stdout-second ] || fail "the second launch started, or exit status $status"
    grep -q "its download was stopped" stderr-second || fail "should say why"
    launch file
    launched file
  '';

  # A launcher only ends when its notification has been sent. A click after Stop starts
  # the app again.
  wrapper-click-after-stop = mkClickCheck "wrapper-click-after-stop" { } ''
    start_server
    {
      echo "#!$BASH"
      echo 'if [ -e slow ]; then touch notifying; while [ -e slow ]; do sleep 0.05; done; fi'
      echo 'exec ${pkgs.libnotify}/bin/notify-send "$@"'
    } > fakes/notify-send
    chmod +x fakes/notify-send
    rm -f go
    touch slow
    ./libexec/deferred-fake > stdout-first 2> stderr-first < /dev/null &
    first=$!
    eventually test -e notifying
    ${cli} stop fake > stdout-stop &
    stop=$!
    eventually test -e "''${DOWNLOAD%.download}.stopped"
    ./libexec/deferred-fake > stdout-second 2> stderr-second < /dev/null &
    second=$!
    # On a busy computer, the first one may have ended already
    went_on() { grep -q "Waiting for another launch" stderr-second || gone "$second" || downloaded_twice; }
    eventually went_on
    rm slow
    go
    wait "$stop" || fail "could not stop it"
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    wait "$second" || fail "exit status $?"
    [ "$(cat stdout-second)" = "launched: " ] || fail "the new click was lost"
    nothing_running
  '';

  # A launch that cannot have a lock knows nothing about others
  wrapper-click-no-lock = mkRuntimeCheck "wrapper-click-no-lock" (packageApp { }) ''
    mkdir "$XDG_RUNTIME_DIR/deferred-apps"
    echo "1 2" > "$XDG_RUNTIME_DIR/deferred-apps/fake.stopped"
    chmod 500 "$XDG_RUNTIME_DIR/deferred-apps"
    launch file
    chmod 700 "$XDG_RUNTIME_DIR/deferred-apps"
    launched file
  '';

  wrapper-click-finishing = mkFinishingCheck "wrapper-click-finishing" { } "";
  wrapper-click-finishing-ask =
    mkFinishingCheck "wrapper-click-finishing-ask" { openAfterDownload = "ask"; }
      ''
        # Now the first launch asks, and the click is the answer
        long_after 0
        finish_first 1.1
        click_in_background
        eventually waits "$second"
        rm slow
        end_first
        [ "$first_status" = 0 ] && [ ! -s stdout-first ] || fail "both have started: $first_status"
        wait "$second" || fail "exit status $?"
        [ "$(cat stdout-second)" = "launched: " ] || fail "the click was lost"
      '';

  # Ctrl+Z
  wrapper-click-suspended = mkClickCheck "wrapper-click-suspended" { } ''
    start_server
    start_first
    child=$(tr -d ' ' < "/proc/$first/task/$first/children")
    kill -STOP "$first" $child
    timeout 10 ${cli} stop fake > stdout || fail "exit status $?"
    end_first
    [ "$first_status" = 143 ] && [ ! -s stdout-first ] || fail "started, or exit status $first_status"
    eventually flock --nonblock "$LOCK" true
    nothing_running
  '';

  # What the first launch does before, during and after the download
  wrapper-click-phases =
    mkClickCheck "wrapper-click-phases"
      {
        confirmDownload = "ask";
        openAfterDownload = "ask";
      }
      ''
        { echo "#!$BASH"; echo 'touch asking; until [ -e yes ]; do sleep 0.05; done'; } > fakes/zenity
        chmod +x fakes/zenity
        # Looking up the size takes until the test says so
        hold='case "$*" in *--dry-run*) touch checking; until [ -e checked ]; do sleep 0.05; done ;; esac'
        { head -n 1 fakes/nix-store; echo "$hold"; tail -n +2 fakes/nix-store; } > tmp-fake
        cat tmp-fake > fakes/nix-store
        start_server
        ./libexec/deferred-fake > stdout-first 2> stderr-first < /dev/null &
        first=$!
        eventually test -e checking
        click_again
        answered
        eventually grep -q "Stop The download is starting: Fake | When it is ready, it opens or a notification asks you." "$NOTIFICATIONS"
        touch checked
        eventually test -e asking
        click_again
        answered
        eventually grep -q "Stop Waiting for your answer: Fake | A dialog or a terminal asks if it may be downloaded. When it is ready" "$NOTIFICATIONS"
        touch yes
        eventually grep -qx 42 "$DOWNLOAD"
        click_again
        answered
        eventually grep -q "Stop Still downloading: Fake | 42% done. When it is ready, it opens or a notification asks you." "$NOTIFICATIONS"
        # Only a download of more than 0 seconds is long here
        sleep 1.1
        go
        question
        # Now the app is there, and a click opens it
        click_again
        launched ""
        end_first
        [ "$first_status" = 0 ] && [ ! -s stdout-first ] || fail "both have started"
        nothing_running
      '';

  # No buttons, an old notify-send, or nobody who listens
  wrapper-click-no-button = mkClickCheck "wrapper-click-no-button" { } ''
    start_server NO_ACTIONS=1
    start_first
    click_again
    answered
    eventually grep -q "Still downloading: Fake | 42% done" "$NOTIFICATIONS"
    eventually no_notify_send
    [ "$(grep -c "Still downloading" "$NOTIFICATIONS")" = 1 ] || fail "should say it once"

    {
      echo "#!$BASH"
      echo 'case "$*" in *--action*) exit 1 ;; *) echo "$*" >> old-notify-send ;; esac'
    } > fakes/notify-send
    sed -i "s|old-notify-send|$PWD/&|" fakes/notify-send
    chmod +x fakes/notify-send
    click_again
    answered
    eventually grep -qs "Still downloading: Fake 42% done" old-notify-send
    rm fakes/notify-send

    DBUS_SESSION_BUS_ADDRESS="unix:path=$PWD/none" click_again
    answered
    go
    end_first
    [ "$(cat stdout-first)" = "launched: " ] || fail "first click"
  '';

  wrapper-click-generic = mkClickCheck "wrapper-click-generic" { notificationDetail = "generic"; } ''
    start_server
    start_first
    click_again
    answered
    stop_button
    grep -q "transient=True actions=stop,Stop Still downloading: an application | 42% done" "$NOTIFICATIONS" ||
      fail "wrong answer"
    ! grep -qi fake "$NOTIFICATIONS" || fail "shows the name"
    go
    end_first
  '';

  # The entry of some apps always has arguments, as in "firefox --name firefox %U"
  wrapper-click-menu-arguments =
    let
      app =
        exec:
        packageApp {
          package = mockPackage // {
            desktopItem = pkgs.makeDesktopItem {
              name = "fake";
              desktopName = "Fake";
              inherit exec;
            };
          };
        };
      hasArguments =
        exec: arguments:
        lib.hasInfix "\n_deferred_MENU_ARGS=\"${arguments}\"\n" (app exec).wrapperScript.text;
    in
    assert hasArguments "fake --name fake %U" "--name fake";
    assert hasArguments "fake %f" "";
    assert hasArguments "fake" "";
    assert hasArguments "other --x" "";
    assert hasArguments "fake --class %c" "";
    assert hasArguments ''fake "a b"'' "";
    mkClickCheck "wrapper-click-menu-arguments"
      { inherit ((app "fake --name fake %U").deferred) package; }
      ''
        start_server
        start_first --name fake
        click_again --name fake
        answered
        stop_button
        start_waiting ./libexec/deferred-fake --name fake file
        go
        end_first
        wait "$waiting" || fail "exit status $?"
        [ "$(cat stdout-waiting)" = "launched: --name fake file" ] || fail "should open the file"

        # The command alone may do something else than the entry
        uninstall
        mkdir bin
        ln -s ../wrapper bin/fake
        rm go
        ./bin/fake > stdout-first 2> stderr-first < /dev/null &
        first=$!
        eventually grep -qsx 42 "$DOWNLOAD"
        start_waiting ./libexec/deferred-fake --name fake
        go
        end_first
        wait "$waiting" || fail "exit status $?"
        [ "$(cat stdout-waiting)" = "launched: --name fake" ] || fail "the click was lost"
      '';

  wrapper-click-pname = mkRuntimeCheck "wrapper-click-pname" (pnameApp { }) ''
    export WAYLAND_DISPLAY=wayland-0
    mkdir libexec
    ln -s ../wrapper libexec/deferred-hello
    { head -n 1 fakes/nix; echo '[[ $* == *--dry-run* ]] || until [ -e go ]; do sleep 0.05; done'; tail -n +2 fakes/nix; } > tmp-fake
    cat tmp-fake > fakes/nix
    ./libexec/deferred-hello > stdout-first 2> stderr-first < /dev/null &
    first=$!
    eventually grep -qsx download "$XDG_RUNTIME_DIR/deferred-apps/hello.download"
    timeout 90 ./libexec/deferred-hello > stdout 2> stderr < /dev/null || fail "exit status $?"
    [ ! -s stdout ] || fail "started"
    eventually called "--action=stop=Stop --app-name=Deferred Apps"
    called "Still downloading: Hello It opens by itself when it is ready." || fail "wrong answer"
    touch go
    wait "$first" || fail "exit status $?"
    [ "$(cat stdout-first)" = "launched: " ] || fail "first click"
  '';

  # An update in the background opens nothing when it ends
  wrapper-click-update = mkUpdateCheck "wrapper-click-update" { gcRoot = true; } ''
    ${clickHarness}
    : > "$CALLS"
    click_again
    started fake-out
    eventually grep -qsx 42 "$DOWNLOAD"
    # The old version is there, so it starts again
    click_again
    started fake-out
    ! called --action || fail "nobody waits"

    # Without it, one click waits and opens the update. The next one does not.
    forget fake-out
    start_waiting ./libexec/deferred-fake
    eventually called "Still downloading: Fake 42% done. It opens by itself when it is ready."
    grep -q "^opener " "$DOWNLOAD" || fail "others do not know"
    click_again
    [ "$status" = 0 ] && [ ! -s stdout ] || fail "third click: started, or exit status $status"
    go
    wait "$waiting" || fail "exit status $?"
    [ "$(cat stdout-waiting)" = "launched: fake-new " ] || fail "should open the update"
    [ "$(downloads)" = 1 ] || fail "should download once"
    settle
  '';

  # A third click while the update ends. The second one opens the app.
  wrapper-click-update-ends = mkUpdateCheck "wrapper-click-update-ends" { } ''
    ${clickHarness}
    click_again
    started fake-out
    eventually grep -qsx 42 "$DOWNLOAD"
    forget fake-out
    start_waiting ./libexec/deferred-fake
    {
      head -n 1 fakes/notify-send
      echo "[[ \$* != *'Fake is downloaded'* ]] || { touch $PWD/ending; while [ -e $PWD/slow ]; do sleep 0.05; done; }"
      tail -n +2 fakes/notify-send
    } > tmp-fake
    touch slow
    cat tmp-fake > fakes/notify-send
    go
    eventually test -e ending
    ./libexec/deferred-fake > stdout-third 2> stderr-third < /dev/null &
    third=$!
    ends_or_waits() { gone "$third" || waits "$third"; }
    eventually ends_or_waits
    rm slow
    wait "$waiting" || fail "exit status $?"
    wait "$third" || fail "exit status $?"
    [ "$(cat stdout-waiting stdout-third)" = "launched: fake-new " ] || fail "should open once"
    settle
  '';

  wrapper-click-update-stopped = mkUpdateCheck "wrapper-click-update-stopped" { gcRoot = true; } ''
    ${clickHarness}
    click_again
    started fake-out
    eventually grep -qsx 42 "$DOWNLOAD"
    ${cli} stop fake > stdout || fail "exit status $?"
    grep -qx "fake: stopped" stdout || fail "should say so"
    settle
    called "nix-store stopped" || fail "the download goes on"
    called "Stopped: the update of Fake It downloads the next time you open Fake." || fail "should say so"
    ! called "could not be downloaded" || fail "sounds like an error"
    grep -q "^Result: update-stopped " "$LOGS/fake.log" || fail "wrong result"
    [ ! -e "$DOWNLOAD" ] || fail "left the state behind"
    # The next start tries again, and does not talk about a failure
    : > "$CALLS"
    go
    click_again
    started fake-out
    settle
    called "The update to 2.0 is downloading. It opens next time." || fail "wrong words"
    launch
    started fake-new
  '';

  # Stopped when it has just finished
  wrapper-click-update-stopped-late = mkUpdateCheck "wrapper-click-update-stopped-late" { } ''
    ${clickHarness}
    click_again
    started fake-out
    eventually grep -qsx 42 "$DOWNLOAD"
    # As `deferred-apps stop` does it
    exec 8< "$DOWNLOAD"
    flock 8
    read -r pid start _ < "$DOWNLOAD"
    go
    eventually called "Fake 2.0 is ready"
    echo "$pid $start" > "''${DOWNLOAD%.download}.stopped"
    kill -TERM "$pid"
    exec 8<&-
    settle
    eventually gone "$pid"
    ! called "could not be downloaded" || fail "reports a failure"
    ! called "Stopped" || fail "nothing was stopped"
    grep -q "^Result: update-downloaded " "$LOGS/fake.log" || fail "wrong result"
    [ "$(wc -l < "$UPDATES/fake.waiting")" = 1 ] || [ -z "$(sed -n 2p "$UPDATES/fake.waiting")" ] ||
      fail "recorded a failure: $(cat "$UPDATES/fake.waiting")"
    [ ! -e "$DOWNLOAD" ] || fail "left the state behind"
    launch
    started fake-new
  '';
}
