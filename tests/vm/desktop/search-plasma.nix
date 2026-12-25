# The app search on a real KDE Plasma desktop: results in KRunner below the installed
# apps, the question before the first download, and the start without one.
{ pkgs, self }:

let
  plasma = import ./plasma-session.nix {
    inherit pkgs self;
    app = pkgs.kdePackages.kcalc;
  };
  search = import ./search.nix { inherit self; };

  # An installed app that the same word finds
  installed = pkgs.makeDesktopItem {
    name = "pocket";
    desktopName = "Pocket Calculator";
    exec = "true";
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-search-plasma";
  enableOCR = true;

  nodes.machine = {
    imports = [
      plasma.module
      search.module
    ];
    environment.systemPackages = [ installed ];
  };

  testScript = ''
    ${plasma.helpers}

    KRUNNER = (240, 0, 800, 560)
    CENTER = (365, 45, 550, 665)


    ${search.helpers}


    def place(area: tuple, word: str) -> tuple:
        """Where a word is on the screen."""
        found = [(x, y) for found, x, y in words(area) if word in found]
        assert found, f"{word} is not in: {text(area)}"
        return found[0]


    def search_for(query: str, result: str) -> None:
        """Open KRunner and type."""
        machine.send_key("alt-spc")
        # Its window has no name
        wait_for("KRunner", lambda: "" in app_windows())
        machine.send_chars(query)
        wait_for(result, lambda: result in text(KRUNNER))


    def select(status: str) -> None:
        """Go from the installed app to the first one below it. KRunner then says more."""
        machine.send_key("down")
        wait_for(status, lambda: status in text(KRUNNER))


    def question() -> None:
        """Wait for the question, and until its button works."""
        wait_for("question", lambda: state() == "waiting", timeout=5 * MINUTE)
        # Only in the answer of nixpkgs. The text on the button is hard to read for OCR.
        wait_for("website", lambda: "kde.org" in text(CENTER))
        # The button is off for a moment, so that a double click does not press it
        machine.sleep(1)


    with subtest("KRunner shows an app that is not installed, below the installed ones"):
        assert not is_downloaded()
        search_for("calculator", "KCalc")
        seen("krunner")
        print(text(KRUNNER))
        pocket, kcalc = (place(KRUNNER, word)[1] for word in ("Pocket", "KCalc"))
        assert pocket < kcalc, (pocket, kcalc)

    with subtest("A click opens the question, and nothing is downloaded"):
        click(*place(KRUNNER, "KCalc"))
        wait_for("sign of life", lambda: app_windows() == ["deferred-apps-search"])
        assert state() == "lookup"
        machine.screenshot("lookup")
        question()
        seen("question")
        assert not is_downloaded() and not downloads(), downloads()

    with subtest("Enter in the question does nothing, and Escape closes it"):
        for _ in range(3):
            machine.send_key("ret")
        machine.sleep(3)
        assert state() == "waiting" and app_windows() == ["deferred-apps-search"]
        machine.send_key("esc")
        wait_for("end of the question", lambda: not app_windows())
        assert nothing_left() and not is_downloaded() and not downloads(), downloads()

    with subtest("Accepting downloads the app and opens it"):
        set_rate(200_000)
        search_for("kcalc", "KCalc")
        select("Up to")
        seen("selected")
        machine.send_key("ret")
        question()
        machine.send_key("tab")
        machine.send_key("ret")
        wait_for("progress", lambda: state() == "download")
        seen("progress")
        set_rate(100_000_000)
        wait_for("app", lambda: app_windows() == ["org.kde.kcalc"], timeout=5 * MINUTE)
        seen("app")
        assert is_downloaded() and downloads()

    with subtest("The second start asks nothing and needs no cache"):
        machine.send_key("alt-f4")
        wait_for("closed window", lambda: not app_windows())
        machine.succeed("systemctl stop slow-cache")
        search_for("kcalc", "KCalc")
        select("Ready")
        seen("ready")
        machine.send_key("ret")
        wait_for("app", app_windows)
        assert app_windows() == ["org.kde.kcalc"], windows()

    with subtest("The menu entry shows a list to search in"):
        machine.send_key("alt-f4")
        wait_for("closed window", lambda: not app_windows())
        machine.send_key("meta_l")
        wait_for("menu", lambda: "Search" in text(MENU))
        machine.send_chars("Get Apps")
        wait_for("entry in the menu", lambda: "Get" in text(FIRST_RESULT))
        seen("menu")
        machine.send_key("ret")
        wait_for("list", lambda: "On This Computer" in text(CENTER))
        seen("list")
        machine.send_chars("calculator")
        wait_for("results", lambda: "Qalculate" in text(CENTER))
        seen("results")
        # The first one clears the field
        machine.send_key("esc")
        machine.send_key("esc")
        wait_for("closed window", lambda: not app_windows())
        assert nothing_left()

    machine.fail("journalctl -b -o cat | grep -F 'deferred-apps: '")
  '';
}
