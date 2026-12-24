# A real app on a real GNOME desktop: click in the menu, notifications, Stop, the window.
#
# GNOME Shell is asked through its own JavaScript what it shows. That needs its unsafe
# mode, as in the GNOME test of nixpkgs. Everything else is as on a computer.
{ pkgs, self }:

let
  common = import ./common.nix {
    inherit pkgs self;
    app = pkgs.gnome-calculator;
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-gnome";

  nodes.machine = {
    imports = [ common.module ];

    services = {
      displayManager.gdm.enable = true;
      desktopManager.gnome.enable = true;
      # Without them, the calculator is not installed
      gnome.core-apps.enable = false;
    };
    # Covers the screen after the first login
    environment.gnome.excludePackages = [ pkgs.gnome-tour ];

    systemd.user.services."org.gnome.Shell@" = {
      # The one of the session. Otherwise the launchers do not find Nix.
      enableDefaultPath = false;
      serviceConfig.ExecStart = [
        ""
        "${pkgs.gnome-shell}/bin/gnome-shell --unsafe-mode"
      ];
    };
  };

  testScript = ''
    import ast
    import json

    ${common.helpers}

    ENTRY = f"Shell.AppSystem.get_default().lookup_app('{APP}.desktop')"


    def shell(script: str):
        """The value of an expression in GNOME Shell."""
        out = machine.succeed(
            as_alice(
                "gdbus call --session -d org.gnome.Shell -o /org/gnome/Shell "
                f"-m org.gnome.Shell.Eval {shlex.quote(script)}"
            )
        ).strip()
        assert out.startswith("(true, "), f"{script}: {out}"
        value = ast.literal_eval(out.removeprefix("(true, ").removesuffix(")"))
        return json.loads(value) if value else None


    def notifications() -> list:
        """What the shell has, and if it is on the screen as a popup."""
        return shell(
            "Main.messageTray.getSources().flatMap(s => s.notifications).map(n => ({"
            "title: n.title, body: n.body, urgency: n.urgency,"
            "actions: n.actions.map(a => a.label ?? a._label),"
            "popup: Main.messageTray._notification === n && Main.messageTray._banner !== null}))"
        )


    def wait_for(what: str, condition, timeout: int = 60):
        result = None

        def check(_last: bool) -> bool:
            nonlocal result
            result = condition()
            return bool(result)

        try:
            retry(check, timeout_seconds=timeout)
        except Exception:
            machine.screenshot("failed")
            print(notifications())
            raise AssertionError(f"not seen: {what}") from None
        return result


    def click() -> None:
        # GNOME ignores clicks on an app that is starting. Without a window, it waits 15
        # seconds for one.
        wait_for(
            "end of the start",
            lambda: shell(f"{ENTRY}.state !== Shell.AppState.STARTING"),
        )
        shell(f"{ENTRY}.activate()")


    def find(title: str):
        return next((n for n in notifications() if title in n["title"]), None)


    def move_mouse() -> None:
        """GNOME leaves a popup on the screen until somebody is there to see it."""
        machine.send_monitor_command("mouse_move 7 5")
        machine.send_monitor_command("mouse_move -7 -5")


    def popup(title: str):
        """The notification with this title, if it is on the screen."""
        move_mouse()
        found = find(title)
        return found if found and found["popup"] else None


    def windows() -> list:
        return shell("global.get_window_actors().map(a => a.meta_window.get_wm_class())")


    def close_all() -> None:
        shell("Main.messageTray.getSources().forEach(s => s.destroy())")


    def launchers() -> str:
        # The brackets keep pgrep from finding the shell that runs it
        return machine.execute("pgrep -f libexec/[d]eferred-")[1].strip()


    machine.wait_for_unit("display-manager.service")
    machine.wait_for_file("/run/user/1000/wayland-0")
    machine.wait_until_succeeds(
        as_alice("gdbus call --session -d org.gnome.Shell -o /org/gnome/Shell "
                 "-m org.gnome.Shell.Eval Main.layoutManager._startingUp") + " | grep false"
    )
    # A locked screen shows no popups
    machine.succeed(
        as_alice("gsettings set org.gnome.desktop.session idle-delay 0"),
        as_alice("gsettings set org.gnome.desktop.screensaver lock-enabled false"),
    )
    shell("Main.overview.hide()")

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
