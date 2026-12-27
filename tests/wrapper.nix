# Wrapper runtime tests
#
# These tests run the generated wrapper scripts against fake `nix`, `nix-store`
# and `notify-send` commands, so they need neither a network nor a Nix daemon.
#
# The fakes append their arguments to $CALLS. What they do is controlled by
# environment variables:
#   FAKE_FAIL=1       every download fails with $FAKE_ERROR
#   FAKE_REFUSED=1    the Nix daemon refuses every connection
#   FAKE_UNCACHED=1   output paths are in no cache, only derivations work
#   FAKE_WARNING=...  Nix warns about something before it fails
#   FAKE_DRV_ERROR=...  derivations fail with this error
#   FAKE_BAD_COPY=1   the compressed copy cannot be used, see keepCompressed
#   FAKE_SLEEP=n      a download takes n seconds
#   FAKE_NO_EVAL=1    `nix build` only works with --offline
#   FAKE_LOG=file     what a download reports
#
# A path is valid if it is listed in $VALID, whether it exists or not.
#
# Package-mode wrappers are generated for a mock package whose store paths start
# with /@store@. `useWrapper` rewrites that prefix to a writable directory, so a
# test decides whether the package is "in the store".
#
{
  pkgs,
  lib,
  helpers,
}:

let
  inherit (helpers) deferredAppsLib mkBuildCheck mkCheck;

  cli = lib.getExe (pkgs.callPackage ../cli { });

  mockPackage = {
    type = "derivation";
    pname = "fake";
    name = "fake-1.0";
    outPath = "/@store@/fake-out";
    drvPath = "/@store@/fake.drv";
    meta.mainProgram = "fake";
  };

  # The executable of this package is not in its default output
  mockMultiOutput = mockPackage // {
    outputs = [
      "out"
      "bin"
    ];
    out = mockPackage;
    bin = mockPackage // {
      outPath = "/@store@/fake-bin";
    };
  };

  packageApp = args: deferredAppsLib.mkDeferredApp ({ package = mockPackage; } // args);
  pnameApp = args: deferredAppsLib.mkDeferredApp ({ pname = "hello"; } // args);

  # Icon theme with one PNG-only and one SVG icon, a toolbar symbol, and an app
  # icon in the other common directory order
  fakeIconTheme = pkgs.runCommand "fake-icon-theme" { } ''
    apps="$out/share/icons/Fake/64x64/apps"
    mkdir -p "$apps"
    printf '\211PNG' > "$apps/only-png.png"
    printf '<svg/>' > "$apps/only-svg.svg"
    # In two sizes and two formats
    mkdir -p "$out/share/icons/Fake/16x16/apps"
    printf 'large' > "$apps/several.svg"
    printf 'png' > "$apps/several.png"
    printf 'small' > "$out/share/icons/Fake/16x16/apps/several.svg"
    mkdir -p "$out/share/icons/Fake/64x64/actions" "$out/share/icons/Fake/apps/64"
    printf '<svg/>' > "$out/share/icons/Fake/64x64/actions/only-action.svg"
    printf '<svg/>' > "$out/share/icons/Fake/apps/64/other-order.svg"
  '';
  fakeIconLib = import ../package.nix {
    inherit pkgs lib;
    iconThemePackage = fakeIconTheme;
    iconThemeName = "Fake";
  };

  harness = ''
    fail() {
      echo "FAIL: $1"
      for log in "$CALLS" stdout stderr; do
        echo "--- $log"
        cat "$log" 2>/dev/null || true
      done
      exit 1
    }
    called() { grep -qF -- "$1" "$CALLS"; }
    eventually() {
      for ((try = 0; try < 600; try++)); do
        "$@" && return
        sleep 0.05
      done
      cat server-errors "$NOTIFICATIONS" 2>/dev/null || true
      fail "waited too long for: $*"
    }
    count() { grep -cF -- "$1" "$CALLS" || true; }
    # With FAKE_SLEEP=30: the download runs and handles signals
    fake_sleeps() { grep -qzx 30 /proc/[0-9]*/cmdline 2>/dev/null; }

    export HOME="$PWD/home" CALLS="$PWD/calls" STORE="$PWD/store" VALID="$PWD/valid"
    export XDG_RUNTIME_DIR="$PWD/session"
    unset XDG_DATA_HOME XDG_STATE_HOME
    ROOTS="$HOME/.local/share/deferred-apps/gcroots"
    LOGS="$HOME/.local/state/deferred-apps/log"
    mkdir -p "$HOME" "$STORE" "$XDG_RUNTIME_DIR" fakes
    touch "$CALLS" "$VALID"

    # Put a package into the fake store
    install_fake() {
      mkdir -p "$1/bin"
      for name in fake hello; do
        printf '#!%s\necho "launched: $*"\n' "$BASH" > "$1/bin/$name"
        chmod +x "$1/bin/$name"
      done
      echo "$1" >> "$VALID"
      touch -d @1 "$1"
    }
    export -f install_fake

    cat > fakes/notify-send <<'FAKE'
    # One line for each call, also if the text has several
    line="$*"
    echo "notify-send ''${line//$'\n'/ | }" >> "$CALLS"
    echo "fake notify-send noise" >&2
    case "$*" in *--print-id*) echo 7 ;; esac
    FAKE

    cat > fakes/nix-store <<'FAKE'
    echo "nix-store $*" >> "$CALLS"
    if [ "''${FAKE_REFUSED:-}" = 1 ]; then
      echo "error: cannot connect to socket at '/nix/var/nix/daemon-socket/socket': Permission denied" >&2
      exit 1
    fi
    root="" action=realise json=""
    paths=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --add-root) root="$2"; shift ;;
        --check-validity) action=check ;;
        --dry-run) action=size ;;
        --log-format) json=1; shift ;;
        --option) [ "''${FAKE_BAD_COPY:-}" != 1 ] || FAKE_FAIL=1; shift 2 ;;
        --*|-r) ;;
        *) paths+=("$1") ;;
      esac
      shift
    done
    if [ "$action" = check ]; then
      for path in "''${paths[@]}"; do
        grep -qxF "$path" "$VALID" || { echo "error: path '$path' is not valid" >&2; exit 1; }
      done
      exit 0
    fi

    log() {
      if [ -n "$json" ]; then
        echo "@nix {\"action\":\"msg\",\"level\":$1,\"msg\":\"$2\"}" >&2
      else
        echo "$2" >&2
      fi
    }
    missing=()
    for path in "''${paths[@]}"; do
      case "$path" in *$'\n'*) log 0 "error: bad path"; exit 1 ;; esac
      grep -qxF "$path" "$VALID" || missing+=("$path")
    done
    if [ "''${#missing[@]}" -gt 0 ]; then
      if [ "''${FAKE_UNCACHED:-}" = 1 ] && [[ $path != *.drv* ]]; then
        log 3 "don't know how to build these paths:"
        [ "$action" = realise ] || exit 0
        [ -z "''${FAKE_WARNING:-}" ] || log 1 "$FAKE_WARNING"
        log 0 "''${FAKE_MISS:-error: path '$path' is required, but there is no substituter that can build it}"
        exit 1
      fi
      log 3 "these 2 paths will be fetched (8.1 MiB download, ''${FAKE_UNPACKED:-1.5 GiB} unpacked):"
    fi
    [ "$action" = realise ] || exit 0
    if [ -n "''${FAKE_DRV_ERROR:-}" ] && [[ $path == *.drv* ]]; then
      log 0 "$FAKE_DRV_ERROR"
      exit 1
    fi
    if [ "''${FAKE_FAIL:-}" = 1 ]; then
      log 0 "''${FAKE_ERROR:-error: fake download failure}"
      exit 1
    fi
    trap 'echo "nix-store stopped" >> "$CALLS"; exit 1' TERM
    if [ "''${#missing[@]}" -gt 0 ] && [ -n "''${FAKE_SLEEP:-}" ]; then
      sleep "$FAKE_SLEEP" >/dev/null 2>&1 & wait $!
    fi
    if [ "''${#missing[@]}" -gt 0 ] && [ -n "$json" ] && [ -n "''${FAKE_LOG:-}" ]; then
      # "pause <seconds>" stands for silence, "until <file>" waits for the test. "fail"
      # ends the download.
      while IFS= read -r line; do
        case "$line" in
          "pause "*) sleep "''${line#pause }" >/dev/null 2>&1 & wait $! ;;
          fail) log 0 "error: fake download failure"; exit 1 ;;
          "until "*) until [ -e "''${line#until }" ]; do sleep 0.05 >/dev/null 2>&1 & wait $!; done ;;
          *) printf '%s\n' "$line" >&2 ;;
        esac
      done < "$FAKE_LOG"
    fi

    link() { if [ -n "$root" ]; then ln -sfn "$1" "$root$2"; fi; }
    n=1
    for path in "''${paths[@]}"; do
      case "$path" in
        *.drv) install_fake "$STORE/fake-out"; touch -d @1 "$STORE/fake-out"; link "$STORE/fake-out" "" ;;
        *)
          grep -qxF "$path" "$VALID" || { install_fake "$path"; touch -d @1 "$path"; }
          if [ "$n" = 1 ]; then link "$path" ""; else link "$path" "-$n"; fi
          n=$((n + 1))
          ;;
      esac
      echo "$path"
    done
    FAKE

    cat > fakes/nix <<'FAKE'
    echo "nix $*" >> "$CALLS"
    [ -z "''${NIXPKGS_ALLOW_UNFREE:-}" ] || echo "unfree apps are allowed" >> "$CALLS"
    if [ "''${FAKE_NO_EVAL:-}" = 1 ] && [[ $* != *--offline* ]]; then
      echo "error: unable to download 'x': Could not resolve hostname (6)" >&2
      exit 1
    fi
    [ "$1" = build ] || exit 1
    say() {
      echo "@nix {\"action\":\"msg\",\"level\":$1,\"msg\":\"$2\"}" >&2
    }
    [ -z "''${FAKE_WARNING:-}" ] || say 1 "$FAKE_WARNING"
    installed=$(grep -cxF -e "$STORE/hello" -e "$STORE/hello-man" "$VALID" || true)
    if [ "$installed" != 2 ]; then
      if [ "''${FAKE_UNCACHED:-}" = 1 ]; then
        say 3 "this derivation will be built:"
      elif [[ $* != *--offline* ]]; then
        say 3 "these 2 paths will be fetched (8.1 MiB download, 1.5 GiB unpacked):"
      fi
    fi
    if [[ $* != *--dry-run* ]]; then
      if [ "''${FAKE_FAIL:-}" = 1 ]; then
        say 0 "''${FAKE_ERROR:-error: fake download failure}"
        exit 1
      fi
      install_fake "$STORE/hello"
      install_fake "$STORE/hello-man"
      if [[ $* =~ --out-link\ ([^ ]+) ]]; then
        ln -sfn "$STORE/hello" "''${BASH_REMATCH[1]}"
        ln -sfn "$STORE/hello-man" "''${BASH_REMATCH[1]}-man"
      fi
    fi
    echo '[{"drvPath":"'"$STORE"'/hello.drv","outputs":{"man":"'"$STORE"'/hello-man","out":"'"$STORE"'/hello"}}]'
    FAKE

    for fake in fakes/*; do
      { echo "#!$BASH"; cat "$fake"; } > tmp-fake
      cat tmp-fake > "$fake"
      chmod +x "$fake"
    done
    export PATH="$PWD/fakes:$PATH:${pkgs.util-linux}/bin"

    # Copy the wrapper and point it at the fake store. Like everything in the Nix store,
    # wrapper and packages are from second 1.
    useWrapper() {
      sed "s|/@store@|$STORE|g; s|/.flatpak-info|$PWD/flatpak-info|g; s|/sys/fs/selinux/enforce|$PWD/enforce|g" \
        "$1" > wrapper
      chmod +x wrapper
      touch -d @1 wrapper
    }

    # Change after how many seconds a download is long
    long_after() {
      sed -i "s/^_deferred_LONG_DOWNLOAD=[0-9]* /_deferred_LONG_DOWNLOAD=$1 /" wrapper
      grep -q "^_deferred_LONG_DOWNLOAD=$1 " wrapper || fail "could not change the time"
      touch -d @1 wrapper
    }

    # Run the wrapper; the exit status ends up in $status
    launch() {
      status=0
      : > "$CALLS"
      ./wrapper "$@" > stdout 2> stderr || status=$?
    }
    # The same in a terminal. $1 is what the user types
    launch_tty() {
      status=0
      : > "$CALLS"
      printf '%s' "$1" | TERM=xterm script -qec ./wrapper /dev/null > stdout 2> stderr || status=$?
    }
    # Forget the package
    uninstall() {
      rm -rf "$STORE"/* && : > "$VALID"
    }
    # In a terminal that nobody looks at, as under a desktop that was started from a
    # text console: it is not the controlling terminal. With TERMINAL_INPUT=1, it is the
    # standard input, too
    launch_hidden_tty() {
      status=0
      : > "$CALLS"
      ${lib.getExe pkgs.python3} ${./hidden-terminal.py} ./wrapper "$@" > stdout 2> stderr || status=$?
    }
    # Notifications that are new, not updates of one that is on the screen
    count_new() { grep -F notify-send "$CALLS" | grep -vcF -- --replace-id || true; }
    downloads() { grep -E -- '^nix build|^nix-store --realise' "$CALLS" | grep -vcF -- --dry-run || true; }
    launched() {
      [ "$status" = 0 ] || fail "wrapper exited with $status"
      [ "$(cat stdout)" = "launched: $1" ] || fail "stdout should only be the app's output"
    }
  '';

  # updates = "background": version 1.0 of the app has run, and version 2.0 is wanted
  mkUpdateCheck =
    name: args: script:
    let
      app = package: packageApp ({ updates = "background"; } // args // { inherit package; });
      build = mockPackage // {
        outPath = "/@store@/fake-build";
      };
      new = mockPackage // {
        name = "fake-2.0";
        outPath = "/@store@/fake-new";
      };
      newer = mockPackage // {
        name = "fake-3.0";
        outPath = "/@store@/fake-newer";
      };
    in
    mkRuntimeCheck name (app mockPackage) ''
      UPDATES="$HOME/.local/state/deferred-apps/updates"
      OLD="$STORE/fake-out" NEW="$STORE/fake-new"
      # The app says which version it is
      install_fake() {
        mkdir -p "$1/bin"
        printf '#!%s\necho "launched: %s $*"\n' "$BASH" "''${1##*/}" > "$1/bin/fake"
        chmod +x "$1/bin/fake"
        echo "$1" >> "$VALID"
      }
      export -f install_fake
      # Wait for a download behind the app
      settle() { flock "$XDG_RUNTIME_DIR/deferred-apps/fake.lock" true; }
      started() { launched "$1 "; }
      # Collect the garbage: the package is gone and not valid any more
      forget() {
        mv "$STORE/$1" "$PWD/collected-$((collected += 1))"
        grep -vxF "$STORE/$1" "$VALID" > valid-left || true
        cat valid-left > "$VALID"
      }
      collected=0
      # The next downloads wait for `go`. After two minutes they go on by themselves, so a
      # launch that waits for one ends, too, and the update is there too early.
      hold() {
        rm -f go
        echo "until $PWD/go" > log
        export FAKE_LOG="$PWD/log"
        (sleep 120; touch go) > /dev/null 2>&1 &
        deadline=$!
      }
      go() {
        ! grep -qxF "$NEW" "$VALID" || fail "$1"
        kill "$deadline"
        touch go
      }
      use_old() { useWrapper ${app mockPackage}/libexec/deferred-fake; }
      use_build() { useWrapper ${app build}/libexec/deferred-fake; }
      use_new() { useWrapper ${app new}/libexec/deferred-fake; }
      use_newer() { useWrapper ${app newer}/libexec/deferred-fake; }

      launch
      started fake-out
      use_new
      ${script}
    '';

  # openAfterDownload = "ask", with the real notify-send and a stand-in for the
  # notification server on a D-Bus of its own. Each download takes more than a second.
  mkQuestionCheck =
    name: args: script:
    mkRuntimeCheck name (packageApp ({ openAfterDownload = "ask"; } // args)) ''
      ${lib.optionalString ((args.openAfterDownload or "ask") == "ask") "long_after 0"}
      rm fakes/notify-send
      export PATH="$PATH:${pkgs.libnotify}/bin:${pkgs.dbus}/bin" NOTIFICATIONS="$PWD/notifications"
      PIPE="$XDG_RUNTIME_DIR/deferred-apps/fake.question"
      LOCK="$XDG_RUNTIME_DIR/deferred-apps/fake.lock"
      export FAKE_SLEEP=1.2
      # Usage: start_server [<variable>=<value>...]
      start_server() {
        : > "$NOTIFICATIONS"
        DBUS_SESSION_BUS_ADDRESS=$(dbus-daemon --config-file=${pkgs.dbus}/share/dbus-1/session.conf \
          --fork --print-address)
        export DBUS_SESSION_BUS_ADDRESS
        env "$@" ${notificationServer} ${./notification-server.py} 2> server-errors &
        server=$!
        eventually grep -qx ready "$NOTIFICATIONS"
      }
      # Usage: user Click|Dismiss <id> [<action>]
      user() {
        dbus-send --session --print-reply --dest=org.freedesktop.Notifications \
          /org/freedesktop/Notifications "org.freedesktop.Notifications.$1" \
          "uint32:$2" ''${3:+string:"$3"} > /dev/null
      }
      # Start in the background, as from the desktop
      click() {
        : > stdout
        ./wrapper "$@" > stdout 2> stderr < /dev/null &
        launcher=$!
      }
      # Result: the ID of the question in $id
      question() {
        eventually grep -q "actions=default" "$NOTIFICATIONS"
        id=$(sed -n 's/^notify \([0-9]*\) .*actions=default.*/\1/p' "$NOTIFICATIONS" | tail -n 1)
      }
      questions() { grep -c "actions=default" "$NOTIFICATIONS" || true; }
      # No question is left on the screen. notify-send can close one twice: after
      # the click, and when the launcher stops it.
      all_closed() {
        local shown
        for shown in $(sed -n 's/^notify \([0-9]*\) .*actions=default.*/\1/p' "$NOTIFICATIONS"); do
          grep -qx "close $shown" "$NOTIFICATIONS" || return 1
        done
      }
      ended() { status=0; wait "$launcher" || status=$?; }
      nothing_left() {
        [ ! -e "$PIPE" ] || fail "left the pipe behind"
        eventually no_notify_send
      }
      no_notify_send() { ! grep -qz notify-send /proc/[0-9]*/cmdline 2>/dev/null; }

      ${script}
    '';

  # A click on the entry in the menu while the app is downloading. The download has
  # reached 42% and goes on when the test calls `go`.
  clickHarness = ''
    unset FAKE_SLEEP
    export WAYLAND_DISPLAY=wayland-0
    mkdir -p libexec
    ln -sfn ../wrapper libexec/deferred-fake
    DOWNLOAD="$XDG_RUNTIME_DIR/deferred-apps/fake.download"
    {
      echo '@nix {"action":"result","fields":[100,1000],"id":1,"type":106}'
      echo '@nix {"action":"start","id":21,"level":3,"parent":1,"text":"copying path","type":100}'
      echo '@nix {"action":"result","fields":[420,1000,0,0],"id":21,"type":105}'
      echo "until $PWD/go"
    } > log
    export FAKE_LOG="$PWD/log"
    go() { touch go; }
    # The first click. Its process ID is in $first
    start_first() {
      rm -f go
      ./libexec/deferred-fake "$@" > stdout-first 2> stderr-first < /dev/null &
      first=$!
      eventually grep -qsx 42 "$DOWNLOAD"
    }
    downloaded_twice() { [ "$(downloads)" = 2 ]; }
    gone() { ! kill -0 "$1" 2>/dev/null; }
    end_first() { eventually gone "$first"; first_status=0; wait "$first" || first_status=$?; }
    # Another click, which has to end by itself
    click_again() {
      status=0
      timeout 90 ./libexec/deferred-fake "$@" > stdout 2> stderr < /dev/null || status=$?
    }
    answered() {
      [ "$status" = 0 ] && [ ! -s stdout ] || fail "exit status $status, or started the app"
      kill -0 "$first" || fail "this should test a download that is still running"
    }
    # Does this launch wait for the lock?
    waits() {
      grep -qzx -- "--wait" $(sed "s|[0-9]\+|/proc/&/cmdline|g" "/proc/$1/task/$1/children") 2>/dev/null
    }
    # A launch that waits for the download
    start_waiting() {
      # The message of an earlier one may still be there
      : > stderr-waiting
      # Without a lock of the test itself
      "$@" > stdout-waiting 2> stderr-waiting < /dev/null 8>&- &
      waiting=$!
      eventually grep -qs "Waiting for another launch" stderr-waiting
    }
    nothing_running() {
      [ ! -e "$DOWNLOAD" ] || fail "left the state behind"
      eventually no_notify_send
    }
    no_notify_send() { ! grep -qz notify-send /proc/[0-9]*/cmdline 2>/dev/null; }
  '';
  mkClickCheck =
    name: args: script:
    mkQuestionCheck name ({ openAfterDownload = "always"; } // args) ''
      ${clickHarness}
      stop_button() {
        eventually grep -q "actions=stop" "$NOTIFICATIONS"
        id=$(sed -n 's/^notify \([0-9]*\) .*actions=stop.*/\1/p' "$NOTIFICATIONS" | tail -n 1)
      }
      answers() { grep -c "actions=stop" "$NOTIFICATIONS" || true; }
      ${script}
    '';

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

  slowFsync = pkgs.runCommandCC "slow-fsync.so" { } ''
    echo '#include <unistd.h>
    int fsync(int fd) { usleep(700000); return 0; }' > slow.c
    $CC -shared -fPIC -o "$out" slow.c
  '';

  # For bash, the clock is an hour behind once the file $CLOCK_BACK exists
  clockBack = pkgs.runCommandCC "clock-back.so" { } ''
    echo '#include <stdlib.h>
    #include <sys/time.h>
    #include <time.h>
    #include <unistd.h>
    int gettimeofday(struct timeval *restrict now, void *restrict zone) {
      struct timespec time;
      clock_gettime(CLOCK_REALTIME, &time);
      now->tv_sec = time.tv_sec - (access(getenv("CLOCK_BACK"), F_OK) == 0 ? 3600 : 0);
      now->tv_usec = time.tv_nsec / 1000;
      return 0;
    }' > clock.c
    $CC -shared -fPIC -o "$out" clock.c
  '';

  notificationServer = lib.getExe (pkgs.python3.withPackages (python: [ python.dbus-next ]));

  mkRuntimeCheck =
    name: drv: script:
    mkBuildCheck name drv ''
      ${harness}
      useWrapper "$drvPath"/libexec/deferred-*
      ${script}
    '';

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

  # Checks that hold for both modes
  mkShebangCheck =
    name: drv:
    mkRuntimeCheck name drv ''
      # The kernel only runs a script whose very first bytes are "#!"
      [ "$(head -c 2 wrapper)" = "#!" ] || fail "script does not start with a shebang"
      interpreter=$(head -n 1 wrapper | cut -c3-)
      case "$interpreter" in
        *env*) fail "shebang depends on env: $interpreter" ;;
      esac

      # Works when started by a plain POSIX shell or by bash called "sh"
      launch "a b" c
      launched "a b c"
      (exec -a sh "$BASH" ./wrapper "a b" c) > stdout 2> stderr || fail "bash as sh"
      launched "a b c"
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

  mkShellcheck =
    name: drv:
    pkgs.runCommand "check-${name}" { nativeBuildInputs = [ pkgs.shellcheck-minimal ]; } ''
      shellcheck ${drv}/libexec/deferred-*
      touch $out
    '';
in
{
  # ===========================================================================
  # SCRIPT STRUCTURE
  # ===========================================================================

  # Launchers have the same code as ../wrappers, only without the comments
  wrapper-comments =
    let
      read = import ../lib/read-script.nix { inherit lib; };
      short = name: pkgs.writeText name (read (../wrappers + "/${name}"));
    in
    pkgs.runCommand "check-wrapper-comments" { } ''
      ${lib.concatMapStrings
        (name: ''
          "$BASH" --pretty-print ${../wrappers + "/${name}"} > full
          "$BASH" --pretty-print ${short name} > short
          [ -s full ] && diff -B full short || { echo "FAIL: ${name} has other code"; exit 1; }
          if grep -v "# shellcheck " ${short name} | grep "^[[:space:]]*#"; then
            echo "FAIL: ${name} has comments"; exit 1
          fi
        '')
        [
          "prelude.sh"
          "directories.sh"
          "quick.sh"
          "running.sh"
          "common.sh"
          "open.sh"
          "archive.sh"
          "update.sh"
          "package.sh"
          "pname.sh"
          "flatnix.sh"
          "ask-sandbox.sh"
        ]
      }
      touch $out
    '';

  wrapper-shebang-package = mkShebangCheck "wrapper-shebang-package" (packageApp { });
  wrapper-shebang-pname = mkShebangCheck "wrapper-shebang-pname" (pnameApp { });

  # Lint the scripts exactly as they are installed
  wrapper-shellcheck-package = mkShellcheck "wrapper-shellcheck-package" (packageApp { });
  wrapper-shellcheck-pname = mkShellcheck "wrapper-shellcheck-pname" (pnameApp { });

  # Option values are data: the shell must not expand them
  wrapper-values-are-literal =
    mkRuntimeCheck "wrapper-values-are-literal"
      (packageApp {
        icon = "/icons/$(touch pwned-icon).png";
        desktopName = ''"Fake" costs $5 `touch pwned` \ $(touch pwned)'';
      })
      ''
        launch
        launched ""
        called 'Starting "Fake" costs $5 `touch pwned` \ $(touch pwned)...' || fail "name was changed"
        called '/icons/$(touch pwned-icon).png' || fail "icon was changed"
        [ ! -e pwned ] && [ ! -e pwned-icon ] || fail "option value was executed"
      '';

  # ===========================================================================
  # NOTIFICATIONS
  # ===========================================================================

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

  # ===========================================================================
  # FAILURES
  # ===========================================================================

  wrapper-failure-package = mkRuntimeCheck "wrapper-failure-package" (packageApp { }) ''
    FAKE_FAIL=1 launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    grep -q "fake download failure" stderr || fail "error of nix-store is hidden"
    [ ! -s stdout ] || fail "stdout should stay clean"
    [ "$(count_new)" = 1 ] || fail "the failure should replace the start notification"
    ! grep -q "notify-send noise" stderr || fail "notify-send should be silent"
    called "Failed to start Fake" || fail "no failure notification"
  '';

  wrapper-failure-pname = mkRuntimeCheck "wrapper-failure-pname" (pnameApp { }) ''
    FAKE_FAIL=1 launch
    [ "$status" = 1 ] || fail "should exit with 1, got $status"
    grep -q "fake download failure" stderr || fail "error of nix build is hidden"
    [ ! -s stdout ] || fail "stdout should stay clean"
    called "Failed to start Hello" || fail "no failure notification"
  '';

  # The package has no executable with the configured name
  wrapper-failure-missing-exe =
    mkRuntimeCheck "wrapper-failure-missing-exe" (packageApp { exe = "other"; })
      ''
        launch
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        grep -q "bin/other" stderr || fail "message should name the executable"
        called "Failed to start Fake" || fail "no failure notification"
      '';

  # ===========================================================================
  # GC ROOTS
  # ===========================================================================

  wrapper-gcroot-package = mkRuntimeCheck "wrapper-gcroot-package" (packageApp { gcRoot = true; }) ''
    # Dangling root: the package is gone and must be reported as a download
    mkdir -p "$ROOTS"
    ln -s "$STORE/fake-out" "$ROOTS/fake"
    launch
    launched ""
    [ "$(count_new)" = 1 ] || fail "dangling root counted as available"
    called "--add-root" || fail "root should be registered again after a download"

    launch
    launched ""
    ! called "nix-store" || fail "nothing to do when root and package are present"

    # A new session: Nix may have forgotten the link
    rm -r "$XDG_RUNTIME_DIR"/*
    launch
    launched ""
    called "--add-root $ROOTS/fake" || fail "trusted a link that Nix may not know"

    # Root of an older version: the present package needs its own root
    mkdir "$STORE/fake-old"
    ln -sfn "$STORE/fake-old" "$ROOTS/fake"
    launch
    launched ""
    [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "root still points to the old version"
  '';

  wrapper-gcroot-pname = mkRuntimeCheck "wrapper-gcroot-pname" (pnameApp { gcRoot = true; }) ''
    mkdir -p "$ROOTS"
    ln -s "$STORE/gone" "$ROOTS/hello"
    launch
    launched ""
    [ "$(count_new)" = 1 ] || fail "dangling root counted as available"
    called "--out-link $ROOTS/.download-hello-" || fail "download has no root"

    # One root for each output, and none of the temporary ones
    [ "$(readlink "$ROOTS/hello")" = "$STORE/hello-man" ] || fail "no root for the first output"
    [ "$(readlink "$ROOTS/hello-2")" = "$STORE/hello" ] || fail "no root for the second output"
    [ "$(ls -A "$ROOTS" | wc -l)" = 2 ] || fail "left something behind: $(ls -A "$ROOTS")"
  '';

  # The root is created by the download itself, so nothing can collect it between
  wrapper-gcroot-with-download =
    mkRuntimeCheck "wrapper-gcroot-with-download" (packageApp { gcRoot = true; })
      ''
        launch
        launched ""
        grep -q -- "--realise $STORE/fake-out --add-root $ROOTS/fake " "$CALLS" || fail "root is not part of the download"
        [ "$(count --add-root)" = 1 ] || fail "root was added twice"

        # A derivation: temporary root first, then the final one
        uninstall
        rm "$ROOTS/fake"
        touch "$STORE/fake.drv"
        FAKE_UNCACHED=1 launch
        launched ""
        grep -q -- "--realise $STORE/fake.drv --add-root $ROOTS/.download-" "$CALLS" || fail "build has no root"
        [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "no final root"
        [ "$(ls -A "$ROOTS")" = fake ] || fail "left something behind: $(ls -A "$ROOTS")"

        # The link is there already and even right, but Nix may not know it
        uninstall
        touch "$STORE/fake.drv"
        FAKE_UNCACHED=1 launch
        launched ""
        called "--add-root $ROOTS/fake --indirect -r $STORE/fake-out" || fail "trusted a leftover link"

        # Roots of a launch that was killed, and those of another app
        mkdir "$ROOTS/.download-fake-abcdef" "$ROOTS/.download-fake-2-abcdef"
        launch
        launched ""
        [ ! -e "$ROOTS/.download-fake-abcdef" ] || fail "old temporary root is still there"
        [ -e "$ROOTS/.download-fake-2-abcdef" ] || fail "removed the root of another app"
      '';

  # ===========================================================================
  # PRESENCE
  # ===========================================================================

  # A failed build or an interrupted download leaves a directory behind
  wrapper-invalid-directory = mkRuntimeCheck "wrapper-invalid-directory" (packageApp { }) ''
    mkdir -p "$STORE/fake-out/bin"
    launch
    launched ""
    [ "$(downloads)" = 1 ] || fail "invalid directory counted as installed"

    # The answer of Nix is remembered, but not for a directory that was replaced
    launch
    launched ""
    ! called nix-store || fail "should not ask Nix again"
    uninstall
    mkdir -p "$STORE/fake-out/bin"
    touch -d 2001-01-01 "$STORE/fake-out"
    launch
    launched ""
    [ "$(downloads)" = 1 ] || fail "remembered the validity of another directory"
  '';

  # Users that may not talk to Nix can start what is installed already
  wrapper-daemon-refused-present =
    mkRuntimeCheck "wrapper-daemon-refused-present" (packageApp { gcRoot = true; })
      ''
        install_fake "$STORE/fake-out"
        FAKE_REFUSED=1 launch
        launched ""
        [ ! -s stderr ] || fail "should be quiet"
        ! called notify-send || fail "should not notify"
        [ "$(downloads)" = 0 ] || fail "should not download"
      '';

  # What Nix says about a valid package: it runs, nothing is downloaded
  wrapper-valid-present = mkRuntimeCheck "wrapper-valid-present" (packageApp { }) ''
    install_fake "$STORE/fake-out"
    launch
    launched ""
    called "nix-store --check-validity $STORE/fake-out" || fail "should ask Nix"
    [ "$(downloads)" = 0 ] || fail "should not download"
    [ ! -s stderr ] || fail "should be quiet"
  '';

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
  # UPDATES IN THE BACKGROUND
  # ===========================================================================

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

  # ===========================================================================
  # COMPRESSED COPIES
  # ===========================================================================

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

  # ===========================================================================
  # QUESTION AFTER A LONG DOWNLOAD
  # ===========================================================================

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

  # ===========================================================================
  # A SECOND CLICK, AND STOPPING
  # ===========================================================================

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

  # ===========================================================================
  # PROTECTION FOR A TIME
  # ===========================================================================

  wrapper-keep-for = mkRuntimeCheck "wrapper-keep-for" (packageApp { keepFor = "60d"; }) ''
    launch
    launched ""
    [ "$(readlink "$ROOTS/fake")" = "$STORE/fake-out" ] || fail "no GC root"
    touch -h -d "50 days ago" "$ROOTS/fake"
    launch
    launched ""
    [ "$(stat -c %Y "$ROOTS/fake")" -gt "$(date -d "1 hour ago" +%s)" ] || fail "the date was not renewed"
    ! called nix-store || fail "should not need Nix for that"

    # The timer has removed it, but no garbage collection has run since
    rm "$ROOTS/fake"
    launch
    launched ""
    [ -L "$ROOTS/fake" ] || fail "the root was not created again"
  '';

  wrapper-keep-for-pname = mkRuntimeCheck "wrapper-keep-for-pname" (pnameApp { keepFor = 60; }) ''
    launch
    launched ""
    touch -h -d "50 days ago" "$ROOTS/hello" "$ROOTS/hello-2"
    launch
    launched ""
    [ -z "$(find "$ROOTS" -type l -mmin +60)" ] || fail "a date was not renewed"
  '';

  # With gcRoot = true, the date means nothing and stays
  wrapper-keep-for-off = mkRuntimeCheck "wrapper-keep-for-off" (packageApp { gcRoot = true; }) ''
    launch
    touch -h -d "50 days ago" "$ROOTS/fake"
    launch
    launched ""
    [ "$(find "$ROOTS" -type l -mmin +60)" = "$ROOTS/fake" ] || fail "should leave the link alone"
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

  # ===========================================================================
  # CAUSES OF FAILURES
  # ===========================================================================

  wrapper-failure-causes = mkRuntimeCheck "wrapper-failure-causes" (packageApp { }) ''
    expect() {
      [ "$status" = 1 ] || fail "should exit with 1, got $status"
      grep -q "Could not download fake: $1" stderr || fail "stderr should say: $1"
      called "Could not download Fake: $1" || fail "notification should say: $1"
      grep -q "$1" "$LOGS/fake.log" || fail "log should say: $1"
      called "$LOGS/fake.log" || fail "notification should name the log"
    }
    export FAKE_FAIL=1
    launch
    expect "Nix reported an error"
    grep -q "fake download failure" "$LOGS/fake.log" || fail "log lacks the error of Nix"

    export FAKE_ERROR="warning: unable to download 'http://x': Could not resolve hostname (6) Could not resolve host: x"
    launch
    expect "no network connection"
    export FAKE_ERROR="error: writing to file: No space left on device"
    launch
    expect "the disk is full"
    export FAKE_ERROR="error: cannot add path because it lacks a signature by a trusted key"
    launch
    expect "its signature is not trusted"
    unset FAKE_ERROR FAKE_FAIL

    FAKE_UNCACHED=1 launch
    expect "it is not in any binary cache"
    grep -q keepDrv stderr || fail "should give advice"
    # Lix
    FAKE_UNCACHED=1 FAKE_MISS="error: build of '/x' failed" launch
    expect "it is not in any binary cache"

    # A warning about one cache is not the reason if there is an error
    export FAKE_FAIL=1
    dead="warning: unable to download 'http://dead:9/nix-cache-info': Could not connect to server (7)"
    failed="error: Cannot build '/x.drv'.\\n       Reason: builder failed with exit code 1."
    export FAKE_ERROR="$dead\\n$failed"
    launch
    expect "it could not be built"
    grep -q "could not be reached.*http://dead:9$" stderr || fail "should name the cache"
    unset FAKE_ERROR FAKE_FAIL
    FAKE_UNCACHED=1 FAKE_WARNING="$dead" launch
    expect "no binary cache that could be reached has it. No connection to: http://dead:9"
    grep -q keepDrv stderr || fail "should give advice"
    # A notification must not contain the password of a cache
    FAKE_UNCACHED=1 FAKE_WARNING="''${dead/dead:9/me:se%40cret@dead:9}" launch
    expect "no binary cache that could be reached has it. No connection to: http://dead:9"
    export FAKE_FAIL=1
    export FAKE_ERROR="$failed\\n       > curl: (6) Could not resolve host: example.org"
    launch
    expect "no network connection to the server"
    export FAKE_ERROR="warning: you don't have Internet access; disabling some network-dependent features\\n$failed"
    launch
    expect "no network connection, and it could not be built"
    export FAKE_ERROR="warning: ignoring substitute for '/x' from 'http://c', as it's not signed by any of the keys in 'trusted-public-keys'\\nerror: path '/x' is required, but there is no substituter that can build it"
    launch
    expect "its signature is not trusted"
    unset FAKE_ERROR FAKE_FAIL

    FAKE_REFUSED=1 launch
    expect "the Nix daemon refused this user"
    ! grep -q SELinux stderr || fail "no SELinux here"
    touch enforce
    FAKE_REFUSED=1 launch
    grep -q SELinux stderr || fail "should mention SELinux"
    touch flatpak-info
    FAKE_REFUSED=1 launch
    expect "it runs inside a sandbox"
  '';

  # Nix can print a lot if many downloads fail at once
  wrapper-failure-full-disk = mkRuntimeCheck "wrapper-failure-full-disk" (packageApp { }) ''
    export FAKE_FAIL=1 FAKE_ERROR="error: writing to file: No space left on device$(printf ' %.0s' {1..70000})"
    # No file can get any content, as on a full disk
    messages=$( (trap "" XFSZ; ulimit -f 0; ./wrapper 2>&1) || true)
    grep -qx "deferred-apps: Could not download fake: the disk is full." <<<"$messages" ||
      fail "should give the reason: ''${messages: -300}"
  '';

  # The first line of the log says how the last start ended, for `deferred-apps doctor`
  wrapper-result = mkRuntimeCheck "wrapper-result" (packageApp { }) ''
    result() {
      [ "$(head -n 1 "$LOGS/fake.log" | sed 's/ *$//')" = "Result: $1" ] || fail "result should be: $1"
    }
    export FAKE_FAIL=1
    FAKE_ERROR="error: writing to file: No space left on device" launch
    result "failed disk-full"
    # Changing the result must not write into the lines after it
    [ "$(sed -n 2p "$LOGS/fake.log" | wc -w)" -ge 5 ] || fail "the date is damaged"
    grep -q "No space left on device" "$LOGS/fake.log" || fail "the messages are damaged"
    # A failure in a terminal is on the screen, and the log stays as it is
    launch_tty ""
    result "failed disk-full"
    unset FAKE_FAIL
    FAKE_UNCACHED=1 launch
    result "failed not-in-cache"
    FAKE_REFUSED=1 launch
    result "failed nix-refused"
    DEFERRED_APPS_OFFLINE=1 launch
    result "failed offline"

    # A launch that works makes the failure outdated, with or without a download
    launch
    launched ""
    result started
    uninstall
    FAKE_FAIL=1 launch
    result "failed nix-error"
    launch_tty ""
    result started

    # The app is there, but does not start
    chmod -x "$STORE/fake-out/bin/fake"
    launch
    result "failed not-allowed"
    chmod +x "$STORE/fake-out/bin/fake"
    launch
    result started
    grep -q "Refused:" "$LOGS/fake.log" || fail "a start should only change the first line"
    mv "$STORE/fake-out/bin/fake" "$STORE/fake-out/bin/other"
    launch
    result "failed no-executable"

    # The disk is full, also for the log: do not name a log without content
    uninstall
    ln -sf /dev/full "$LOGS/fake.log"
    FAKE_FAIL=1 FAKE_ERROR="error: writing to file: No space left on device" launch
    called "the disk is full" || fail "no reason"
    ! called "Details:" || fail "names a log that is not there"
    ! grep -q "write error" stderr || fail "prints errors about the log"
    # This leaves an empty log. The next start that works must replace it
    rm "$LOGS/fake.log"
    : > "$LOGS/fake.log"
    install_fake "$STORE/fake-out"
    launch
    launched ""
    result started

    # Stopped, and killed without a chance to say so
    uninstall
    for signal in TERM KILL; do
      : > "$CALLS"
      FAKE_SLEEP=30 ./wrapper > stdout 2> stderr &
      wrapper=$!
      for _ in $(seq 600); do called "--realise" && break; sleep 0.1; done
      kill -"$signal" "$wrapper"
      wait "$wrapper" || true
      if [ "$signal" = TERM ]; then result stopped; else result unfinished; fi
    done

    # A log of an older launcher has no such line, and nothing may damage it
    echo "Mon Jan  1 00:00:00 UTC 2024" > "$LOGS/fake.log"
    install_fake "$STORE/fake-out"
    launch
    launched ""
    [ "$(cat "$LOGS/fake.log")" = "Mon Jan  1 00:00:00 UTC 2024" ] || fail "changed an old log"
  '';

  # While the question is open, nothing is being downloaded
  wrapper-result-asking =
    mkRuntimeCheck "wrapper-result-asking" (packageApp { confirmDownload = "ask"; })
      ''
        # Notes the result at the time of the question and of the download
        { echo "#!$BASH"; echo 'head -n 1 "$LOG" > at-question; exit "$ANSWER"'; } > fakes/zenity
        chmod +x fakes/zenity
        { head -n 1 fakes/nix-store; echo '[[ $* != *--realise* ]] || head -n 1 "$LOG" > at-download'
          tail -n +2 fakes/nix-store; } > new-fake
        cat new-fake > fakes/nix-store
        export LOG="$LOGS/fake.log"
        ANSWER=1 launch
        grep -q "^Result: asking " at-question || fail "question: $(cat at-question)"
        grep -q "^Result: declined " "$LOG" || fail "no"
        ANSWER=0 launch
        launched ""
        grep -q "^Result: asking " at-question || fail "question: $(cat at-question)"
        grep -q "^Result: unfinished " at-download || fail "download: $(cat at-download)"
        grep -q "^Result: started " "$LOG" || fail "yes"
      '';

  # Nix ends every failed download with the same words as a cache miss. The reason
  # is in the messages before them.
  wrapper-failure-cached = mkRuntimeCheck "wrapper-failure-cached" (packageApp { }) ''
    expect() {
      [ "$status" = 1 ] || fail "should exit with 1, got $status"
      grep -q "Could not download fake: $1" stderr || fail "stderr should say: $1"
      called "Could not download Fake: $1" || fail "notification should say: $1"
      ! grep -q "keepDrv\|own binary cache" stderr || fail "wrong advice"
    }
    missing="error: path '/x' is required, but there is no substituter that can build it"
    nar="unable to download 'http://c/nar/x.nar'"
    export FAKE_FAIL=1
    for error in \
      "$nar: HTTP error 200 (curl error: Transferred a partial file)" \
      "$nar: HTTP error 500" \
      "$nar: Failure when receiving data from the peer (56) Recv failure: Connection reset by peer"; do
      FAKE_ERROR="error: $error\\n$missing" launch
      expect "the download was interrupted, or the server reported an error"
      grep -q "Try again" stderr || fail "should say what to do"
    done
    for error in \
      "hash mismatch importing path '/x';\\n         specified: sha256-a\\n         got:       sha256-b" \
      "failed to read compressed data (Lzma library error: No progress is possible)"; do
      FAKE_ERROR="error: $error\\n$missing" launch
      expect "the downloaded data is damaged"
    done
    # A cache has offered the package, so it is there, whatever else happened
    FAKE_ERROR="$missing" launch
    expect "Nix reported an error"
    FAKE_ERROR="warning: $nar: Could not connect to server (7)\\n$missing" launch
    expect "no network connection to the server"
    unset FAKE_FAIL

    # Nobody offered it, but maybe only because something else is wrong
    export FAKE_UNCACHED=1
    FAKE_WARNING="warning: creating directory '/x/.cache/nix': Permission denied" launch
    expect "Nix reported an error"
    FAKE_WARNING="warning: unable to download 'http://c/x.narinfo': HTTP error 503" launch
    expect "the download was interrupted, or the server reported an error"
    FAKE_WARNING="warning: you don't have Internet access; disabling some network-dependent features" launch
    expect "no network connection to the server"
    FAKE_WARNING="warning: unknown setting 'x'" launch
    grep -q "it is not in any binary cache" stderr || fail "this warning does not matter"
    unset FAKE_UNCACHED

    # Nix does not know the derivation although the file exists
    touch "$STORE/fake.drv"
    export FAKE_DRV_ERROR="error: failed to obtain derivation of '/x.drv'"
    FAKE_FAIL=1 FAKE_ERROR="error: $nar: HTTP error 500\\n$missing" launch
    expect "the download was interrupted"
  '';

  # Messages of the real Nix 2.35 and curl, shortened
  wrapper-failure-answers = mkRuntimeCheck "wrapper-failure-answers" (packageApp { }) ''
    # Usage: expect <messages, one per line> <cause> [<advice>]
    expect() {
      FAKE_ERROR="''${1//$'\n'/\\n}" launch
      [ "$status" = 1 ] || fail "should exit with 1, got $status"
      grep -q "Could not download fake: $2" stderr || fail "stderr should say: $2"
      called "Could not download Fake: $2" || fail "notification should say: $2"
      grep -q "''${3:-}" "$LOGS/fake.log" || fail "log should say: $3"
      ! grep -q "keepDrv\|own binary cache" stderr || fail "wrong advice"
    }
    export FAKE_FAIL=1
    missing="error: path '/x' is required, but there is no substituter that can build it"
    failed="error: Cannot build '/x.drv'.
           Reason: builder failed with exit code 1."
    curl="       > curl: (22) The requested URL returned error:"
    mirrors="       > error: cannot download app-1.3.deb from any mirror"
    gone="a file that it needs is no longer on the server of its maker"
    interrupted="the download was interrupted, or the server reported an error"

    # The file of the maker is gone
    for code in 404 410; do
      expect "$failed
    $curl $code
    $mirrors" "$gone" "update"
      expect "error:
           … writing file '/x'

           error: unable to download 'http://c/app-1.2.deb': HTTP error $code

           response body:

           x
    $failed" "$gone"
    done
    # The first server never had it, and the second one has a problem
    expect "$failed
    $curl 404
    $curl 503
    $mirrors" "it could not be built"
    # The second one delivered, and then something else went wrong
    expect "$failed
    $curl 404
           > make: *** [all] Error 1" "it could not be built"
    expect "$failed
    $curl 404
           > curl: (6) Could not resolve host: example.org
    $mirrors" "no network connection to the server"
    # A binary cache does not have a file that it offers
    for file in nar/x.nar.xz nar/x.nar "nar/x.nar?hash=y" "nar/x.nar.zst?hash=y" x.narinfo; do
      expect "error: unable to download 'http://c/$file': HTTP error 404
    $failed" "$interrupted"
    done

    # The builder of Nix itself reports it in the log of the build
    expect "$failed
           > error: unable to download 'http://c/app-1.2.deb': HTTP error 404" "$gone"

    # Any other build can fail with such words in its log
    for words in "PASS: rejects a server whose certificate has expired" "SSL certificate problem" \
      "PASS: returns HTTP error 404 for missing pages" "HTTP error 410" "HTTP error 401" \
      "HTTP error 407" "HTTP error 429" "curl: (60) SSL certificate problem: certificate has expired"; do
      expect "$failed
           Last 2 log lines:
           > $words
           > FAIL: arithmetic" "it could not be built"
    done
    # The same from curl, if that is why the download failed
    expect "$failed
           > curl: (60) SSL certificate problem: certificate has expired
    $mirrors" "the certificate of the server is not valid today"
    expect "$failed
           > curl: (60) SSL certificate problem: self-signed certificate
    $mirrors" "something else seems to answer in place of the server"

    # The file of the maker is another one
    expect "error: hash mismatch in fixed-output derivation '/x.drv':
             specified: sha256-A=
                got:    sha256-B=" "a file that it needs is not the expected one. Usually its maker has replaced it" "log in first"

    # A binary cache answers with an error
    narinfo="unable to download 'https://c/x.narinfo': HTTP error"
    expect "error: $narinfo 401" "the server wants a login" "netrc-file"
    expect "error: unable to download 'https://api.github.com/repos/a/b/commits/HEAD': HTTP error 401" \
      "the server wants a login" "access-tokens"
    ! grep -q "netrc-file" stderr || fail "GitHub is no binary cache"
    expect "error: unable to download 'https://example.org/x.deb': HTTP error 401" "the server wants a login"
    ! grep -q "netrc-file\|access-tokens" stderr || fail "wrong advice"
    expect "error: $narinfo 407" "the proxy of this network wants a login"
    expect "error: $narinfo 429" "the server got too many requests" "Wait some minutes"
    expect "error: $narinfo 503" "$interrupted"

    # Something else answers. Nix only warns if it cannot use a cache.
    page="something else seems to answer in place of the server"
    expect "error: NAR info file 'x.narinfo' is corrupt: expecting ':' at line 1" "$page" "login page"
    certificate="unable to download 'https://c/nix-cache-info': SSL peer certificate or SSH remote key was not OK (60) SSL certificate OpenSSL verify result:"
    for kind in warning error; do
      expect "$kind: $certificate self-signed certificate (18)
    $missing" "$page" "login page"
      expect "$kind: $certificate certificate has expired (10)
    $missing" "the certificate of the server is not valid today" "It says $(date +%Y-%m-%d)"
      expect "$kind: $certificate certificate is not yet valid (9)
    $missing" "the certificate of the server is not valid today"
    done
    # A cache that does not matter for the build that failed
    expect "warning: $certificate self-signed certificate (18)
    $failed" "it could not be built"
  '';

  wrapper-failure-refused-exec = mkRuntimeCheck "wrapper-failure-refused-exec" (packageApp { }) ''
    launch
    chmod -x "$STORE/fake-out/bin/fake"
    launch
    [ "$status" = 126 ] || fail "should exit with 126, got $status"
    called "may not run it" || fail "no failure notification"
    ! grep -q "'exe' option" stderr || fail "wrong advice"

    # Other reasons than permissions
    printf '#!/no/such/interpreter\n' > "$STORE/fake-out/bin/fake"
    chmod +x "$STORE/fake-out/bin/fake"
    launch
    [ "$status" != 0 ] || fail "should fail"
    called "a file that it needs to start is missing" || fail "wrong reason"
    printf '\177ELF\0\0\0\0' > "$STORE/fake-out/bin/fake"
    launch
    [ "$status" = 126 ] || fail "should exit with 126, got $status"
    called "this system could not start it" || fail "wrong reason"
  '';

  # Nix failed because of the root, the package itself is there
  wrapper-failure-only-root =
    mkRuntimeCheck "wrapper-failure-only-root" (packageApp { gcRoot = true; })
      ''
        mkdir -p "$(dirname "$ROOTS")"
        touch "$ROOTS"
        launch
        launched ""
        grep -q "Could not create a GC root" stderr || fail "should warn"
      '';

  # ===========================================================================
  # SIZE AND PROGRESS
  # ===========================================================================

  wrapper-progress = mkRuntimeCheck "wrapper-progress" (packageApp { }) ''
    # Lines as Nix 2.35 prints them
    {
      echo '@nix {"action":"start","id":1,"level":0,"parent":0,"text":"","type":102}'
      echo '@nix {"action":"result","fields":[101,1000],"id":1,"type":106}'
      echo '@nix {"action":"result","fields":[100,2000],"id":1,"type":106}'
      for id in 21 22; do
        echo '@nix {"action":"start","fields":["/nix/store/x","https://cache.nixos.org","local"],"id":'$id',"level":3,"parent":1,"text":"copying path","type":100}'
      done
      echo '@nix {"action":"result","fields":[500,1000,0,0],"id":99,"type":105}'
      echo '@nix {"action":"result","fields":[500,1000,0,0],"id":21,"type":105}'
      echo '@nix {"action":"result","fields":[500,1000,0,0],"id":22,"type":105}'
      echo '@nix {"action":"result","fields":[1000,1000,0,0],"id":21,"type":105}'
      echo '@nix {"action":"result","fields":[100,4000],"id":1,"type":106}'
      echo '@nix {"action":"result","fields":[1000,1000,0,0],"id":22,"type":105}'
      echo '@nix {"action":"msg","column":null,"level":1,"msg":"\u001b[35;1mwarning:\u001b[0m a \"quoted\" \\ message\nsecond line","raw_msg":"x"}'
    } > log
    export FAKE_LOG="$PWD/log"

    launch
    launched ""
    grep -q "Downloading fake: 8.1 MiB (1.5 GiB unpacked)" stderr || fail "size is missing"
    called "Download size: 8.1 MiB" || fail "size is missing in the notification"
    grep -qxF 'warning: a "quoted" \ message' stderr || fail "message was not decoded"
    grep -qx 'second line' stderr || fail "second line was not decoded"
    ! grep -q "%\|@nix" stderr || fail "no progress bar without a terminal"

    uninstall
    launch_tty ""
    progress=$(tr '\r' '\n' < stdout | sed -n 's/.*fake: \([0-9]*\)%$/\1/p' | tr '\n' ' ')
    # 4000 bytes are expected in the end, but the bar never goes back
    [ "$progress" = "25 50 75 " ] || fail "progress is: $progress"

    # The app's own output starts on an empty line
    uninstall
    sed -i '/"action":"msg"/d' log
    launch_tty ""
    grep -q $'75%\r\033\\[K' stdout || fail "the progress line is still there when the app starts"

    # Xfce replaces the text with the bar, so it only gets the text
    cp wrapper original
    sed 's|^_deferred_PROGRESS_PAUSE=2|_deferred_PROGRESS_PAUSE=0|' original > wrapper
    for desktop in GNOME XFCE; do
      uninstall
      XDG_CURRENT_DESKTOP=$desktop launch
      launched ""
      called "75% done" || fail "no progress in the notification on $desktop"
      if [ $desktop = XFCE ]; then
        ! called "int:value" || fail "Xfce would hide the text"
      else
        called "--hint=int:value:75" || fail "no progress bar"
      fi
    done
    cat original > wrapper

    # Without awk there is no progress, but it still works
    uninstall
    sed 's|command -v awk|false|' wrapper > wrapper2 && cat wrapper2 > wrapper
    launch
    launched ""
    FAKE_FAIL=1 launch
    launched ""
    uninstall
    FAKE_FAIL=1 launch
    grep -q "fake download failure" stderr || fail "error is hidden"
  '';

  # An error page of a cache is part of a message. Some terminals also take the
  # characters U+0080 to U+009F as the start of a control sequence.
  wrapper-control-characters = mkRuntimeCheck "wrapper-control-characters" (packageApp { }) ''
    printf '@nix {"action":"msg","level":1,"msg":"\\u001b]0;one\\u0007 \302\2350;two\302\234 \302\2333J Größe à\177"}\n' > log
    printf 'raw \033]0;three\007 \302\2350;four\302\234 Größe\n' >> log
    export FAKE_LOG="$PWD/log"
    launch
    launched ""
    grep -q "two.*Größe à" stderr && grep -q "raw.*four.*Größe" stderr || fail "the message is gone"
    ! LC_ALL=C grep -q $'[\001-\010\013-\037\177]\|\302[\200-\237]' stderr || fail "control characters: $(cat -v stderr)"
  '';

  # Whoever started the launcher and read its messages can end during the download
  wrapper-messages-unread = mkRuntimeCheck "wrapper-messages-unread" (packageApp { }) ''
    exec 8> >(exec true)
    sleep 0.5
    status=0
    # The build sandbox can ignore the signal
    FAKE_SLEEP=1 env --default-signal=PIPE ./wrapper file > stdout 2>&8 || status=$?
    launched "file"
    grep -q "^Result: started " "$LOGS/fake.log" || fail "wrong result"
    grep -q "^Downloading fake" "$LOGS/fake.log" || fail "the log lacks a message"

    # The app gets the signal as usual
    echo 'trap -p PIPE; kill -s PIPE $$' >> "$STORE/fake-out/bin/fake"
    touch wrapper
    status=0
    env --default-signal=PIPE ./wrapper > stdout 2> stderr || status=$?
    [ "$status" = 141 ] || fail "changed the signal for the app: $status"
    exec 8>&-
  '';

  # For example by the time server, once there is a network
  wrapper-clock-set-back = mkRuntimeCheck "wrapper-clock-set-back" (packageApp { }) ''
    sed 's|^_deferred_PROGRESS_PAUSE=2|_deferred_PROGRESS_PAUSE=1|' wrapper > impatient
    cat impatient > wrapper
    {
      echo '@nix {"action":"start","id":21,"type":100}'
      echo '@nix {"action":"result","fields":[100,1000],"id":1,"type":106}'
      for percent in 40 50; do
        echo "until $PWD/go$percent"
        echo '@nix {"action":"result","fields":['$percent'0,0,0,0],"id":21,"type":105}'
      done
      echo "until $PWD/end"
    } > log
    export FAKE_LOG="$PWD/log" CLOCK_BACK="$PWD/back"
    LD_PRELOAD=${clockBack} "$BASH" -c 'touch back; [ "$SECONDS" -lt -3000 ]' || fail "this should test another clock"
    rm back
    LD_PRELOAD=${clockBack} ./wrapper > stdout 2> stderr &
    wrapper=$!
    eventually called "Download size"
    sleep 1.1
    touch go40
    eventually called "40% done"
    touch back
    sleep 1.1
    touch go50
    eventually grep -q "^50$" "$XDG_RUNTIME_DIR/deferred-apps/fake.download"
    sleep 0.5
    called "50% done" || fail "the notification stays at 40%"
    touch end
    wait "$wrapper" || fail "exit status $?"
  '';

  # Every pause is longer than the limit, which is shortened to a second
  wrapper-stall = mkRuntimeCheck "wrapper-stall" (packageApp { }) ''
    sed 's|^_deferred_STALL_AFTER=30|_deferred_STALL_AFTER=1|; s|^_deferred_PROGRESS_PAUSE=2|_deferred_PROGRESS_PAUSE=9|' wrapper > impatient
    cat impatient > wrapper
    export FAKE_LOG="$PWD/log"
    start='@nix {"action":"start","id":21,"type":100}'
    # Usage: expected <bytes>, copied <bytes>
    expected() { echo '@nix {"action":"result","fields":[100,'"$1"'],"id":1,"type":106}'; }
    copied() { echo '@nix {"action":"result","fields":['"$1"',0,0,0],"id":21,"type":105}'; }
    # The text of each notification after the size
    texts() { sed -n 's/^notify-send .*(first run only)... | //p' "$CALLS" | grep -v "^Download size" || true; }
    stall="No progress for 1 seconds, still trying. If this goes on, check your network."

    # Said once, however long it lasts, and gone with the next bytes
    { echo "$start"; expected 1000; copied 420; echo "pause 3.5"; copied 430; copied 440; } > log
    launch
    launched ""
    [ "$(texts)" = "42% done. $stall
    43% done, download size: 8.1 MiB" ] || fail "wrong texts: $(texts)"
    [ "$(grep -c "No progress" stderr)" = 1 ] || fail "should say it once on stderr"
    grep -F "No progress" "$CALLS" | grep -q -- "--urgency=low .*int:value:42 .*--replace-id=7" || fail "should be quiet"

    # Nothing has arrived at all
    uninstall
    echo "pause 1.5" > log
    launch
    launched ""
    [ "$(texts)" = "$stall" ] || fail "wrong texts: $(texts)"

    # Slow is not stalled: bytes arrive, but the percentage stays the same
    uninstall
    { echo "$start"; expected 1000000000; for n in 1 2 3 4 5; do copied $((n * 20000)); echo "pause 0.6"; done; } > log
    launch
    launched ""
    [ -z "$(texts)" ] || fail "wrong texts: $(texts)"
    ! grep -q "No progress" stderr || fail "something is moving"

    # The same percentage after the pause
    uninstall
    { echo "$start"; expected 100000000; copied 42000000; echo "pause 1.5"; copied 42300000; } > log
    launch
    launched ""
    [ "$(texts | tail -n 1)" = "42% done, download size: 8.1 MiB" ] || fail "wrong texts: $(texts)"

    # A build is silent for a good reason
    uninstall
    { echo '@nix {"action":"start","id":31,"type":105,"text":"building x.drv"}'; echo "pause 2.5"; } > log
    launch
    launched ""
    [ "$(texts)" = "Nix is building it on this computer or gets files for that. This can take long." ] || fail "wrong texts: $(texts)"

    # After the last build, a download can stand still again
    uninstall
    {
      for id in 31 32; do echo '@nix {"action":"start","id":'$id',"type":105,"text":"building x.drv"}'; done
      echo '@nix {"action":"stop","id":31}'
      echo "$start"; expected 1000; copied 420; echo "pause 1.5"
      echo '@nix {"action":"stop","id":32}'
      copied 430; echo "pause 1.5"
    } > log
    launch
    launched ""
    [ "$(texts)" = "Nix is building it on this computer or gets files for that. This can take long.
    43% done, download size: 8.1 MiB
    43% done. $stall" ] || fail "wrong texts: $(texts)"

    # The beginning of a line that arrives before the pause is not lost
    uninstall
    : > log
    sed 's|^link() {|printf "warning: first " >\&2; sleep 1.5; echo "and second half" >\&2; &|' fakes/nix-store > halves
    cp fakes/nix-store whole
    cat halves > fakes/nix-store
    launch
    launched ""
    cat whole > fakes/nix-store
    grep -qx "warning: first and second half" stderr || fail "lost a part of a line"

    # In a terminal, and stopped during the pause
    uninstall
    { echo "$start"; expected 1000; copied 420; echo "pause 1.5"; copied 430; } > log
    launch_tty ""
    tr '\r' '\n' < stdout | sed -n '/42% done. No progress/,$p' | grep -q "fake: 43%" || fail "the progress should go on"
    uninstall
    sed -i 's/^pause.*/pause 30/' log
    : > "$CALLS"
    ./wrapper > stdout 2> stderr &
    wrapper=$!
    eventually called "No progress"
    kill -TERM "$wrapper"
    status=0
    wait "$wrapper" || status=$?
    [ "$status" = 143 ] && [ ! -s stdout ] || fail "stopped: exit status $status"

    # Without awk nobody sees the progress, so nothing can be said about it
    uninstall
    echo "pause 1.5" > log
    sed 's|command -v awk|false|' wrapper > wrapper2 && cat wrapper2 > wrapper
    launch
    launched ""
    ! grep -q "No progress" stderr || fail "guessed"
  '';

  wrapper-stall-pname = mkRuntimeCheck "wrapper-stall-pname" (pnameApp { }) ''
    sed 's|^_deferred_STALL_AFTER=30|_deferred_STALL_AFTER=1|' wrapper > impatient
    cat impatient > wrapper
    { head -n 1 fakes/nix; echo '[[ $* == *--dry-run* ]] || sleep 1.5'; tail -n +2 fakes/nix; } > tmp-fake
    cat tmp-fake > fakes/nix
    launch
    launched ""
    called "No progress for 1 seconds" || fail "should say so"
    # Looking it up is no download
    sed -i 's/ || sleep/ \&\& sleep/' fakes/nix
    launch
    launched ""
    ! grep -q "No progress" stderr || fail "there is no download"
  '';

  # Launches in a terminal write no log
  wrapper-log-terminal = mkRuntimeCheck "wrapper-log-terminal" (packageApp { }) ''
    launch_tty ""
    [ ! -e "$LOGS" ] || fail "should not write a log"
    launch
    [ ! -e "$LOGS" ] || fail "nothing to log when the app is present"
    uninstall
    launch
    [ -s "$LOGS/fake.log" ] || fail "log is missing"
  '';

  # ===========================================================================
  # OPTIONS
  # ===========================================================================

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

  # ===========================================================================
  # REAL NIX
  # ===========================================================================

  # The fakes only know what this file tells them about Nix. This check runs the
  # wrapper with the real one, in a store of its own inside the build directory.
  # The builders end with `exit`: Nix kills a builder that has closed its output, and
  # chmod as the last process closes it shortly before it exits.
  wrapper-real-nix =
    pkgs.runCommand "check-wrapper-real-nix"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.util-linux
        ];
        cached = pnameApp {
          pname = "hello";
          flakeRef = "path:/build/flake";
          gcRoot = true;
        };
        broken = pnameApp {
          pname = "cowsay";
          flakeRef = "path:/build/flake";
        };
      }
      ''
        fail() { echo "FAIL: $1"; cat log; exit 1; }
        [ "$PWD" = /build ] || { mkdir -p /build && cd /build; }
        export HOME="$PWD/home" NIX_REMOTE=local NIX_STORE_DIR="$PWD/nix/store"
        export NIX_STATE_DIR="$PWD/nix/var" NIX_LOG_DIR="$PWD/nix/log" NIX_CONF_DIR="$PWD/nix/etc"
        unset XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR NIX_BUILD_TOP
        mkdir -p "$HOME" flake
        # Nix sees no network here and would not ask any cache by itself
        # A stock configuration does not have the features that flakes need
        settings="experimental-features =
        substitute = true
        sandbox = false
        require-sigs = false
        build-users-group ="
        export NIX_CONFIG="$settings
        substituters ="

        cat > flake/flake.nix <<EOF
        {
          nixConfig.extra-substituters = [ "file:///build/cache" ];
          outputs = _: {
            packages.${pkgs.stdenv.hostPlatform.system} =
              let
                app = name: script: derivation {
                  inherit name;
                  system = "${pkgs.stdenv.hostPlatform.system}";
                  builder = "$BASH";
                  PATH = "$PATH";
                  args = [ "-c" script ];
                };
              in
              {
                hello = app "hello" "[ ! -e /build/no-builds ] && mkdir -p \$out/bin && printf '#!$BASH\necho started\n' > \$out/bin/hello && chmod +x \$out/bin/hello && exit 0";
                cowsay = app "cowsay" "exit 1";
              };
          };
        }
        EOF

        # The user has agreed to use the cache of the flake
        mkdir -p "$HOME/.local/share/nix"
        echo '{"extra-substituters":{"file:///build/cache":true}}' > "$HOME/.local/share/nix/trusted-settings.json"

        # Fill the cache of the flake, then forget the package
        ! nix build path:/build/flake#hello --dry-run 2> log || fail "flakes should be off here"
        path=$(nix build --extra-experimental-features "nix-command flakes" path:/build/flake#hello --no-link --print-out-paths)
        nix copy --extra-experimental-features nix-command --to file:///build/cache "$path"
        nix-store --delete "$path"
        touch no-builds

        # The home directory still has the root, but this Nix does not know it
        root="$HOME/.local/share/deferred-apps/gcroots/hello"
        mkdir -p "$(dirname "$root")"
        ln -s "$path" "$root"

        # Only the flake knows the cache that has the package
        "$cached"/libexec/deferred-hello > stdout 2> log || fail "did not use the cache of the flake"
        cat log
        [ "$(cat stdout)" = started ] || fail "app did not start"
        [ "$(grep -c "Downloading hello: .* unpacked" log)" = 1 ] || fail "should show the size once"
        nix-store --query --roots "$path" | tee log
        grep -qF "$root" log || fail "Nix does not know the GC root"
        [ "$(ls -A "$(dirname "$root")")" = hello ] || fail "left something behind"

        # A cache that cannot be reached is not why a build fails
        export NIX_CONFIG="$settings
        substituters = http://127.0.0.1:9"
        status=0
        "$broken"/libexec/deferred-cowsay 2> log || status=$?
        cat log
        [ "$status" = 1 ] || fail "should exit with 1, got $status"
        grep -q "unable to download 'http://127.0.0.1:9" log || fail "the cache should be unreachable"
        grep -q "Could not download cowsay: .*it could not be built" log || fail "wrong cause"
        touch $out
      '';

  # A binary cache that has the package but does not deliver it
  wrapper-real-nix-broken-cache =
    pkgs.runCommand "check-wrapper-real-nix-broken-cache"
      {
        nativeBuildInputs = [
          pkgs.nix
          pkgs.python3Minimal
          pkgs.util-linux
        ];
        drvPath = packageApp { };
        server = pkgs.writeText "server.py" ''
          import http.server, pathlib, time

          class Handler(http.server.BaseHTTPRequestHandler):
              def do_GET(self):
                  file = pathlib.Path("cache" + self.path)
                  mode = pathlib.Path("mode").read_text().strip()
                  if not file.is_file():
                      return self.send_error(404)
                  data = file.read_bytes()
                  size = len(data)
                  if self.path.startswith("/nar/"):
                      if mode == "error":
                          return self.send_error(500)
                      if mode == "partial":
                          data = data[: size // 2]
                      if mode == "damaged":
                          data = data.replace(b"started", b"damaged")
                  self.send_response(200)
                  self.send_header("Content-Length", str(size))
                  self.end_headers()
                  if self.path.startswith("/nar/") and mode == "slow":
                      # Lix says only after a moment how much it expects
                      self.wfile.write(data[: size // 2])
                      time.sleep(1)
                      data = data[size // 2 :]
                  self.wfile.write(data)

          server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
          pathlib.Path("port").write_text(str(server.server_port))
          server.serve_forever()
        '';
      }
      ''
        fail() { echo "FAIL: $1"; cat log; exit 1; }
        export HOME="$PWD/home" NIX_REMOTE=local NIX_STORE_DIR="$PWD/nix/store"
        export NIX_STATE_DIR="$PWD/nix/var" NIX_LOG_DIR="$PWD/nix/log" NIX_CONF_DIR="$PWD/nix/etc"
        unset XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR NIX_BUILD_TOP
        mkdir -p "$HOME" app/bin
        settings="experimental-features = nix-command
        require-sigs = false
        build-users-group =
        download-attempts = 1
        substitute = true"
        export NIX_CONFIG="$settings
        substituters ="

        # Put a package into the cache and forget it
        printf '#!%s\necho started\n' "$BASH" > app/bin/fake
        chmod +x app/bin/fake
        # Large enough for messages about the progress
        head -c 1000000 /dev/zero > app/data
        path=$(nix-store --add app)
        nix copy --to "file://$PWD/cache?compression=none" "$path"
        nix-store --delete "$path"
        sed "s|/@store@/fake-out|$path|g" "$drvPath"/libexec/deferred-fake > wrapper
        chmod +x wrapper

        echo partial > mode
        python3 "$server" 2> server.log &
        for _ in $(seq 600); do [ -s port ] && break; sleep 0.1; done
        export NIX_CONFIG="$settings
        substituters = http://127.0.0.1:$(cat port)"

        expect() {
          status=0
          ./wrapper > stdout 2> log || status=$?
          cat log
          [ "$status" = 1 ] || fail "should exit with 1, got $status"
          grep -q "Downloading fake" log || fail "the cache should offer the package"
          grep -qF "Could not download fake: $1" log || fail "should say: $1"
        }
        expect "the download was interrupted"
        echo error > mode
        expect "the download was interrupted"
        echo damaged > mode
        expect "the downloaded data is damaged"

        # The same cache without the package
        mv cache/*.narinfo .
        mkdir empty-home
        status=0
        HOME="$PWD/empty-home" ./wrapper > stdout 2> log || status=$?
        cat log
        grep -q "it is not in any binary cache" log || fail "wrong cause"

        # And everything in order
        mv ./*.narinfo cache/
        echo slow > mode
        TERM=xterm script -qec ./wrapper /dev/null < /dev/null > log || fail "exit status $?"
        grep -q started log || fail "app did not start"
        grep -q "fake: [1-9][0-9]*%" log || fail "shows no progress"
        kill %1
        touch $out
      '';

  # ===========================================================================
  # OUTPUTS, ICONS, CATEGORIES
  # ===========================================================================

  wrapper-multi-output =
    mkRuntimeCheck "wrapper-multi-output" (packageApp { package = mockMultiOutput; })
      ''
        launch
        launched ""
        called "fake-bin" || fail "should fetch the bin output"
      '';

  # An output the user picked explicitly is kept
  wrapper-explicit-output =
    mkRuntimeCheck "wrapper-explicit-output"
      (packageApp {
        package = mockMultiOutput // {
          outputSpecified = true;
        };
      })
      ''
        launch
        launched ""
        called "fake-out" || fail "should fetch the output the user picked"
      '';

  wrapper-icon-png =
    mkBuildCheck "wrapper-icon-png"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-png";
      })
      ''
        icon=$(grep '^Icon=' "$drvPath/share/applications/hello.desktop" | cut -d= -f2)
        test "$icon" = "$drvPath/share/icons/hello.png" || { echo "FAIL: PNG icon named $icon"; exit 1; }
        test -f "$icon" || { echo "FAIL: icon missing"; exit 1; }
        grep -qF "ICON=\"$icon\"" "$drvPath/libexec/deferred-hello" || { echo "FAIL: wrapper icon"; exit 1; }
      '';

  wrapper-icon-svg =
    mkBuildCheck "wrapper-icon-svg"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-svg";
      })
      ''
        test -f "$drvPath/share/icons/hello.svg" || { echo "FAIL: SVG icon missing"; exit 1; }
      '';

  # An SVG in the best size
  wrapper-icon-size =
    mkBuildCheck "wrapper-icon-size"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "several";
      })
      ''
        grep -qx large "$drvPath/share/icons/hello.svg" || { echo "FAIL: not the 64x64 SVG"; exit 1; }
      '';

  # A toolbar symbol with the name of the app is not its icon
  wrapper-icon-not-from-actions =
    mkBuildCheck "wrapper-icon-not-from-actions"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "only-action";
      })
      ''
        grep -qx 'Icon=only-action' "$drvPath/share/applications/hello.desktop" || { echo "FAIL: symbol used as icon"; exit 1; }
        test -z "$(ls "$drvPath/share/icons")" || { echo "FAIL: symbol copied"; exit 1; }
      '';

  wrapper-icon-other-directory-order =
    mkBuildCheck "wrapper-icon-other-directory-order"
      (fakeIconLib.mkDeferredApp {
        pname = "hello";
        icon = "other-order";
      })
      ''
        test -f "$drvPath/share/icons/hello.svg" || { echo "FAIL: icon missing"; exit 1; }
      '';

  # Both modules and the library must agree on the default category
  wrapper-category-module-default =
    let
      eval = helpers.evalModule {
        programs.deferredApps = {
          enable = true;
          extraApps.hello = { };
        };
      };
    in
    mkCheck "wrapper-category-module-default" (
      eval.config.programs.deferredApps.extraApps.hello.categories == [ "Utility" ]
    );
}
