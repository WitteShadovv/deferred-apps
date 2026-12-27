# The fake commands and the helpers of the tests in this folder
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
  inherit (helpers) deferredAppsLib mkBuildCheck;

  mockPackage = {
    type = "derivation";
    pname = "fake";
    name = "fake-1.0";
    outPath = "/@store@/fake-out";
    drvPath = "/@store@/fake.drv";
    meta.mainProgram = "fake";
  };

  packageApp = args: deferredAppsLib.mkDeferredApp ({ package = mockPackage; } // args);
  pnameApp = args: deferredAppsLib.mkDeferredApp ({ pname = "hello"; } // args);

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
      ${lib.getExe pkgs.python3} ${../hidden-terminal.py} ./wrapper "$@" > stdout 2> stderr || status=$?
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
        env "$@" ${notificationServer} ${../notification-server.py} 2> server-errors &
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

  notificationServer = lib.getExe (pkgs.python3.withPackages (python: [ python.dbus-next ]));

  mkRuntimeCheck =
    name: drv: script:
    mkBuildCheck name drv ''
      ${harness}
      useWrapper "$drvPath"/libexec/deferred-*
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
  inherit
    mockPackage
    packageApp
    pnameApp
    mkRuntimeCheck
    mkUpdateCheck
    mkQuestionCheck
    clickHarness
    mkClickCheck
    mkShellcheck
    ;
}
