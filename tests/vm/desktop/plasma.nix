# A real app on a real KDE Plasma desktop: the menu, notifications, Stop, the window.
{ pkgs, self }:

let
  plasma = import ./plasma-session.nix {
    inherit pkgs self;
    app = pkgs.kdePackages.kcalc;
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-plasma";
  enableOCR = true;

  nodes.machine = plasma.module;

  testScript = ''
    ${plasma.helpers}
    with subtest("The app is in the menu, but not in the machine"):
        assert not is_downloaded()
        # One percent takes longer than a popup stays by default
        set_rate(700)
        start_from_menu()

    with subtest("The popup stays without progress, and a failure gets one, too"):
        wait_for("popup", lambda: popup("Starting Kcalc", "Download size"))
        machine.sleep(12)
        assert popup("Starting Kcalc"), text(POPUPS)
        machine.succeed("systemctl stop slow-cache")
        wait_for("failure", lambda: popup("Failed to start"))
        machine.screenshot("failure")
        wait_for("end of the popup", lambda: popups() == 0)

    with subtest("A second click brings the Stop button to the screen"):
        machine.succeed("systemctl start slow-cache")
        machine.wait_for_open_port(8080, "127.0.0.1")
        set_rate(9_000)
        start_from_menu()
        wait_for("progress", lambda: popup("Starting Kcalc", "% done"))
        machine.screenshot("progress")
        start_from_menu()
        wait_for("answer", lambda: popup("Still downloading", "Stop"))
        machine.screenshot("second-click")
        wait_for("progress after the answer", lambda: popup("Starting Kcalc", "% done"))

    with subtest("Stop ends the download"):
        start_from_menu()
        wait_for("answer", lambda: popup("Still downloading", "Stop"))
        click(*next((x, y) for word, x, y in words(POPUPS) if word == "Stop"))
        wait_for("end of the launcher", lambda: not launchers())
        wait_for("end of the popup", lambda: popups() == 0)
        assert not is_downloaded() and not app_windows()

    with subtest("A popup that the user closes stays closed, but a failure gets a new one"):
        start_from_menu()
        wait_for("progress", lambda: popup("Starting Kcalc", "% done"))
        place = next(w for w in windows() if w["popup"])
        click(round(place["x"] + place["width"]) - 15, round(place["y"]) + 15)
        wait_for("end of the popup", lambda: popups() == 0)
        # Several updates later
        for _ in range(5):
            machine.sleep(3)
            assert popups() == 0, text(POPUPS)
        assert launchers()
        machine.succeed("systemctl stop slow-cache")
        wait_for("failure", lambda: popup("Failed to start"))
        machine.succeed("systemctl start slow-cache")
        machine.wait_for_open_port(8080, "127.0.0.1")
        wait_for("end of the popup", lambda: popups() == 0)

    with subtest("The next click downloads the app and opens its window"):
        set_rate(100_000_000)
        start_from_menu()
        wait_for("window", app_windows, timeout=5 * MINUTE)
        assert is_downloaded()
        wait_for("icon of the launcher in the task bar", panel_shows_icon)
        wait_for("end of the popup", lambda: popups() == 0)
        machine.screenshot("window")
        assert app_windows() == ["org.kde.kcalc"], windows()

    with subtest("Later it starts without the cache and without a popup"):
        machine.succeed("pkill -f [0-9]/bin/kcalc")
        wait_for("closed window", lambda: not app_windows())
        machine.succeed("systemctl stop slow-cache")
        start_from_menu()
        wait_for("window", app_windows)
        assert popups() == 0, text(POPUPS)
  '';
}
