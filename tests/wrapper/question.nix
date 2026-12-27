# openAfterDownload = "ask", the question after a long download.
{ pkgs, harness, ... }:

let
  inherit (harness)
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    mkQuestionCheck
    mkShellcheck
    ;

  slowFsync = pkgs.runCommandCC "slow-fsync.so" { } ''
    echo '#include <unistd.h>
    int fsync(int fd) { usleep(700000); return 0; }' > slow.c
    $CC -shared -fPIC -o "$out" slow.c
  '';
in
{
  wrapper-shellcheck-question = mkShellcheck "wrapper-shellcheck-question" (packageApp {
    openAfterDownload = "ask";
    updates = "background";
  });
  wrapper-shellcheck-question-pname = mkShellcheck "wrapper-shellcheck-question-pname" (pnameApp {
    openAfterDownload = "ask";
  });

  wrapper-question-open = mkQuestionCheck "wrapper-question-open" { } ''
    # Shows the arguments one by one, and the token
    install_fake() {
      mkdir -p "$1/bin"
      {
        echo "#!$BASH"
        echo 'printf "<%s>" "$@"; echo " $XDG_ACTIVATION_TOKEN $DESKTOP_STARTUP_ID"'
        echo 'read -r children < /proc/$$/task/$$/children; echo "children: $children"'
        echo 'for fd in /proc/$$/fd/*; do readlink "$fd"; done > app-files; exit 0'
      } > "$1/bin/fake"
      chmod +x "$1/bin/fake"
      echo "$1" >> "$VALID"
    }
    export -f install_fake
    start_server TOKEN="token of/the_click"

    click "two words" "it's \"quoted\"" '$HOME `id` *' "" $'two\nlines'
    question
    line=$(grep "actions=default" "$NOTIFICATIONS")
    [ "$line" = "notify $id replaces=0 urgency=1 timeout=0 transient=False actions=default,Open,open,Open Fake is ready | Open it when it suits you." ] ||
      fail "wrong question: $line"
    # Nothing starts by itself, others can use the lock, and the garbage collector
    # sees the package in the environment of a process
    [ ! -s stdout ] || fail "started before the answer"
    eventually flock --nonblock "$LOCK" true
    # Processes may end while cat reads the list
    { cat /proc/[0-9]*/environ 2>/dev/null || true; } | tr '\0' '\n' > environments
    grep -qx "_deferred_IN_USE=$STORE/fake-out" environments || fail "package is not protected"

    user Click "$id" open
    ended
    [ "$status" = 0 ] || fail "exit status $status"
    expected=$(printf '%s\n' "<two words><it's \"quoted\"><\$HOME \`id\` *><><two" \
      "lines> token of/the_click token of/the_click" "children: ")
    [ "$(cat stdout)" = "$expected" ] || fail "wrong arguments, token or children"
    ! grep -E "fake\.(question|lock)" app-files || fail "the app has files of the launcher"
    nothing_left

    # Now that it is there, it starts at once
    click again
    ended
    [ "$(questions)" = 1 ] && grep -q "<again>" stdout || fail "asked again"

    # A click on the text, on a desktop without tokens
    uninstall
    kill "$server"
    start_server
    XDG_ACTIVATION_TOKEN=old click
    question
    user Click "$id" default
    ended
    grep -q "<> old " stdout || fail "wrong token without a new one"
  '';

  wrapper-question-closed = mkQuestionCheck "wrapper-question-closed" { } ''
    start_server
    click file
    question
    user Dismiss "$id"
    ended
    [ "$status" = 1 ] && [ ! -s stdout ] || fail "started, or exit status $status"
    grep -q "fake is downloaded, but was not opened" "$LOGS/fake.log" || fail "log does not say so"
    nothing_left
    # The next click starts it without a question
    launch file
    launched file
    [ "$(downloads)" = 0 ] && [ "$(questions)" = 1 ] || fail "should start at once"

    # Nobody answers
    uninstall
    sed -i 's/^_deferred_QUESTION_TIMEOUT=.*/_deferred_QUESTION_TIMEOUT=1/' wrapper
    click file
    ended
    [ "$status" = 1 ] && [ ! -s stdout ] || fail "timeout: started, or exit status $status"
    question
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    nothing_left
    # Who comes back later still learns the result
    tail -n 2 "$NOTIFICATIONS" | grep -q "^notify .* replaces=0 urgency=1 .* actions= Download finished: Fake | Start it again when you need it.$" ||
      fail "the question left nothing behind"

    # Stopping the launcher takes the question away
    uninstall
    sed -i 's/^_deferred_QUESTION_TIMEOUT=.*/_deferred_QUESTION_TIMEOUT=1800/' wrapper
    : > "$NOTIFICATIONS"
    click file
    question
    eventually flock --nonblock "$LOCK" true
    kill -TERM "$launcher"
    ended
    [ "$status" = 143 ] && [ ! -s stdout ] || fail "stopped: exit status $status"
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    # Also if notify-send has just been started
    uninstall
    : > "$NOTIFICATIONS"
    cp wrapper wrapper-normal
    sed -i 's|^\( *\)-- "$title" "Open it when .*|&\n\1sleep 1|' wrapper
    ! cmp -s wrapper wrapper-normal || fail "could not add a delay"
    click file
    question
    kill -TERM "$launcher"
    ended
    [ "$status" = 143 ] && [ ! -s stdout ] || fail "stopped early: exit status $status"
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    cat wrapper-normal > wrapper
    # A pipe of a launch that was killed does no harm
    [ -p "$PIPE" ] || fail "this should test an old pipe"
    launch file
    launched file
    nothing_left
  '';

  wrapper-question-second-click = mkQuestionCheck "wrapper-question-second-click" { } ''
    start_server
    click first
    question
    launch second
    launched second
    [ "$(downloads)" = 0 ] || fail "downloaded again"
    ended
    [ "$status" = 0 ] || fail "exit status $status"
    [ ! -s stderr ] || fail "says something"
    eventually grep -qx "close $id" "$NOTIFICATIONS"
    nothing_left

    # A click in the moment before the question is on the screen, or before the
    # launcher has even started to show it
    for slow in "0.5 --action" "2 --action" "0.5 is downloaded" "0 slow-id"; do
      read -r delay words <<< "$slow"
      uninstall
      : > "$NOTIFICATIONS"
      {
        echo "#!$BASH"
        echo "[[ \$* != *'$words'* ]] || sleep $delay"
        # Between reporting the ID and handling signals, notify-send calls fsync
        [ "$words" != slow-id ] || echo 'export LD_PRELOAD=${slowFsync}'
        echo 'exec ${pkgs.libnotify}/bin/notify-send "$@"'
      } > fakes/notify-send
      chmod +x fakes/notify-send
      click first
      eventually test -p "$PIPE"
      launch second
      launched second
      ended
      [ "$status" = 0 ] && [ "$(cat stdout)" = "launched: second" ] || fail "early click ($slow): exit status $status"
      question
      eventually grep -qx "close $id" "$NOTIFICATIONS"
      nothing_left
    done
    rm fakes/notify-send

    # A click during the download: in the end there is one question, that of the
    # newest click
    for ((round = 1; round <= 5; round++)); do
      uninstall
      : > "$NOTIFICATIONS"
      : > "$CALLS"
      ./wrapper first > stdout-first 2> stderr-first < /dev/null &
      first=$!
      eventually test -e "$XDG_RUNTIME_DIR/deferred-apps/fake.download"
      # Bash counts whole seconds. This one waits for more than one of them.
      click second
      status=0
      wait "$first" || status=$?
      [ "$status" = 0 ] && [ ! -s stdout-first ] || fail "first launch: $status"
      eventually flock --nonblock "$LOCK" true
      question
      [ "$(questions)" = 2 ] || fail "$(questions) questions"
      user Click "$id" open
      ended
      launched second
      [ "$(downloads)" = 1 ] || fail "should download once"
      eventually all_closed
      nothing_left
    done
  '';

  # In all these cases the app opens as without the option
  wrapper-question-not-asked = mkQuestionCheck "wrapper-question-not-asked" { } ''
    opens() {
      launch "a b"
      launched "a b"
      [ ! -e "$PIPE" ] || fail "left the pipe behind"
    }
    start_server NO_ACTIONS=1
    opens
    # A question without buttons does not stay on the screen
    tail -n 1 "$NOTIFICATIONS" | grep -q "^notify 2 replaces=2 urgency=0 timeout=2000 .* Fake is ready | $" ||
      fail "no buttons: wrong last notification"
    kill "$server"

    start_server
    uninstall
    launch_tty ""
    grep -q "launched:" stdout || fail "did not start in a terminal"
    [ "$(questions)" = 0 ] || fail "asked in a terminal"
    # Nobody looks at this terminal, so the notification is right
    uninstall
    launch_hidden_tty &
    hidden=$!
    question
    user Click "$id" open
    wait "$hidden" || fail "exit status $?"
    : > "$NOTIFICATIONS"
    uninstall
    long_after 45
    opens
    [ "$(questions)" = 0 ] || fail "asked in a terminal, or after a short download"
    long_after 0

    # An old notify-send
    uninstall
    {
      echo "#!$BASH"
      echo 'case "$*" in *--action*) exit 1 ;; *) echo 1 ;; esac'
    } > fakes/notify-send
    chmod +x fakes/notify-send
    opens
    rm fakes/notify-send

    # Nobody listens
    uninstall
    DBUS_SESSION_BUS_ADDRESS="unix:path=$PWD/none" opens
    uninstall
    sed -i 's/SHOW_NOTIFICATION="1"/SHOW_NOTIFICATION="0"/' wrapper
    opens
    [ "$(questions)" = 0 ] || fail "asked with notifications off"
  '';

  # The time that the user needs to agree to the download does not count
  wrapper-question-confirm =
    mkQuestionCheck "wrapper-question-confirm" { confirmDownload = "ask"; }
      ''
        long_after 45
        printf '#!%s\n' "$BASH" > fakes/zenity
        chmod +x fakes/zenity
        start_server
        # Bash starts to count here, as if the launch had begun earlier
        SECONDS=1000 launch
        launched ""
        [ "$(questions)" = 0 ] || fail "counted the time before the download"
        uninstall
        long_after 0
        click
        question
        user Click "$id" open
        ended
        launched ""
      '';

  wrapper-question-generic =
    mkQuestionCheck "wrapper-question-generic" { notificationDetail = "generic"; }
      ''
        start_server
        click
        question
        # A transient notification would disappear before it is answered
        grep -q "transient=False actions=default,Open,open,Open An application is ready |" "$NOTIFICATIONS" ||
          fail "wrong question"
        ! grep -qi fake "$NOTIFICATIONS" || fail "shows the name"
        user Click "$id" open
        ended
        launched ""
      '';

  wrapper-question-pname =
    mkRuntimeCheck "wrapper-question-pname" (pnameApp { openAfterDownload = "ask"; })
      ''
        long_after 0
        # The user presses the button at once
        cat > fakes/notify-send <<'FAKE'
        #!${pkgs.runtimeShell}
        echo "notify-send $* for $_deferred_IN_USE" >> "$CALLS"
        case "$*" in
          *--action*) printf '%s\n' 9 open "" >&3 ;;
          *) echo 7 ;;
        esac
        FAKE
        cat > slow <<'SLOW'
        [[ $* == *--dry-run* ]] || sleep 1.2
        SLOW
        { head -n 1 fakes/nix; cat slow; tail -n +2 fakes/nix; } > tmp-fake
        cat tmp-fake > fakes/nix
        launch "a b"
        launched "a b"
        called "Hello is ready Open it when it suits you. for $STORE/hello" || fail "did not ask"
        called "$STORE/hello-man" || fail "does not protect all outputs"
        # Looking it up is slow, but that is no download
        sed -i 's/ || sleep/ \&\& sleep/' fakes/nix
        launch "a b"
        launched "a b"
        ! called --action || fail "asked without a download"
      '';

  # An old version starts at once. The update behind it never opens a window.
  wrapper-question-update = mkUpdateCheck "wrapper-question-update" { openAfterDownload = "ask"; } ''
    long_after 0
    FAKE_SLEEP=1.2 launch
    started fake-out
    settle
    ! called --action || fail "asked for an app that is open"
  '';
}
