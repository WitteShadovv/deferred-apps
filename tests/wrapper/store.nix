# Is the package there, and what protects it from the garbage collector.
{ harness, ... }:

let
  inherit (harness) packageApp pnameApp mkRuntimeCheck;
in
{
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
}
