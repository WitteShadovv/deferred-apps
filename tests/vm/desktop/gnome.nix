# A real app on a real GNOME desktop: click in the menu, notifications, Stop, the window.
{ pkgs, self }:

let
  gnome = import ./gnome-session.nix {
    inherit pkgs self;
    app = pkgs.gnome-calculator;
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-gnome";

  nodes.machine = gnome.module;

  testScript = ''
    ${gnome.helpers}
    with subtest("The app is in the menu, but not in the machine"):
        assert not is_downloaded()
        assert shell(f"{ENTRY} !== null && {ENTRY}.app_info.should_show()")

    with subtest("A click shows a popup with the progress"):
        set_rate(15_000)
        click()
        wait_for("popup", lambda: popup("Starting"))
        wait_for("progress", lambda: (n := popup("Starting")) and "% done" in n["body"])
        machine.screenshot("progress")

    with subtest("A second click brings the Stop button to the screen"):
        click()
        answer = wait_for("answer", lambda: popup("Still downloading"))
        assert answer["actions"] == ["Stop"], answer
        machine.screenshot("second-click")

    with subtest("Stop ends the download"):
        assert not is_downloaded()
        shell(
            "Main.messageTray.getSources().flatMap(s => s.notifications)"
            ".find(n => n.title.includes('Still downloading')).actions[0].activate()"
        )
        wait_for("end of the launcher", lambda: not launchers())
        assert not is_downloaded() and not windows()

    with subtest("The next click downloads the app and opens its window"):
        close_all()
        set_rate(100_000_000)
        click()
        wait_for("window", windows, timeout=300)
        assert is_downloaded()
        machine.sleep(3)
        machine.screenshot("window")
        assert len(windows()) == 1, windows()
        # Its icon in the dock is the one of the launcher
        app = shell(
            "Shell.WindowTracker.get_default().get_window_app("
            "global.get_window_actors()[0].meta_window).get_id()"
        )
        assert app == f"{APP}.desktop", app

    with subtest("Later it starts without the cache and without a popup"):
        machine.succeed("pkill gnome-calculat")
        wait_for("closed window", lambda: not windows())
        machine.succeed("systemctl stop slow-cache")
        close_all()
        click()
        wait_for("window", windows, timeout=120)
        assert not notifications(), notifications()
  '';
}
