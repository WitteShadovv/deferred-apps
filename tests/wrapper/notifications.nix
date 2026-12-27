# Notifications, and names that a desktop or a shell could misread.
{ harness, ... }:

let
  inherit (harness)
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    mkQuestionCheck
    mkClickCheck
    ;
in
{
  # "Downloading" is shown when, and only when, there is something to download
  wrapper-notify-package = mkRuntimeCheck "wrapper-notify-package" (packageApp { }) ''
    launch
    launched ""
    [ "$(count_new)" = 1 ] || fail "first launch should notify once"
    launch
    launched ""
    [ "$(count notify-send)" = 0 ] || fail "second launch should not notify"
  '';

  # GNOME shows no popup for low urgency. One is enough, the updates are quiet.
  wrapper-notify-urgency = mkRuntimeCheck "wrapper-notify-urgency" (packageApp { }) ''
    launch
    launched ""
    [ "$(count "--urgency=normal")" = 1 ] || fail "should show one popup"
    grep -F notify-send "$CALLS" | head -n 1 | grep -q -- "--urgency=normal .*Starting" || fail "the first one should be the popup"
    [ "$(count "--urgency=low")" = 2 ] || fail "size and end should be quiet"

    uninstall
    launch_tty ""
    [ "$(count "--urgency=low")" = 3 ] || fail "should notify"
    ! called "--urgency=normal" || fail "the terminal shows it already"
  '';

  # Plasma closes a popup after 5 seconds, and an update does not bring it back
  wrapper-notify-plasma = mkClickCheck "wrapper-notify-plasma" { } ''
    export XDG_CURRENT_DESKTOP=KDE
    install_fake() {
      mkdir -p "$1/bin"
      printf '%s\n' "#!$BASH" 'read -r children < /proc/$$/task/$$/children; echo "children: $children"' \
        'for fd in /proc/$$/fd/*; do readlink "$fd"; done > app-files; exit 0' > "$1/bin/fake"
      chmod +x "$1/bin/fake"
      echo "$1" >> "$VALID"
    }
    start_server
    start_first
    sleep 2.1
    go
    end_first
    [ "$(cat stdout-first)" = "children: " ] || fail "the app has a child of the launcher"
    [ "$(grep -c "^pipe:" app-files)" = 0 ] || fail "the app has a file of the launcher"
    [ "$(grep -c "Starting Fake" "$NOTIFICATIONS")" -ge 2 ] || fail "no progress"
    ! grep "Starting Fake" "$NOTIFICATIONS" | grep -v "timeout=0 " || fail "the popup would close"
    grep "Fake is ready" "$NOTIFICATIONS" | grep -q "timeout=2000 " || fail "the popup would stay"
    nothing_running

    uninstall
    FAKE_FAIL=1 launch
    grep "Failed to start" "$NOTIFICATIONS" | tail -n 1 | grep -q "replaces=0 .*timeout=-1 " || fail "no popup for the failure"
    nothing_running

    : > "$NOTIFICATIONS"
    export XDG_CURRENT_DESKTOP=GNOME
    launch
    grep -q "Starting Fake" "$NOTIFICATIONS" || fail "no notification"
    ! grep "timeout=0 " "$NOTIFICATIONS" || fail "only for Plasma"
  '';

  # Who closes the progress does not want to see it again
  wrapper-notify-plasma-closed = mkClickCheck "wrapper-notify-plasma-closed" { } ''
    export XDG_CURRENT_DESKTOP=KDE
    start_server
    step() {
      echo '@nix {"action":"result","fields":['$1'0,1000,0,0],"id":21,"type":105}'
      echo "until $PWD/go$1"
    }
    { step 60; step 70; step 80; } >> log
    start_again() {
      uninstall
      rm -f go60 go70 go80
      : > "$NOTIFICATIONS"
      start_first
      eventually grep -q "Starting Fake" "$NOTIFICATIONS"
      progress=$(sed -n 's/^notify \([0-9]*\) .*Starting.*/\1/p' "$NOTIFICATIONS" | tail -n 1)
    }
    # The updates are at least two seconds apart
    reach() {
      sleep 2.1
      touch "$1"
      eventually grep -qx "$2" "$DOWNLOAD"
      sleep 0.5
    }
    close_progress() {
      user Dismiss "$progress"
      before=$(wc -l < "$NOTIFICATIONS")
    }
    silent() { [ "$(wc -l < "$NOTIFICATIONS")" = "$before" ] || fail "$1"; }

    start_again
    close_progress
    reach go 60
    reach go60 70
    touch go70 go80
    end_first
    [ "$(cat stdout-first)" = "launched: " ] || fail "should start the app"
    silent "shows it again"
    nothing_running

    # A failure is news
    start_again
    close_progress
    reach go 60
    silent "shows it again"
    cp log log-good
    echo "fail" >> log
    touch go60 go70 go80
    end_first
    [ "$first_status" = 1 ] || fail "should fail: $first_status"
    grep -q "replaces=0 .*Failed to start Fake" "$NOTIFICATIONS" || fail "no message about the failure"
    nothing_running
    mv log-good log

    # A second click closes it for the answer. Later, it is back.
    start_again
    click_again
    answered
    stop_button
    grep -qx "close $progress" "$NOTIFICATIONS" || fail "the progress is still on the screen"
    touch -d "1 minute ago" "''${DOWNLOAD%.download}.notice"
    reach go 60
    grep -q "60% done, " "$NOTIFICATIONS" || fail "the progress does not come back"
    close_progress
    reach go60 70
    silent "shows it again after a click"
    touch go70 go80
    end_first
    nothing_running

    # As after Ctrl+Z, if only the launcher goes on
    start_again
    kill -STOP "$(grep -lzx -- "[-]-wait" /proc/[0-9]*/cmdline | cut -d / -f 3)"
    touch go go60 go70 go80
    end_first
    nothing_running

    # Nobody else would close it
    start_again
    kill -KILL "$first"
    eventually grep -qx "close $progress" "$NOTIFICATIONS"
    eventually no_notify_send
    touch go go60 go70 go80
  '';

  wrapper-notify-pname = mkRuntimeCheck "wrapper-notify-pname" (pnameApp { }) ''
    launch
    launched ""
    [ "$(count_new)" = 1 ] || fail "first launch should notify once"
    [ "$(count "nix build")" = 2 ] || fail "should look it up and download it, nothing else"
    launch
    launched ""
    [ "$(count "nix build")" = 1 ] || fail "should evaluate once"
    [ "$(count notify-send)" = 0 ] || fail "should not notify when the package is present"
  '';

  wrapper-notify-disabled =
    mkRuntimeCheck "wrapper-notify-disabled" (pnameApp { showNotification = false; })
      ''
        launch
        launched ""
        uninstall
        FAKE_FAIL=1 launch
        [ "$status" != 0 ] || fail "should fail"
        ! called notify-send || fail "notifications are disabled"
      '';

  # The name in the menu, with everything that notify-send, the desktop, a dialog or
  # the shell could misread. The server gets the text as the real notify-send sends it.
  wrapper-display-name =
    mkQuestionCheck "wrapper-display-name"
      {
        desktopName = "Größe &amp; <b>\"Fake\"</b>\n\\n\\t $HOME `id`";
        confirmDownload = "ask";
      }
      ''
        cat > name <<'NAME'
        Größe &amp; <b>"Fake"</b> \n\t $HOME `id`
        NAME
        cat > name-in-text <<'NAME'
        Größe &amp;amp; &lt;b&gt;"Fake"&lt;/b&gt; \n\t $HOME `id`
        NAME
        # The dialogs replace the backslashes themselves
        sed 's|\\|&&|g' name-in-text > name-in-dialog
        dialog() {
          { echo "#!$BASH"; echo 'printf "%s\n" "$@" > dialog'; } > "fakes/$1"
          chmod +x "fakes/$1"
        }
        start_server
        dialog zenity
        click
        question
        user Click "$id" open
        ended
        launched ""
        grep -qxF -- "--text=Download $(cat name-in-dialog) (8.1 MiB)?" dialog || fail "zenity: $(cat dialog)"
        ! grep -qx -- --no-markup dialog || fail "zenity would show the markup"
        grep -qF " Starting $(cat name)... | Downloading application" "$NOTIFICATIONS" || fail "wrong name: $(cat "$NOTIFICATIONS")"
        grep -qF " $(cat name) is ready |" "$NOTIFICATIONS" || fail "wrong question: $(cat "$NOTIFICATIONS")"
        # What the user has to type or to look for
        grep -q "Downloading fake: 8.1 MiB" stderr && [ -s "$LOGS/fake.log" ] || fail "should keep the technical name"
        ! grep -q "Fake" stderr || fail "should keep the technical name"

        uninstall
        rm fakes/zenity
        dialog kdialog
        FAKE_FAIL=1 launch
        grep -qxF -- "<qt>Download $(cat name-in-dialog) (8.1 MiB)?</qt>" dialog || fail "kdialog: $(cat dialog)"
        grep -qF " Failed to start $(cat name) | Could not download $(cat name-in-text): Nix reported an error. Details: $LOGS/fake.log" "$NOTIFICATIONS" ||
          fail "wrong failure: $(cat "$NOTIFICATIONS")"
        grep -q "Could not download fake: Nix reported an error" stderr || fail "should keep the technical name"

        uninstall
        launch_tty $'n\n'
        grep -q "Download fake (8.1 MiB)?" stdout || fail "should keep the technical name"
      '';

  wrapper-display-name-generic =
    mkRuntimeCheck "wrapper-display-name-generic"
      (packageApp {
        desktopName = "Secret";
        notificationDetail = "generic";
        confirmDownload = "ask";
      })
      ''
        { echo "#!$BASH"; echo 'echo "zenity $*" >> "$CALLS"'; } > fakes/zenity
        chmod +x fakes/zenity
        FAKE_FAIL=1 launch
        called "Download an application (8.1 MiB)?" || fail "wrong question"
        called "Failed to start an application" || fail "wrong failure"
        ! grep -E "notify-send|zenity" "$CALLS" | grep -i "secret\|fake" || fail "names the app"
      '';

  wrapper-display-name-update =
    mkUpdateCheck "wrapper-display-name-update" { desktopName = "R&D <1>"; }
      ''
        FAKE_FAIL=1 launch
        started fake-out
        settle
        called "Old version opened: R&D <1> 1.0 The update to 2.0 is downloading." || fail "wrong name"
        called "The update of R&D <1> could not be downloaded You are still using 1.0. Could not download R&amp;D &lt;1&gt;:" || fail "wrong name"
        launch_tty ""
        grep -q "deferred-apps: Old version opened: fake 1.0" stdout || fail "should keep the technical name"
        settle
      '';

  # A desktop can take the text of a notification for markup
  wrapper-update-markup = mkUpdateCheck "wrapper-update-markup" { } ''
    sed -i 's|^_deferred_VERSION="2.0"|_deferred_VERSION="2<b>\&\\\\0"|' wrapper
    grep -qxF '_deferred_VERSION="2<b>&\\0"' wrapper || fail "could not change the version"
    sed -i '1s/|1\.0$/|1<i>/' "$UPDATES/fake"
    export XDG_STATE_HOME="$PWD/a&b"
    cp -r "$HOME/.local/state" "$XDG_STATE_HOME"
    LOGS="$XDG_STATE_HOME/deferred-apps/log"
    FAKE_FAIL=1 launch
    started fake-out
    settle
    called 'Old version opened: Fake 1<i> The update to 2&lt;b&gt;&amp;\\0 is downloading' || fail "wrong text"
    called "You are still using 1&lt;i&gt;." || fail "wrong text about the failure"
    called "/a&amp;b/deferred-apps/log/fake.log" || fail "wrong path"
    launch_tty ""
    grep -qF 'The update to 2<b>&\0 is downloading' stdout || fail "a terminal has no markup"
    settle
  '';
}
