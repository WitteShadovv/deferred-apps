# A real app on a real KDE Plasma desktop: the menu, notifications, Stop, the window.
#
# Everything happens as for a user: with the keyboard and the mouse, and what counts is
# the text on the screen. KWin says which windows and popups there are.
{ pkgs, self }:

let
  inherit (pkgs) kdePackages;

  common = import ./common.nix {
    inherit pkgs self;
    app = kdePackages.kcalc;
  };
in
pkgs.testers.runNixOSTest {
  name = "deferred-apps-plasma";
  enableOCR = true;

  nodes.machine = {
    imports = [ common.module ];

    # Everything that Plasma runs without, to keep the test small
    environment.plasma6.excludePackages = with kdePackages; [
      ark
      baloo-widgets
      dolphin
      dolphin-plugins
      elisa
      ffmpegthumbs
      gwenview
      kate
      khelpcenter
      konsole
      krdp
      ktexteditor
      okular
      plasma-browser-integration
      plasma-keyboard
      plasma-workspace-wallpapers
      qtvirtualkeyboard
      spectacle
      union
    ];
    programs.kde-pim.enable = false;
    powerManagement.enable = false; # keeps the screen on
    services = {
      displayManager.plasma-login-manager.enable = true;
      desktopManager.plasma6 = {
        enable = true;
        enableQt5Integration = false;
      };
      fwupd.enable = false;
      geoclue2.enable = false;
      orca.enable = false;
      pipewire.enable = false;
      power-profiles-daemon.enable = false;
    };

    # The password would end the test after 5 minutes
    environment.etc."xdg/kscreenlockerrc".text = ''
      [Daemon]
      Autolock=false
      LockOnResume=false
    '';
  };

  testScript = ''
    import datetime
    import json
    import subprocess
    from typing import Any

    ${common.helpers}

    MINUTE = datetime.timedelta(minutes=1)
    # Parts of the screen: x, y, width and height
    MENU = (0, 220, 680, 520)
    FIRST_RESULT = (55, 306, 600, 44)
    POPUPS = (880, 260, 400, 480)
    PANEL = (0, 750, 1280, 50)
    scripts = 0


    def screen(area: tuple, *options: str) -> bytes:
        """The pixels in a part of the screen, changed by ImageMagick."""
        x, y, width, height = area
        with machine._managed_screenshot() as picture:
            return subprocess.run(
                ["magick", str(picture), "-crop", f"{width}x{height}+{x}+{y}", "+repage", *options],
                capture_output=True,
                check=True,
            ).stdout


    def words(area: tuple) -> list:
        """The words in a part of the screen, each with the place of its center."""
        x, y, _, _ = area
        image = screen(area, "-resize", "300%", "ppm:-")
        table = subprocess.run(
            ["tesseract", "-", "-", "--psm", "11", "tsv"], input=image, capture_output=True, check=True
        ).stdout.decode()
        found = []
        for line in table.splitlines()[1:]:
            fields = line.split("\t")
            if len(fields) > 11 and fields[11].strip():
                left, top, w, h = (int(field) for field in fields[6:10])
                found.append((fields[11], x + (left + w // 2) // 3, y + (top + h // 2) // 3))
        return found


    def text(area: tuple) -> str:
        return " ".join(word for word, _, _ in words(area))


    def windows() -> list:
        """What KWin has. Popups and the menu are windows, too."""
        global scripts
        scripts += 1
        tag = f"windows-{scripts}"
        script = (
            f"print('{tag} ' + JSON.stringify(workspace.windowList().map(w => ("
            "{id: w.desktopFileName, popup: w.notification, app: w.normalWindow,"
            " x: w.x, y: w.y, width: w.width, height: w.height}))))"
        )
        kwin = "busctl --user call org.kde.KWin /Scripting"
        machine.succeed(f"echo {shlex.quote(script)} > /tmp/{tag}.js")
        number = machine.succeed(
            as_alice(f"{kwin} org.kde.kwin.Scripting loadScript ss /tmp/{tag}.js {tag}")
        ).split()[-1]
        machine.succeed(as_alice(f"{kwin}/Script{number} org.kde.kwin.Script run"))
        line = machine.wait_until_succeeds(f"journalctl -b -o cat | grep -F '{tag} '", timeout=MINUTE)
        return json.loads(line.strip().split(f"{tag} ", 1)[1])


    def app_windows() -> list:
        return [w["id"] for w in windows() if w["app"]]


    def popups() -> int:
        return len([w for w in windows() if w["popup"]])


    def wait_for(what: str, condition, timeout: datetime.timedelta = MINUTE) -> None:
        try:
            retry(lambda _: bool(condition()), timeout=timeout)
        except Exception:
            machine.screenshot("failed")
            print(windows(), text(POPUPS))
            raise AssertionError(f"not seen: {what}") from None


    def popup(*parts: str) -> bool:
        """Is there one popup, with all of this in it? Reading takes seconds on a slow machine, and
        some popups close after 5. So read only if there is one."""
        if popups() != 1:
            return False
        shown = text(POPUPS)
        return all(part in shown for part in parts)


    def other_windows() -> int:
        """The desktop, the panel and the menu, if it is open."""
        return len([w for w in windows() if not w["popup"] and not w["app"]])


    def start_from_menu() -> None:
        before = other_windows()
        machine.send_key("meta_l")
        wait_for("menu", lambda: "Search" in text(MENU))
        assert other_windows() > before
        machine.send_chars(APP)
        # From the description in the desktop entry
        wait_for("entry in the menu", lambda: "scientific" in text(FIRST_RESULT))
        machine.send_key("ret")
        # Without reading the screen. That would take too long for what comes next.
        wait_for("closed menu", lambda: other_windows() == before)


    def send_mouse(events: list) -> None:
        arguments: dict[str, Any] = {"events": events}
        assert machine.qmp_client
        machine.qmp_client.send("input-send-event", arguments)


    def move(x: int, y: int) -> None:
        places = [("x", round(x * 32767 / 1280)), ("y", round(y * 32767 / 800))]
        send_mouse([{"type": "abs", "data": {"axis": axis, "value": value}} for axis, value in places])
        machine.sleep(1)


    def press() -> None:
        for down in [True, False]:
            send_mouse([{"type": "btn", "data": {"down": down, "button": "left"}}])
        # A popup stays as long as the pointer is on it
        move(300, 300)


    def click(x: int, y: int) -> None:
        move(x, y)
        press()


    def find_stop() -> tuple | None:
        """Where is the Stop button of the answer to a second click?"""
        found = words(POPUPS)
        if "Still downloading" not in " ".join(word for word, _, _ in found):
            return None
        return next(((x, y) for word, x, y in found if word == "Stop"), None)


    def click_stop() -> bool:
        """Click the app again and then Stop. False if this was too slow: the answer closes after
        5 seconds without the pointer on it. After 10, the progress is back and moves the button."""
        seen: list = []
        start_from_menu()
        wait_for("answer", lambda: seen.append(find_stop()) or seen[-1])
        move(*seen[-1])
        # The pointer covers the word on the button
        if "Still downloading" in text(POPUPS) and popups() == 1:
            press()
            return True
        move(300, 300)
        return False


    def panel_shows_icon() -> bool:
        """Is the icon of the launcher, a plain #c50, in the task bar?"""
        return screen(PANEL, "-depth", "8", "rgb:-").count(b"\xcc\x55\x00") > 500


    def launchers() -> str:
        # The brackets keep pgrep from finding the shell that runs it
        return machine.execute("pgrep -f libexec/[d]eferred-")[1].strip()


    machine.wait_until_succeeds("pgrep plasmashell")
    machine.wait_until_succeeds(as_alice("busctl --user status org.kde.KWin"))
    wait_for(
        "panel",
        lambda: any(w["y"] > 700 and w["height"] < 100 for w in windows()),
        timeout=5 * MINUTE,
    )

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
        wait_for("answer that stays", click_stop, timeout=5 * MINUTE)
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
