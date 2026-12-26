# A file that no app opens, on a real desktop: the list of apps for it, the question, the
# download, and the app with the file in it. An installed app keeps its files.
{
  pkgs,
  self,
  # "gnome" or "plasma"
  desktop,
}:

let
  session = import ./${desktop}-session.nix {
    inherit pkgs self;
    app = pkgs.sqlitebrowser;
  };
  search = import ./search.nix { inherit self; };

  database = pkgs.runCommand "table.sqlite" { nativeBuildInputs = [ pkgs.sqlite ]; } ''
    sqlite3 "$out" "create table penguins (name text); insert into penguins values ('Pingu')"
  '';

  # It only knows a more general type of the photo
  viewer = pkgs.makeDesktopItem {
    name = "viewer";
    desktopName = "Viewer";
    exec = "${pkgs.writeShellScript "viewer" ''echo "$1" > /tmp/viewed''} %f";
    mimeTypes = [ "image/tiff" ];
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-open-file-${desktop}";
  enableOCR = true;

  nodes.machine = {
    imports = [
      session.module
      search.module
    ];
    programs.deferredApps.search.openUnknownFiles = true;
    environment.systemPackages = [ viewer ];
  };

  testScript = ''
    import datetime as dt

    ${session.helpers}
    ${search.helpers}

    FILE = "/home/alice/My table; 100%.sqlite"
    PHOTO = "/home/alice/photo.cr2"


    def open_file(path: str) -> None:
        """What a double click in the file manager does, in the environment of the session."""
        machine.succeed(
            as_alice(
                # On GNOME the app is a child of xdg-open, and systemd would end both
                "systemd-run --user --collect --property KillMode=process "
                f"${pkgs.xdg-utils}/bin/xdg-open {shlex.quote(path)}"
            )
        )


    def wait_for_words(words: str, minutes: int) -> None:
        """Like wait_for_text, which also reads a sharpened copy of the screen. On GNOME that takes
        minutes for one picture."""
        try:
            retry(
                lambda _: words in machine.get_screen_text(),
                timeout=dt.timedelta(minutes=minutes),
            )
        except Exception:
            machine.screenshot("failed")
            raise AssertionError(f"not on the screen: {words}") from None


    def has_file() -> bool:
        """Did the app get the file as one argument?"""
        processes = machine.execute("cat /proc/$(pgrep -o -u alice sqlitebrowser)/cmdline | tr '\\0' '\\n'")[1]
        return FILE in processes.splitlines() or f"file://{FILE.replace(' ', '%20').replace('100%', '100%25').replace(';', '%3B')}" in processes.splitlines()


    machine.succeed(
        f"install -o alice ${database} {shlex.quote(FILE)}",
        # An empty file has a type of its own
        f"echo x > {PHOTO} && chown alice {PHOTO}",
    )

    with subtest("An installed app keeps its files"):
        open_file(PHOTO)
        machine.wait_until_succeeds(f"grep -Fx {PHOTO} /tmp/viewed", timeout=60)
        assert not state()

    with subtest("The window lists apps for the file, and downloads nothing"):
        open_file(FILE)
        wait_for_words("Apps That Open", minutes=2)
        wait_for_words("SQLite", minutes=1)
        seen("list")
        assert state() == "waiting" and not is_downloaded() and not downloads()

    with subtest("Escape leaves everything as it was"):
        machine.send_key("esc")
        machine.wait_until_fails("pgrep -u alice -af '[m]ain.py open '", timeout=60)
        assert nothing_left() and not is_downloaded()

    with subtest("The app opens the file after the download"):
        open_file(FILE)
        wait_for_words("Apps That Open", minutes=2)
        machine.send_key("ret")
        # The source, which is only in the answer of nixpkgs
        wait_for_words("nixpkgs", minutes=5)
        assert state() == "waiting"
        machine.sleep(2)
        seen("question")
        assert not downloads(), downloads()
        machine.send_key("tab")
        machine.send_key("ret")
        wait_for_words("penguins", minutes=5)
        seen("app")
        assert is_downloaded() and has_file()

    with subtest("The next time it needs no question and no cache"):
        machine.succeed("systemctl stop slow-cache; pkill -u alice sqlitebrowser")
        machine.wait_until_fails("pgrep -u alice sqlitebrowser", timeout=60)
        open_file(FILE)
        wait_for_words("Ready", minutes=2)
        seen("ready")
        machine.send_key("ret")
        wait_for_words("penguins", minutes=2)
        assert has_file()
  '';
}
