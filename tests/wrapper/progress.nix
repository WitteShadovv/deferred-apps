# Size and progress of a download, downloads that stall, and the log.
{ pkgs, harness, ... }:

let
  inherit (harness) packageApp pnameApp mkRuntimeCheck;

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
in
{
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
}
