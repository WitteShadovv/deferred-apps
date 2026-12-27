# Compressed copies. ../keep-compressed.nix tests the service that makes them.
{ harness, ... }:

let
  inherit (harness)
    packageApp
    mkRuntimeCheck
    mkUpdateCheck
    mkClickCheck
    mkShellcheck
    ;
in
{
  wrapper-shellcheck-archive = mkShellcheck "wrapper-shellcheck-archive" (packageApp {
    archiveDir = "/archives";
    updates = "background";
  });

  # Unpacking is no download: no question, also in offline mode, and nobody says so
  wrapper-archive =
    mkRuntimeCheck "wrapper-archive"
      (packageApp {
        archiveDir = "/@store@/../archives";
        confirmDownload = "ask";
        gcRoot = true;
      })
      ''
        COPY="--option substituters file://$STORE/../archives"
        mkdir -p archives/ready
        launch
        [ "$status" = 1 ] && ! called "--option" || fail "there is no copy yet"

        # Of another version
        touch archives/ready/other
        launch
        [ "$status" = 1 ] && ! called "--option" || fail "there is no copy of this version"

        touch archives/ready/fake-out
        export DEFERRED_APPS_OFFLINE=1
        launch "a b"
        launched "a b"
        [ "$(downloads)" = 1 ] || fail "should ask Nix once"
        called "nix-store --realise $STORE/fake-out --add-root $ROOTS/fake --indirect $COPY" || fail "should use only the copy"
        [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "no GC root"
        called "Unpacking the copy on this computer..." || fail "should say what happens"
        ! grep -i download "$CALLS" stderr "$LOGS/fake.log" || fail "nothing is downloaded"
        grep -qF "Unpacking fake: 1.5 GiB" "$LOGS/fake.log" || fail "the log lacks the size"

        launch
        launched ""
        [ "$(downloads)" = 0 ] || fail "it is unpacked already"

        # After a garbage collection
        uninstall
        launch
        launched ""
      '';

  wrapper-archive-unusable =
    mkRuntimeCheck "wrapper-archive-unusable" (packageApp { archiveDir = "/@store@/../archives"; })
      ''
        mkdir -p archives/ready
        touch archives/ready/fake-out
        mkfifo archives-check
        exec 7<>archives-check
        export FAKE_BAD_COPY=1
        launch
        launched ""
        [ "$(downloads)" = 2 ] || fail "should download after that"
        grep -qF "The compressed copy of fake could not be used, so it has to be downloaded" "$LOGS/fake.log" || fail "should say why"
        called "Downloading application (first run only)... | Download size: 8.1 MiB" || fail "a download should look like one"
        # The service is asked to look for damage
        read -r -t 0 -u 7 || fail "should ask for a check"
        # It does not wait for a service that does not read
        dd if=/dev/zero of=archives-check bs=4096 oflag=nonblock conv=notrunc status=none 2>/dev/null || true
        uninstall
        SECONDS=0
        launch
        launched ""
        [ "$SECONDS" -lt 8 ] || fail "waits for the service"
      '';

  # A second click while a large app is unpacked, and Stop
  wrapper-archive-click =
    mkClickCheck "wrapper-archive-click" { archiveDir = "/@store@/../archives"; }
      ''
        mkdir -p archives/ready
        touch archives/ready/fake-out
        start_server
        start_first
        click_again
        answered
        stop_button
        grep "actions=stop" "$NOTIFICATIONS" | grep -qF "Still unpacking: Fake | 42% done. It opens by itself when it is ready." ||
          fail "wrong answer"
        go
        end_first
        [ "$first_status" = 0 ] && [ "$(cat stdout-first)" = "launched: " ] || fail "first click: $first_status"
        [ "$(downloads)" = 1 ] || fail "should unpack once"
        nothing_running

        # Stopped: it is not downloaded instead
        uninstall
        : > "$CALLS"
        : > "$NOTIFICATIONS"
        start_first
        click_again
        answered
        stop_button
        user Click "$id" stop
        end_first
        [ "$first_status" != 0 ] && [ ! -s stdout-first ] || fail "should stop"
        [ "$(downloads)" = 1 ] || fail "downloaded after the stop"
        nothing_running

        # The launch that unpacked it does not wait for itself
        rm -f go
        go
        SECONDS=0
        click_again
        launched ""
        [ "$SECONDS" -lt 8 ] || fail "waited for its own lock"
      '';

  # Unpacking needs space, too
  wrapper-archive-free-space =
    mkRuntimeCheck "wrapper-archive-free-space"
      (packageApp {
        archiveDir = "/@store@/../archives";
        minFreeSpaceMb = 999999999;
      })
      ''
        mkdir -p archives/ready
        touch archives/ready/fake-out
        launch
        [ "$status" = 1 ] && [ "$(downloads)" = 0 ] || fail "should not unpack"
        called "Fake was not unpacked: not enough free disk space." || fail "should say why"
        called "--dry-run --option substituters" || fail "should ask the copy for the size"
      '';

  # The copy is as fast as the old version, so there is no reason to start that one
  wrapper-archive-update =
    mkUpdateCheck "wrapper-archive-update" { archiveDir = "/@store@/../archives"; }
      ''
        mkdir -p archives/ready
        touch archives/ready/fake-new
        launch
        started fake-new
        ! called "Old version" || fail "the old version should not start"

        # Without a copy, everything is as before
        use_newer
        launch
        started fake-new
        called "Old version opened" || fail "the user should know"
      '';
}
