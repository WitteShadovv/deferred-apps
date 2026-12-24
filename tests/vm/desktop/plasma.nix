# A real app on a real KDE Plasma desktop: click in the menu, the popup, the window.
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

    ${common.helpers}

    MINUTE = datetime.timedelta(minutes=1)


    def windows() -> list:
        """What KWin shows. Popups are windows, too."""
        windows.calls += 1
        tag = f"windows-{windows.calls}"
        script = (
            f"print('{tag} ' + JSON.stringify(workspace.windowList().map(w => ("
            "{id: w.desktopFileName, popup: w.notification, normal: w.normalWindow, y: w.y, height: w.height}))))"
        )
        machine.succeed(f"echo {shlex.quote(script)} > /tmp/{tag}.js")
        number = machine.succeed(
            as_alice(
                "busctl --user call org.kde.KWin /Scripting org.kde.kwin.Scripting "
                f"loadScript ss /tmp/{tag}.js {tag}"
            )
        ).split()[-1]
        machine.succeed(
            as_alice(f"busctl --user call org.kde.KWin /Scripting/Script{number} org.kde.kwin.Script run")
        )
        line = machine.wait_until_succeeds(f"journalctl -b -o cat | grep -F '{tag} '", timeout=MINUTE)
        return json.loads(line.strip().split(f"{tag} ", 1)[1])


    windows.calls = 0


    def app_windows() -> list:
        return [w for w in windows() if w["normal"]]


    def has_popup() -> bool:
        return any(w["popup"] for w in windows())


    def panel_shows_icon() -> bool:
        """Is the icon of the launcher, a plain #c50, in the task bar?"""
        with machine._managed_screenshot() as path:
            data = path.read_bytes()
        panel = data[-1280 * 50 * 3 :]
        return panel.count(b"\xcc\x55\x00") > 500


    def click_in_menu() -> None:
        machine.send_key("meta_l")
        machine.wait_for_text("Search", timeout=MINUTE)
        machine.send_chars("kcalc")
        # The description, which comes from the desktop entry
        machine.wait_for_text("scientific", timeout=MINUTE)
        machine.screenshot("menu")
        machine.send_key("ret")


    machine.wait_until_succeeds("pgrep plasmashell")
    # The clock in the panel is the last thing to appear
    machine.wait_for_text("[0-9]:[0-9][0-9] [AP]M", timeout=5 * MINUTE)

    with subtest("The app is in the menu, but not in the machine"):
        assert not is_downloaded()
        set_rate(20_000)  # about a minute
        click_in_menu()

    with subtest("A popup shows the progress and stays"):
        machine.wait_for_text("Starting Kcalc", timeout=MINUTE)
        machine.wait_for_text("[1-4][0-9]% done", timeout=MINUTE)
        assert has_popup()
        machine.screenshot("progress")
        machine.wait_for_text("[6-9][0-9]% done", timeout=2 * MINUTE)
        assert has_popup()
        assert app_windows() == []

    with subtest("The window opens once, with the icon of the launcher"):
        machine.wait_until_succeeds(f"nix-store --check-validity {APP_PATH}", timeout=2 * MINUTE)
        retry(lambda _: len(app_windows()) == 1, timeout=MINUTE)
        assert [w["id"] for w in app_windows()] == ["org.kde.kcalc"]
        retry(lambda _: panel_shows_icon(), timeout=MINUTE)
        machine.screenshot("window")
  '';
}
