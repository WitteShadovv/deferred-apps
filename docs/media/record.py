"""Play the demo in the VM and record it. Started by record.sh.

Everything that the video shows happens here, in this order. mark() notes the
time of a moment; storyboard.toml uses these names. What happens between two
shots, such as opening a terminal, is recorded too but not shown.
"""

import itertools
import json
import os
import pathlib
import signal
import sys
import time

from machine import Machine, wait_for

# Places on the screen, which is 2560x1216. The windows always open there.
START = (2350, 800)
REST = (2490, 470)
MENU_BUTTON = (130, 1175)
PINTA_IN_MENU = (1322, 650)
CANVAS = (1206, 560)
CLOSE_PINTA = (2394, 60)


def strokes(machine):
    """Draw the icon of this project: a box, its lid and an app inside."""
    machine.move(996, 620, 0.7)
    line(machine, [(996, 620), (996, 910), (1416, 910), (1416, 620)], 1.5)
    machine.move(976, 516, 0.35)
    line(machine, [(976, 516), (1392, 386)], 0.5)
    machine.key("x")  # swaps the two colours
    machine.move(1140, 640, 0.35)
    line(machine, [(1140, 640), (1112, 548), (1276, 498), (1318, 640)], 0.75)


def line(machine, points, seconds):
    """Draw along the points with rounded corners."""
    smooth = []
    for before, corner, after in zip(
        [points[0], *points], points, [*points[1:], points[-1]]
    ):
        for part in (0, 0.25, 0.5, 0.75, 1):
            begin = [c + (b - c) * 0.22 for b, c in zip(before, corner)]
            end = [c + (a - c) * 0.22 for a, c in zip(after, corner)]
            smooth.append(
                [
                    (1 - part) ** 2 * b + 2 * part * (1 - part) * c + part**2 * e
                    for b, c, e in zip(begin, corner, end)
                ]
            )
    smooth[0:4], smooth[-4:] = [points[0]], [points[-1]]
    lengths = [0]
    for (x0, y0), (x1, y1) in itertools.pairwise(smooth):
        lengths.append(lengths[-1] + ((x1 - x0) ** 2 + (y1 - y0) ** 2) ** 0.5)

    def place(part):
        way = part * lengths[-1]
        for index in range(1, len(smooth)):
            if way <= lengths[index]:
                break
        span = lengths[index] - lengths[index - 1] or 1
        inside = min(1, (way - lengths[index - 1]) / span)
        return [a + (b - a) * inside for a, b in zip(smooth[index - 1], smooth[index])]

    machine.button(True)
    time.sleep(0.05)
    machine.path(seconds, place)
    machine.button(False)


def white(pixels):
    # Three bytes of colour, and one that is not used.
    return set(pixels[0::4] + pixels[1::4] + pixels[2::4]) == {255}


