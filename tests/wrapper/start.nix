# From the click to the app: the short way, input, locks, signals and environment.
{ helpers, harness, ... }:

let
  inherit (helpers) deferredAppsLib;
  inherit (harness)
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    ;

  # The app sees the environment of the user. The shell passes a variable on if its
  # name is exported already, so the names in the wrapper must not be names that a
  # user could have exported.
  mkEnvironmentCheck =
    name: drv:
    mkRuntimeCheck name drv ''
      printf '#!%s\nenv > seen-by-app\n' "$BASH" > app
      chmod +x app
      export APP="$PWD/app"
      install_fake() {
        mkdir -p "$1/bin"
        for name in fake hello; do cp "$APP" "$1/bin/$name"; done
        echo "$1" >> "$VALID"
      }
      export -f install_fake

      # Export every word of the wrapper that could be a variable, except those
      # that have a meaning for the wrapper, for bash or for this test
      grep -oE '[A-Za-z_][A-Za-z0-9_]*' wrapper | sort -u | grep -vxE \
        '_|_deferred_.*|PATH|HOME|XDG_.*|TERM|LC_ALL|IFS|SECONDS|BASH.*|DEFERRED_APPS_OFFLINE|POSIXLY_CORRECT' > names
      for word in DATA_DIR STATE_DIR LOG_FILE ICON EXE; do echo "$word"; done >> names
      # Every bash that is called "sh" gives this variable the value "y"
      { sed 's/.*/&=of the user: &/' names; echo POSIXLY_CORRECT=y; } | sort -u > expected
      [ "$(wc -l < expected)" -gt 100 ] || fail "found too few names"
      mapfile -t variables < expected
      expect_unchanged() {
        sort "$1" > sorted
        changed=$(comm -23 expected sorted)
        [ -z "$changed" ] || fail "$1 lacks: $changed"
      }

      env "''${variables[@]}" ./wrapper 2> stderr || fail "first launch"
      expect_unchanged seen-by-app
      rm seen-by-app
      env "''${variables[@]}" ./wrapper 2> stderr || fail "second launch"
      expect_unchanged seen-by-app
      ! grep -q _deferred_ seen-by-app || fail "the app sees variables of the wrapper"
      # The same without the short way of quick.sh
      rm seen-by-app
      touch wrapper
      env "''${variables[@]}" ./wrapper 2> stderr || fail "third launch"
      expect_unchanged seen-by-app
      ! grep -q _deferred_ seen-by-app || fail "the app sees variables of the wrapper"
      # Only if the user has it
      ./wrapper 2> stderr || fail "launch without the variables"
      ! grep POSIXLY_CORRECT seen-by-app || fail "the app sees a variable of bash"
    '';

  mkStdinCheck =
    name: drv:
    mkRuntimeCheck name drv ''
      # Every command of Nix and notify-send tries to read the input
      for fake in fakes/*; do
        { head -n 1 "$fake"; echo 'cat >> stolen'; tail -n +2 "$fake"; } > tmp-fake
        cat tmp-fake > "$fake"
      done
      launch_with_input() {
        status=0
        : > "$CALLS"
        printf 'one\ntwo' | ./wrapper > stdout 2> stderr || status=$?
        [ "$status" = 0 ] || fail "wrapper exited with $status"
        [ "$(cat stdout)" = "$(printf 'read: one\ntwo')" ] || fail "the app did not get its input"
        [ ! -s stolen ] || fail "something else read the input"
      }
      # The app prints what it reads
      printf '#!%s\nprintf "read: "; cat\n' "$BASH" > app
      export APP="$PWD/app"
      install_fake() {
        mkdir -p "$1/bin"
        for name in fake hello; do
          install -m 755 "$APP" "$1/bin/$name"
        done
        echo "$1" >> "$VALID"
      }
      export -f install_fake

      launch_with_input # downloads
      [ "$(downloads)" = 1 ] || fail "should download"
      launch_with_input # is there already
      rm -rf "$XDG_RUNTIME_DIR"/* "$ROOTS"
      launch_with_input # asks Nix and adds the root again
      [ "$(downloads)" = 0 ] || fail "should not download again"
    '';

  # A launch that starts the app right away does not get as far as running.sh, where this
  # leaves a mark
  mkQuickCheck =
    name: args: script:
    mkRuntimeCheck name (packageApp args) ''
      # Usage: use_marked [<launcher>]
      use_marked() {
        [ $# = 0 ] || useWrapper "$1"
        sed -i "s|^_deferred_DOWNLOAD_ID=|: > '$PWD/slow'; &|" wrapper
        grep -q "/slow'; _def" wrapper || fail "could not change the wrapper"
        touch -d @1 wrapper
      }
      use_marked
      STAMP="$XDG_RUNTIME_DIR/deferred-apps/fake.valid"
      # Usage: quick <what this is about>
      quick() {
        rm -f slow
        launch "a b" "" c
        launched "a b  c"
        [ ! -e slow ] || fail "not quick: $1"
        [ ! -s "$CALLS" ] && [ ! -s stderr ] || fail "did more than to start the app: $1"
      }
      not_quick() {
        rm -f slow
        launch "a b" "" c
        launched "a b  c"
        [ -e slow ] || fail "too quick: $1"
      }

      not_quick "the first launch"
      ${script}
    '';
in
{
  # ===========================================================================
  # QUICK START
  # ===========================================================================

  # An app that is there starts before bash has read most of the launcher
  wrapper-quick = mkQuickCheck "wrapper-quick" { } ''
    quick "nothing to do"
    # Through links, as from a profile
    mkdir -p libexec bin
    ln -s ../wrapper libexec/deferred-fake
    ln -s ../libexec/deferred-fake bin/fake
    rm -f slow
    WAYLAND_DISPLAY=wayland-0 ./bin/fake > stdout < /dev/null
    WAYLAND_DISPLAY=wayland-0 ./libexec/deferred-fake >> stdout < /dev/null
    [ "$(grep -c "^launched: $" stdout)" = 2 ] && [ ! -e slow ] || fail "not quick: links"

    # Nix has to look again at another directory, even if it has the same time
    mv "$STORE/fake-out" "$STORE/moved"
    cp -a "$STORE/moved" "$STORE/fake-out"
    not_quick "another directory"
    called "--check-validity" || fail "did not ask Nix about another directory"
    quick "Nix knows the other directory"
    mv "$STORE/fake-out" "$STORE/moved-2"
    cp -a "$STORE/moved" "$STORE/fake-out"
    : > "$VALID"
    not_quick "another directory that is not valid"
    [ "$(downloads)" = 1 ] || fail "started an app that is not valid"
    quick "downloaded again"

    # The same directory, changed
    touch "$STORE/fake-out"
    not_quick "another time"
    called "--check-validity" || fail "did not ask Nix about another time"
    touch -d @1 "$STORE/fake-out"
    not_quick "the first time again"
    quick "asked again"
    # A launcher that is not from the store
    touch wrapper
    not_quick "the time of the launcher"
    touch -d @1 wrapper

    # Without a session, or with one from before
    rm "$STAMP"
    not_quick "no stamp"
    session="$XDG_RUNTIME_DIR"
    unset XDG_RUNTIME_DIR
    not_quick "no session"
    XDG_RUNTIME_DIR=/no/such/directory not_quick "no such session"
    export XDG_RUNTIME_DIR="$session"
    home="$HOME"
    unset HOME
    not_quick "no home"
    export HOME="$home"
    quick "a session and a home"
    chmod 000 "$STAMP"
    not_quick "a stamp that cannot be read"
    chmod 600 "$STAMP"
    quick "a stamp that can be read"
  '';

  # What the stamp says can only be right or wrong. It names nothing that is started.
  wrapper-quick-stamp = mkQuickCheck "wrapper-quick-stamp" { } ''
    cp "$STAMP" good
    inode=$(stat -c %i "$STORE/fake-out")
    [ "$(cat good)" = "$STORE/fake-out $inode 1" ] || fail "this test does not know the stamp"
    install_fake "$STORE/evil"
    sed -i 's/launched/evil/' "$STORE/evil/bin/fake"
    evil_inode=$(stat -c %i "$STORE/evil")
    for stamp in "" "$STORE/evil $evil_inode 1" "$STORE/fake-out $evil_inode 1" "$STORE/fake-out" \
      "$STORE/fake-out $inode" "$STORE/fake-out $inode 2" "$STORE/fake-out * 1" "* $inode 1" \
      "$STORE/fake-out $inode 1 " " $STORE/fake-out $inode 1" "$STORE/fake-out $inode 1"$'\n' \
      "$STORE/fake-out $inode 1"$'\n'"$STORE/evil $evil_inode 1" "$STORE/fake-out a[\$(touch pwned)] 1" \
      "\$(touch pwned)" '`touch pwned`' "-e" "[" "$STORE/fake-out ''${inode}0 1" "$STORE/fake-out ''${inode%?} 1"; do
      printf '%s\n' "$stamp" > "$STAMP"
      not_quick "stamp: $stamp"
      quick "after the stamp: $stamp"
    done
    [ ! -e pwned ] || fail "the stamp was executed"
    printf '%s' "$(cat good)" > "$STAMP"
    not_quick "a stamp that is not complete"
    rm "$STAMP"
    mkdir "$STAMP"
    not_quick "a directory"
    rmdir "$STAMP"
    ln -s /dev/zero "$STAMP"
    rm -f slow
    # The rest of the launcher would read it forever
    timeout 2 ./wrapper > stdout 2> stderr || true
    [ -e slow ] || fail "a device"
  '';

  # Something else has to be done first
  wrapper-quick-not = mkQuickCheck "wrapper-quick-not" { } ''
    # Somebody downloads the app or has just done so
    DOWNLOAD="$XDG_RUNTIME_DIR/deferred-apps/fake.download"
    echo "1 1 open" > "$DOWNLOAD"
    not_quick "a download"
    rm "$DOWNLOAD"
    quick "no download"

    # The first line of the log
    mkdir -p "$LOGS"
    log="$LOGS/fake.log"
    for result in "failed other" stopped unfinished; do
      printf 'Result: %-40s\n' "$result" > "$log"
      not_quick "the last result is: $result"
      grep -q "^Result: started " "$log" || fail "did not change the result: $result"
      quick "the last result is a start"
    done
    : > "$log"
    not_quick "an empty log"
    echo "old log" > "$log"
    not_quick "an old log"
    [ "$(cat "$log")" = "old log" ] || fail "changed an old log"
    rm "$log"
    quick "no log"

    # Roots of a launch that was killed, from when the app had gcRoot
    mkdir -p "$ROOTS/.download-fake-abcdef" "$ROOTS/.download-fake-2-abcdef"
    not_quick "temporary roots"
    [ ! -e "$ROOTS/.download-fake-abcdef" ] || fail "left the temporary roots"
    quick "temporary roots of another app"

    # The app is gone
    uninstall
    not_quick "no package"
    [ "$(downloads)" = 1 ] || fail "should download"
    quick "the package is back"
    mv "$STORE/fake-out/bin/fake" "$STORE/fake-out/bin/other"
    rm -f slow
    launch
    [ -e slow ] && [ "$status" = 1 ] || fail "started an app without its program"
    grep -q "'exe' option" stderr || fail "wrong advice"
  '';

  # The app is there, but this system cannot start it. The message is the same as
  # without the short way.
  wrapper-quick-failure = mkQuickCheck "wrapper-quick-failure" { } ''
    quick "nothing to do"
    program="$STORE/fake-out/bin/fake"
    cp "$program" program
    refused() {
      chmod +x "$program"
      for way in quick slow; do
        rm -rf "$LOGS"
        [ "$way" = quick ] || touch wrapper
        launch "a b"
        touch -d @1 wrapper
        echo "exit status $status" >> stderr
        # The line in the launcher, and the time in the log
        sed 's/line [0-9]*:/line:/' stderr > "stderr-$way"
        cat "$CALLS" > "calls-$way"
        sed 2d "$LOGS/fake.log" > "log-$way"
      done
      [ "$status" -gt 1 ] || fail "exit status $status"
      [ "$(grep -c "^./wrapper: " stderr-quick)" = 1 ] || fail "should have one message of bash"
      diff stderr-quick stderr-slow || fail "other messages"
      diff calls-quick calls-slow || fail "other notifications"
      diff log-quick log-slow || fail "another log"
      grep -q "^Result: failed $1 " log-quick || fail "wrong result"
    }
    printf '#!/no/such/interpreter\n' > "$program"
    refused missing-file
    printf '\177ELF\0\0\0\0' > "$program"
    refused not-startable

    # After the failure, another launch works and says so
    cat program > "$program"
    not_quick "the last start failed"
    quick "it works again"

    # The package goes away while the quick way fails
    printf '#!/no/such/interpreter\n' > "$program"
    sed -i "s|: > '$PWD/slow'|&; rm -rf '$STORE/fake-out'; : > '$VALID'|" wrapper
    touch -d @1 wrapper
    not_quick "the package is gone"
    [ "$(downloads)" = 1 ] || fail "should download"
  '';

  # The app gets the same from both ways
  wrapper-quick-same = mkQuickCheck "wrapper-quick-same" { } ''
    cat > "$STORE/fake-out/bin/fake" <<APP
    #!$BASH
    {
      printf '<%s>' "\$0" "\$@"
      echo
      env -0 | sort -z | tr '\0' '\n'
      pwd; umask; ulimit -a; ulimit -aH
      # Without another process: bash blocks signals while it starts one
      while IFS= read -r entry; do
        [[ \$entry != @(Sig|Shd)@(Blk|Ign|Cgt|Pnd)* && \$entry != @(NoNewPrivs|Groups)* ]] || echo "\$entry"
      done < /proc/\$\$/status
      # 255 is this script
      for fd in /proc/\$\$/fd/*; do echo "\''${fd##*/}"; done
      cat /proc/\$\$/comm; tr '\0' '\n' < /proc/\$\$/cmdline
      cat
    } > seen
    exit 7
    APP
    see() {
      rm -f slow seen
      status=0
      printf 'one\ntwo' | (
        trap "" INT USR1
        umask 027
        ulimit -n 200
        exec env "XDG_ACTIVATION_TOKEN=token" DESKTOP_STARTUP_ID=id LD_LIBRARY_PATH=/lib LD_PRELOAD= \
          "IFS=x" "lines=two"$'\n'"lines" "dotted.name=x" present=x known=x info=x stamp=x file=x fd=x line=x link=x \
          ./wrapper "a  b" "" "*" '$HOME' $'new\nline' -- -x 7< wrapper
      ) > stdout 2> stderr || status=$?
      [ "$status" = 7 ] || fail "exit status $status"
      [ ! -s stdout ] && [ ! -s stderr ] || fail "should be quiet"
      mv seen "$1"
    }
    see seen-quick
    [ ! -e slow ] || fail "not quick"
    touch wrapper
    see seen-slow
    [ -e slow ] || fail "too quick"
    diff seen-quick seen-slow || fail "the app sees a difference"
    grep -qx "present=x" seen-quick && grep -qx two seen-quick && grep -q "^SigIgn:" seen-quick || fail "this test sees nothing"
  '';

  # Variables of the user cannot make it quick, wrong, or change what is started
  wrapper-quick-environment = mkQuickCheck "wrapper-quick-environment" { } ''
    grep -oE '_deferred_[A-Za-z0-9_]+' wrapper | sort -u > names
    [ "$(wc -l < names)" -gt 50 ] || fail "found too few names"
    for value in "" 0 1 wait /evil; do
      mapfile -t variables < <(sed "s|\$|=$value|" names)
      rm -f slow
      env "''${variables[@]}" ./wrapper > stdout 2> stderr || fail "with $value"
      [ "$(cat stdout)" = "launched: " ] && [ ! -s stderr ] && [ ! -e slow ] || fail "with $value"
      # There is something to do
      cp "$STAMP" stamp
      echo other > "$STAMP"
      env "''${variables[@]}" ./wrapper > stdout 2> stderr || fail "with $value"
      [ "$(cat stdout)" = "launched: " ] && [ -e slow ] || fail "too quick with $value"
      cmp stamp "$STAMP" || fail "did not ask Nix with $value"
    done
  '';

  # Options that need more than a start, and those that do not
  wrapper-quick-root = mkQuickCheck "wrapper-quick-root" { gcRoot = true; } ''
    quick "the root is there"
    rm "$ROOTS/fake"
    not_quick "no root"
    [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "did not add the root"
    quick "a new root"
    mkdir "$STORE/fake-old"
    ln -sfn "$STORE/fake-old" "$ROOTS/fake"
    not_quick "the root of another version"
    [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "did not change the root"
    # Not a link, so it is no root
    rm "$ROOTS/fake"
    mkdir "$ROOTS/fake"
    not_quick "a directory instead of a root"
    HOME="" not_quick "no place for a root"
  '';
  wrapper-quick-options =
    let
      app = args: "${packageApp args}/libexec/deferred-fake";
    in
    mkQuickCheck "wrapper-quick-options" { } ''
      quick "no options"
      use_marked ${app { keepFor = "60d"; }}
      not_quick "keepFor, first launch"
      touch --no-dereference -d 2020-01-01 "$ROOTS/fake"
      not_quick "keepFor"
      [ "$(date -r "$ROOTS/fake" +%Y)" ] && [ "$(stat -c %Y "$ROOTS/fake")" -gt 1700000000 ] ||
        fail "did not renew the root"
      use_marked ${app { updates = "background"; }}
      not_quick "updates, first launch"
      not_quick "updates"
      [ -s "$HOME/.local/state/deferred-apps/updates/fake" ] || fail "did not remember the version"
      use_marked ${app { archiveDir = "/var/lib/deferred-apps/archive"; }}
      quick "keepCompressed"
      use_marked ${app { openAfterDownload = "ask"; }}
      quick "openAfterDownload"
      mkfifo "$XDG_RUNTIME_DIR/deferred-apps/fake.question"
      not_quick "a question of another launch"
      [ ! -e "$XDG_RUNTIME_DIR/deferred-apps/fake.question" ] || fail "did not withdraw the question"
      quick "the question is gone"
    '';

  # What the app reads from its standard input must still be there, in every way
  # to get to the app
  wrapper-stdin-package = mkStdinCheck "wrapper-stdin-package" (packageApp {
    gcRoot = true;
  });
  wrapper-stdin-pname = mkStdinCheck "wrapper-stdin-pname" (pnameApp {
    gcRoot = true;
  });

  # Two launches at once: one download, both start the app
  wrapper-parallel = mkRuntimeCheck "wrapper-parallel" (packageApp { gcRoot = true; }) ''
    export FAKE_SLEEP=2
    ./wrapper one > stdout1 2> stderr1 &
    first=$!
    ./wrapper two > stdout2 2> stderr2 &
    second=$!
    wait "$first" || fail "first launch"
    wait "$second" || fail "second launch"
    [ "$(cat stdout1 stdout2 | sort | tr '\n' ' ')" = "launched: one launched: two " ] || fail "both should start"
    [ "$(downloads)" = 1 ] || fail "should download once"
    grep -q "Waiting for another launch" stderr1 stderr2 || fail "should say why it waits"
  '';

  # Something that a dialog leaves running must not keep the app locked
  wrapper-lock-dialog =
    mkRuntimeCheck "wrapper-lock-dialog" (packageApp { confirmDownload = "ask"; })
      ''
        printf '#!%s\nsleep 20 >/dev/null 2>&1 &\n[ -e allowed ]\n' "$BASH" > fakes/zenity
        chmod +x fakes/zenity
        launch
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        touch allowed
        launch
        launched ""
        ! grep -q "Waiting for another launch" stderr || fail "the dialog holds the lock"
      '';

  # The app must not hold the lock, or a second launch would wait for its end
  wrapper-lock-released = mkRuntimeCheck "wrapper-lock-released" (packageApp { }) ''
    launch
    launched ""
    sed -i 's|^echo.*|ls -l /proc/$$/fd|' "$STORE/fake-out/bin/fake"
    launch
    ! grep -q "fake.lock" stdout || fail "the app inherited the lock"
    uninstall
    printf '%s\n' '[ -e "$STORE/fake-out/bin/fake" ] && sed -i "s|^echo.*|ls -l /proc/\$\$/fd|" "$STORE/fake-out/bin/fake"' 'true' >> fakes/nix-store
    launch
    grep -q "stdout" stdout || fail "app did not list its files"
    ! grep -q "lock\|pipe:" stdout || fail "the app inherited files of the download"
  '';

  # ===========================================================================
  # SIGNALS AND ENVIRONMENT
  # ===========================================================================

  wrapper-signal = mkRuntimeCheck "wrapper-signal" (packageApp { }) ''
    for signal in TERM HUP; do
      : > "$CALLS"
      FAKE_SLEEP=30 ./wrapper > stdout 2> stderr &
      wrapper=$!
      eventually fake_sleeps
      kill -"$signal" "$wrapper"
      status=0
      wait "$wrapper" || status=$?
      [ "$status" -gt 128 ] || fail "should end by the signal, got $status"
      [ "$(kill -l "$status")" = "$signal" ] || fail "ended by $(kill -l "$status")"
      eventually called "nix-store stopped"
      [ ! -s stdout ] || fail "app was started"
      # The lock is free again
      launch
      launched ""
      uninstall
    done
  '';

  wrapper-environment-package = mkEnvironmentCheck "wrapper-environment-package" (packageApp {
    openAfterDownload = "ask";
    gcRoot = true;
    minFreeSpaceMb = 1;
  });
  wrapper-environment-pname = mkEnvironmentCheck "wrapper-environment-pname" (pnameApp {
    gcRoot = true;
    minFreeSpaceMb = 1;
  });

  # With an exported SHELLOPTS, every bash that the app runs has the options in it
  wrapper-environment-options = mkRuntimeCheck "wrapper-environment-options" (packageApp { }) ''
    install_fake() {
      mkdir -p "$1/bin"
      printf '#!%s\necho "options: $SHELLOPTS"\n' "$BASH" > "$1/bin/fake"
      chmod +x "$1/bin/fake"
      echo "$1" >> "$VALID"
    }
    export -f install_fake
    # The first launch downloads, the second one takes the short way of quick.sh
    for launch in first second; do
      env SHELLOPTS=braceexpand ./wrapper > stdout 2> stderr || fail "$launch launch"
      grep -q "^options: .*braceexpand" stdout || fail "$launch launch: lost the option of the user"
      ! grep -E "errexit|nounset|pipefail" stdout || fail "$launch launch: the app sees options of the wrapper"
    done
  '';

  wrapper-environment-update = mkUpdateCheck "wrapper-environment-update" { } ''
    printf '#!%s\nenv > seen-by-app\n' "$BASH" > "$OLD/bin/fake"
    grep -oE '[A-Za-z_][A-Za-z0-9_]*' wrapper | sort -u | grep -vxE \
      '_|_deferred_.*|PATH|HOME|XDG_.*|TERM|LC_ALL|IFS|SECONDS|BASH.*|DEFERRED_APPS_OFFLINE|POSIXLY_CORRECT' |
      sed 's/.*/&=of the user: &/' > expected
    mapfile -t variables < expected
    env "''${variables[@]}" ./wrapper 2> stderr || fail "launch"
    settle
    changed=$(sort seen-by-app | comm -23 <(sort expected) -)
    [ -z "$changed" ] || fail "the app lacks: $changed"
    ! grep -q _deferred_ seen-by-app || fail "the app sees variables of the wrapper"
  '';

  wrapper-no-home = mkRuntimeCheck "wrapper-no-home" (packageApp { gcRoot = true; }) ''
    unset HOME XDG_RUNTIME_DIR
    launch "a b"
    launched "a b"
    grep -q "No GC root" stderr || fail "should say that there is no GC root"
  '';

  wrapper-no-home-pname = mkRuntimeCheck "wrapper-no-home-pname" (pnameApp { }) ''
    unset HOME XDG_RUNTIME_DIR
    launch "a b"
    launched "a b"
  '';

  # Like `nix shell`: the app finds the programs of packages that its package propagates
  wrapper-propagated-pname = mkRuntimeCheck "wrapper-propagated-pname" (pnameApp { }) ''
    launch
    launched ""
    # They propagate each other
    mkdir -p "$STORE"/{hello,first,second}/nix-support "$STORE"/{first,second}/bin
    echo "$STORE/first" > "$STORE/hello/nix-support/propagated-user-env-packages"
    echo "$STORE/second $STORE/hello" > "$STORE/first/nix-support/propagated-user-env-packages"
    for name in first second; do
      printf '#!%s\necho "helper of the %s"\n' "$BASH" "$name" > "$STORE/$name/bin/$name-helper"
      chmod +x "$STORE/$name/bin/$name-helper"
    done
    printf '#!%s\nfirst-helper; second-helper\n' "$BASH" | tee "$STORE"/hello{,-man}/bin/hello > /dev/null
    launch
    [ "$status" = 0 ] || fail "wrapper exited with $status"
    [ "$(cat stdout)" = $'helper of the first\nhelper of the second' ] || fail "the app does not find the programs"
  '';

  # Nix only sees NIXPKGS_ALLOW_UNFREE with --impure. The lookup and the download need both.
  wrapper-unfree-pname =
    mkRuntimeCheck "wrapper-unfree-pname"
      (deferredAppsLib.mkDeferredApp {
        pname = "unrar";
        exe = "hello";
        allowUnfree = true;
      })
      ''
        launch
        launched ""
        [ "$(count "nix build ")" = 2 ] || fail "should look the app up and download it"
        [ "$(count "nix build --impure ")" = 2 ] || fail "should be impure"
        [ "$(count "unfree apps are allowed")" = 2 ] || fail "should allow unfree apps"
      '';
}
