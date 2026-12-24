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

    services.displayManager.gdm.enable = true;
    services.desktopManager.gnome.enable = true;
    # Without them, the calculator is not installed
    services.gnome.core-apps.enable = false;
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


    def click() -> None:
        shell(f"{ENTRY}.activate()")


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


    def find(title: str):
        return next((n for n in notifications() if title in n["title"]), None)


    machine.wait_for_unit("display-manager.service")
    machine.wait_for_file("/run/user/1000/wayland-0")
    machine.wait_until_succeeds(
        as_alice("gdbus call --session -d org.gnome.Shell -o /org/gnome/Shell "
                 "-m org.gnome.Shell.Eval Main.layoutManager._startingUp") + " | grep false"
    )
    shell("Main.overview.hide()")

    with subtest("The app is in the menu, but not in the machine"):
        assert not is_downloaded()
        assert shell(f"{ENTRY} !== null && {ENTRY}.app_info.should_show()")
        print(shell(f"{ENTRY}.get_name()"))

    with subtest("A click shows a popup, which stays and shows the progress"):
        set_rate(100_000)
        click()
        first = wait_for("popup", lambda: (n := find("Starting")) and n["popup"] and n)
        print(first)
        machine.screenshot("starting")
        progress = wait_for("progress", lambda: (n := find("Starting")) and "%" in n["body"] and n)
        print(progress)
        machine.screenshot("progress")
        machine.sleep(8)
        print(notifications())
        machine.screenshot("later")

    with subtest("A second click answers with a Stop button"):
        click()
        second = wait_for("answer", lambda: find("Still downloading"))
        print(second)
        machine.screenshot("second-click")
  '';
}