def play(machine, apps):
    screen, marks, load = machine.screen, {}, {}

    def mark(name):
        marks[name] = round(screen.now(), 3)
        print(f"{marks[name]:7.2f} s  {name}", flush=True)

    def terminal():
        machine.run("xfce4-terminal >/dev/null 2>&1 &")
        wait_for("the terminal", lambda: machine.window("terminal"), 30)
        time.sleep(1.5)

    def close(name):
        machine.run(f"wmctrl -xc {name}")
        wait_for(f"{name} to close", lambda: not machine.window(name), 30)

    def finished(pattern, timeout):
        machine.run(f"while pgrep -f '{pattern}'; do sleep 0.1; done", timeout)

    def open_from_menu(turn):
        machine.move(*MENU_BUTTON)
        machine.click()
        time.sleep(0.55)
        machine.move(*PINTA_IN_MENU)
        time.sleep(0.25)
        load[turn] = round(os.getloadavg()[0], 1)
        mark(f"click-{turn}")
        machine.click()
        # The pointer stays there: Xfce shows a tiny one while an app starts.
        wait_for("Pinta", lambda: machine.window("pinta"), 300)
        mark(f"window-{turn}")
        # The empty picture is white, everything around it is not.
        wait_for("the picture", lambda: white(screen.area(*CANVAS, 40, 40)), 60)
        mark(f"ready-{turn}")

    def status(turn):
        terminal()
        time.sleep(0.5)
        mark(f"status-{turn}")
        machine.type("deferred-apps status\n")
        finished("deferred-apps status", 60)
        time.sleep(0.2)
        mark(f"status-{turn}-done")
        time.sleep(6)
        close("terminal")

    # Preparation, not recorded.
    machine.run("mousepad /etc/nixos/apps.nix >/dev/null 2>&1 &")
    wait_for("the editor", lambda: machine.window("mousepad"), 30)
    time.sleep(3)
    for _ in range(6):
        machine.key("down")
    machine.key("end")
    machine.point(*START)
    time.sleep(1)

    # The list
    time.sleep(0.5)
    mark("list")
    time.sleep(1)
    for number, app in enumerate(apps):
        machine.type(app if number == 0 else "\n" + app)
        mark(f"typed-{app}")
    time.sleep(0.4)
    machine.key("ctrl", "s")
    mark("saved")
    time.sleep(2.5)
    close("mousepad")

    # The rebuild
    terminal()
    machine.type("sudo nixos-rebuild switch")
    time.sleep(1)
    mark("rebuild")
    machine.key("ret")
    time.sleep(1.5)
    finished("nixos-rebuild", 900)
    mark("rebuilt")
    time.sleep(2.5)
    close("terminal")
    # Xfce only reads the new menu when its panel starts again.
    machine.run("xfce4-panel -r; sleep 4")
    size = machine.run(
        "for file in /run/current-system/sw/share/deferred-apps/apps.d/*; do"
        " file=$(readlink -f $file); echo ${file%/share/*}; done | xargs du -sck | tail -1"
    )

    # The menu
    mark("menu")
    machine.move(*MENU_BUTTON)
    machine.click()
    time.sleep(0.3)
    mark("menu-open")
    time.sleep(5)
    machine.key("esc")
    time.sleep(0.5)
    status("before")

    # The first launch
    machine.point(*REST)
    assert not any(machine.present(app) for app in apps)
    time.sleep(1)
    mark("open-first")
    open_from_menu("first")
    time.sleep(1.5)
    mark("draw")
    strokes(machine)
    mark("drawn")
    time.sleep(2)
    # Save the drawing, so that Pinta closes without a question.
    machine.key("ctrl", "s")
    time.sleep(2.5)
    machine.key("ctrl", "a")
    machine.type("icon.png\n")
    wait_for("Pinta to save", lambda: "icon.png - Pinta" in machine.state(), 30)
    time.sleep(1.5)

    # The second launch
    mark("close")
    machine.move(*CLOSE_PINTA, 0.7)
    machine.click()
    mark("closed")
    wait_for("Pinta to close", lambda: not machine.window("pinta"), 30)
    time.sleep(0.15)
    open_from_menu("second")
    time.sleep(3)
    close("pinta")
    machine.move(*REST)
    time.sleep(1)
    status("after")
    present = [app for app in apps if machine.present(app)]
    assert present == ["pinta"], present
    mark("end")
    return {"marks": marks, "load": load, "launchers": int(size.split()[0]) * 1024}


def main():
    # Also stop the VM and remove its files when this script is stopped.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))
    built, out = map(pathlib.Path, sys.argv[1:])
    out.mkdir(exist_ok=True)
    apps = json.loads((built / "info").read_text())["apps"]
    # The VM reads the store of this machine, so the apps must be missing here.
    for app in apps:
        if os.path.lexists(app["path"]):
            raise SystemExit(f"{app['path']} is already on this machine")

    machine = Machine((built / "vm").resolve(), out)
    try:
        machine.connect()
        time.sleep(10)
        machine.screen.record(out / "raw.mkv")
        take = play(machine, [app["name"] for app in apps])
        machine.screen.stop()
    finally:
        machine.close()
    marks = take["marks"]
    take["seconds"] = {
        turn: round(marks[f"ready-{turn}"] - marks[f"click-{turn}"], 1)
        for turn in ("first", "second")
    }
    take["size"] = machine.screen.size
    take["frames"] = machine.screen.times
    for name in ("seconds", "load", "launchers"):
        print(f"{name}: {take[name]}")
    (out / "take.json").write_text(json.dumps(take) + "\n")


main()
