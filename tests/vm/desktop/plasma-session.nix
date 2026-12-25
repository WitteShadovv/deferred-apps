# A real KDE Plasma desktop for the tests, with helpers to see and do what a user does.
#
# Everything happens as for a user: with the keyboard and the mouse, and what counts is
# the text on the screen. KWin says which windows and popups there are.
{
  pkgs,
  self,
  app,
}:

let
  inherit (pkgs) kdePackages;

  common = import ./common.nix { inherit pkgs self app; };
in
{
  module = {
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

  # Python for the test script. It ends when the desktop is there.
  helpers = ''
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
        """Is there one popup, with all of this in it?"""
        shown = text(POPUPS)
        return all(part in shown for part in parts) and popups() == 1


    def start_from_menu() -> None:
        machine.send_key("meta_l")
        wait_for("menu", lambda: "Search" in text(MENU))
        machine.send_chars(APP)
        # From the description in the desktop entry
        wait_for("entry in the menu", lambda: "scientific" in text(FIRST_RESULT))
        machine.send_key("ret")
        wait_for("closed menu", lambda: "scientific" not in text(FIRST_RESULT))


    def click(x: int, y: int) -> None:
        def send(events: list) -> None:
            arguments: dict[str, Any] = {"events": events}
            assert machine.qmp_client
            machine.qmp_client.send("input-send-event", arguments)

        def move(x: int, y: int) -> None:
            places = [("x", round(x * 32767 / 1280)), ("y", round(y * 32767 / 800))]
            send([{"type": "abs", "data": {"axis": axis, "value": value}} for axis, value in places])
            machine.sleep(1)

        move(x, y)
        for down in [True, False]:
            send([{"type": "btn", "data": {"down": down, "button": "left"}}])
        # A popup stays as long as the pointer is on it
        move(300, 300)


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
  '';
}
