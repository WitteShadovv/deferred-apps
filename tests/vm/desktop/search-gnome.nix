# The app search on a real GNOME desktop: results in the overview, the question before the
# first download, the start without one, and the list behind the icon of "Get Apps".
{ pkgs, self }:

let
  gnome = import ./gnome-session.nix {
    inherit pkgs self;
    app = pkgs.gnome-calculator;
  };
  search = import ./search.nix { inherit self; };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-search-gnome";

  nodes.machine.imports = [
    gnome.module
    search.module
  ];

  testScript = ''
    ${gnome.helpers}
    from typing import Any

    RESULTS = "Main.overview.searchController._searchResults"
    PROVIDERS = f"{RESULTS}._providers"
    GET_APPS = f"{PROVIDERS}.find(p => p.appInfo?.get_name() === 'Get Apps')"
    WINDOW = "org.gnome.Calculator"


    ${search.helpers}


    def groups() -> dict:
        """What the overview shows: the name of each group and the rows in it."""
        found = shell(
            f"{PROVIDERS}.filter(p => p.display.visible).map(p => ["
            "p.appInfo?.get_name() ?? 'installed',"
            "Object.values(p.display._resultDisplays).map(d => ["
            "String(d.metaInfo?.name ?? d.app?.get_name()), String(d.metaInfo?.description)])])"
        )
        return {name: dict(rows) for name, rows in found}


    def search_for(words: str) -> dict:
        """Press Super and type. Returns the rows of "Get Apps"."""
        machine.send_key("meta_l")
        wait_for("overview", lambda: shell("Main.overview._shown && !Main.overview._animationInProgress"))
        machine.send_chars(words)
        done = f"{RESULTS}.terms.join(' ') === '{words}' && !{RESULTS}.searchInProgress"
        # The end of the search for the first letters looks like the end, too
        wait_for("results", lambda: shell(done) and "Get Apps" in groups())
        return groups()["Get Apps"]


    def focused() -> list:
        """Title and class of the window that gets the keys."""
        return shell(
            "(w => w ? [w.get_title(), w.get_wm_class()] : [])(global.display.focus_window)"
        )


    def click_on(actor: str) -> None:
        """A real click on something that the shell shows."""
        x, y = shell(
            f"(a => {{ const [x, y] = a.get_transformed_position();"
            f" return [x + a.width / 2, y + a.height / 2]; }})({actor})"
        )

        def send(events: list) -> None:
            arguments: dict[str, Any] = {"events": events}
            assert machine.qmp_client
            machine.qmp_client.send("input-send-event", arguments)

        places = [("x", round(x * 32767 / 1280)), ("y", round(y * 32767 / 800))]
        send([{"type": "abs", "data": {"axis": axis, "value": value}} for axis, value in places])
        machine.sleep(1)
        for down in [True, False]:
            send([{"type": "btn", "data": {"down": down, "button": "left"}}])


    # Soon after the login, GNOME loads its search providers again, and a search that is
    # running then loses its results. So wait until the object of this one is a new one.
    shell(f"{GET_APPS}.old = true")
    for _ in range(20):
        if not shell(f"{GET_APPS}?.old ?? false"):
            break
        machine.sleep(1)

    with subtest("The overview shows an app that is not installed"):
        assert not is_downloaded()
        rows = search_for("calculator")
        print(groups())
        seen("overview")
        assert "installed" not in groups(), groups()
        assert "GNOME Calculator" in rows and "Up to" in rows["GNOME Calculator"], rows

    with subtest("Enter opens the question, and nothing is downloaded"):
        machine.send_key("ret")
        wait_for("sign of life", lambda: focused()[:1] == ["Get Apps"])
        assert zenity("progress") and not zenity("question")
        seen("lookup")
        wait_for("question", lambda: zenity("question"), timeout=300)
        wait_for("focus", lambda: focused()[:1] == ["Get Apps"])
        seen("question")
        assert not is_downloaded() and not downloads(), downloads()

    with subtest("Enter in the question means Cancel"):
        machine.send_key("ret")
        wait_for("end of the question", lambda: not windows())
        machine.sleep(3)
        assert not is_downloaded() and not downloads() and not windows(), downloads()

    with subtest("Accepting downloads the app and opens it"):
        set_rate(200_000)
        search_for("calculator")
        machine.send_key("ret")
        wait_for("question", lambda: zenity("question"), timeout=300)
        wait_for("focus", lambda: focused()[:1] == ["Get Apps"])
        machine.sleep(1)
        machine.send_key("tab")
        machine.send_key("ret")
        wait_for("progress", lambda: zenity("progress"))
        seen("progress")
        set_rate(100_000_000)
        wait_for("app", lambda: WINDOW in windows(), timeout=300)
        wait_for("focus of the app", lambda: focused()[1:] == [WINDOW])
        seen("app")
        assert is_downloaded() and downloads()
        assert windows() == [WINDOW], windows()

    with subtest("The second start asks nothing and needs no cache"):
        machine.send_key("alt-f4")
        wait_for("closed window", lambda: not windows())
        machine.succeed("systemctl stop slow-cache")
        rows = search_for("calculator")
        seen("ready")
        assert "Ready" in rows["GNOME Calculator"], rows
        machine.send_key("ret")
        wait_for("app", windows)
        assert windows() == [WINDOW], windows()
        # Without it, the next key goes nowhere
        wait_for("focus of the app", lambda: focused()[1:] == [WINDOW])

    with subtest("The icon of Get Apps opens the list"):
        machine.send_key("alt-f4")
        wait_for("closed window", lambda: not windows())
        search_for("calculator")
        click_on(f"{GET_APPS}.display.providerInfo")
        wait_for("list", lambda: zenity("list"))
        wait_for("focus", lambda: focused()[:1] == ["Get Apps"])
        seen("list")
        machine.send_key("ret")
        wait_for("app", lambda: WINDOW in windows())
        assert not zenity("question")

    # Also GNOME has nothing to complain about, such as a window without focus
    assert not notifications(), notifications()
    machine.fail("journalctl -b -o cat | grep -F 'deferred-apps: '")
  '';
}
