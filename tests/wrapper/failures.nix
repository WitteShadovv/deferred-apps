# What the user and the log are told when something fails.
{ harness, ... }:

let
  inherit (harness) packageApp pnameApp mkRuntimeCheck;
in
{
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
}
