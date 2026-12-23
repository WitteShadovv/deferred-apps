"""Drive the demo VM and record its screen. Started by record.sh.

The keyboard and mouse are driven through QEMU, and the frames come from QEMU
as well, so nothing inside the VM knows about the recording. Every frame keeps
the time at which it was taken: the videos play at the real speed.
"""

import json
import os
import pathlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

FPS = 12
WIDTH, HEIGHT = 1120, 700
KEYS = {" ": "spc", "/": "slash", "-": "minus", ".": "dot", "\n": "ret"}


class Qmp:
    def __init__(self, path):
        self.lock = threading.Lock()
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(path))
        self.file = self.sock.makefile("r")
        self.file.readline()
        self("qmp_capabilities")

    def __call__(self, command, **arguments):
        with self.lock:
            message = {"execute": command, "arguments": arguments}
            self.sock.sendall(json.dumps(message).encode() + b"\n")
            while True:
                reply = json.loads(self.file.readline())
                if "error" in reply:
                    raise RuntimeError(reply["error"])
                if "return" in reply:
                    return reply["return"]

    def key(self, *names):
        keys = [{"type": "qcode", "data": name} for name in names]
        self("send-key", keys=keys, **{"hold-time": 40})

    def text(self, text, delay=0.07):
        for char in text:
            if char.isupper():
                self.key("shift", char.lower())
            else:
                self.key(KEYS.get(char, char))
            time.sleep(delay)

    def move(self, x, y, steps=1, start=None):
        for step in range(1, steps + 1):
            part = step / steps
            px, py = (
                (x, y)
                if start is None
                else (
                    start[0] + (x - start[0]) * part,
                    start[1] + (y - start[1]) * part,
                )
            )
            events = [
                {
                    "type": "abs",
                    "data": {"axis": "x", "value": int(px * 32767 / WIDTH)},
                },
                {
                    "type": "abs",
                    "data": {"axis": "y", "value": int(py * 32767 / HEIGHT)},
                },
            ]
            self("input-send-event", events=events)
            time.sleep(0.02)

    def click(self):
        for down in (True, False):
            event = {"type": "btn", "data": {"down": down, "button": "left"}}
            self("input-send-event", events=[event])
            time.sleep(0.05)


class Recorder(threading.Thread):
    """Save a screenshot FPS times a second, with the time it was taken."""

    def __init__(self, qmp, directory):
        super().__init__(daemon=True)
        self.qmp, self.directory = qmp, directory
        self.frames, self.running = [], True
        self.newest = b""
        self.start_time = time.monotonic()

    def run(self):
        due = self.start_time
        while self.running:
            path = self.directory / f"{len(self.frames):05}.ppm"
            taken = time.monotonic() - self.start_time
            self.qmp("screendump", filename=str(path))
            pixels = path.read_bytes()
            # A frame that looks like the one before only takes up memory.
            if pixels == self.newest:
                path.unlink()
            else:
                self.newest = pixels
                self.frames.append((path, taken))
            due += 1 / FPS
            time.sleep(max(0, due - time.monotonic()))

    def now(self):
        return time.monotonic() - self.start_time

    def center(self):
        """Return the pixels in the middle of the newest frame."""
        pixels = self.newest[-WIDTH * HEIGHT * 3 :]
        middle = (HEIGHT // 2 * WIDTH + WIDTH // 2) * 3
        return pixels[middle - 150 : middle + 150]

    def finish(self):
        self.running = False
        self.join()


def wait_for(what, condition, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if result := condition():
            return result
        time.sleep(0.05)
    raise SystemExit(f"timed out waiting for {what}")


def main():
    # Also stop the VM and remove its files when this script is stopped.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))
    out = pathlib.Path(sys.argv[1])
    info = json.loads((out / "info").read_text())
    app, app_path = info["app"], info["appPath"]
    # The VM reads the store of this machine, so the app must be missing here.
    if os.path.lexists(app_path):
        raise SystemExit(
            f"{app_path} is already on this machine, set DEMO_APP to another app"
        )

    work = pathlib.Path(tempfile.mkdtemp(prefix="work-", dir=out))
    frames = work / "frames"
    frames.mkdir()
    # The VM keeps its own copy of the open file
    with open(out / "vm.log", "w") as log:
        vm = subprocess.Popen(
            [
                out / "vm/bin/run-demo-vm",
                "-display",
                "none",
                "-serial",
                "stdio",
                "-qmp",
                f"unix:{work}/qmp,server=on,wait=off",
            ],
            env={
                **os.environ,
                "TMPDIR": str(work),
                "USE_TMPDIR": "1",
                "NIX_DISK_IMAGE": str(work / "disk.qcow2"),
            },
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=log,
        )
    try:
        record(out, work, frames, app, app_path)
    finally:
        vm.terminate()
        vm.wait()
        shutil.rmtree(work)


def record(out, work, frames, app, app_path):
    state_file = work / "xchg/state"

    def state():
        try:
            return state_file.read_text()
        except FileNotFoundError:
            return ""

    def windows():
        return [line for line in state().splitlines() if line.startswith("0x")]

    def app_window():
        return [line for line in windows() if app.lower() in line.split()[2].lower()]

    wait_for("QEMU", (work / "qmp").exists, 60)
    qmp = Qmp(work / "qmp")
    wait_for("the desktop and cache.nixos.org", state_file.exists, 180)
    time.sleep(8)
    assert "store-path absent" in state()

    # Preparation, not recorded: open a terminal and type the command.
    qmp.move(700, 500)
    qmp.key("ctrl", "alt", "t")
    wait_for(
        "the terminal", lambda: [w for w in windows() if "terminal" in w.lower()], 30
    )
    time.sleep(2)
    qmp.text("clear\n")
    time.sleep(1)
    qmp.text(f"ls {app_path}")
    time.sleep(3)

    recorder = Recorder(qmp, frames)
    recorder.start()
    marks = {}

    def mark(name):
        marks[name] = round(recorder.now(), 2)
        print(f"{marks[name]:6} s  {name}", flush=True)

    def launch(name):
        qmp.move(70, 680, steps=20, start=(700, 500))
        qmp.click()
        time.sleep(0.6)
        qmp.text(app[:4], delay=0.1)
        time.sleep(1)
        mark(f"menu-{name}")
        time.sleep(0.2)
        qmp.key("ret")
        mark(f"enter-{name}")
        qmp.move(700, 500)
        time.sleep(0.4)
        return recorder.center()

    def wait_until_drawn(name, before, timeout):
        wait_for("the app", app_window, timeout)
        mark(f"window-{name}")
        wait_for("the app to be drawn", lambda: recorder.center() != before, 60)
        mark(f"drawn-{name}")

    time.sleep(0.3)
    qmp.key("ret")
    time.sleep(1.2)
    mark("store-path-missing")
    desktop = launch("first")
    time.sleep(1.5)
    mark("notification")
    wait_until_drawn("first", desktop, 300)
    assert "store-path present" in state()
    time.sleep(1.8)
    mark("app-open")
    qmp.key("alt", "f4")
    wait_for("the app to close", lambda: not app_window(), 30)
    time.sleep(0.2)
    desktop = launch("second")
    wait_until_drawn("second", desktop, 60)
    time.sleep(1.2)
    mark("end")
    recorder.finish()

    timings = {**marks, "app": app, "appPath": app_path}
    (out / "timings.json").write_text(json.dumps(timings, indent=2) + "\n")
    encode(out, work, recorder.frames, marks)


def encode(out, work, frames, marks):
    # The concat list gives every frame the time that really passed.
    lines = []
    for index, (path, taken) in enumerate(frames):
        following = (
            frames[index + 1][1] if index + 1 < len(frames) else marks["end"] + 1
        )
        lines += [f"file '{path}'", f"duration {following - taken:.4f}"]
    (work / "frames.txt").write_text("\n".join(lines) + "\n")

    def ffmpeg(*arguments):
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", *map(str, arguments)], check=True
        )

    source = [
        "-f",
        "concat",
        "-safe",
        "0",
        "-i",
        work / "frames.txt",
        "-map_metadata",
        "-1",
    ]
    ffmpeg(
        *source,
        "-vf",
        f"fps={FPS}",
        "-c:v",
        "libx264",
        "-preset",
        "slow",
        "-crf",
        "20",
        "-pix_fmt",
        "yuv420p",
        "-movflags",
        "+faststart",
        out / "demo.mp4",
    )
    ffmpeg(
        *source,
        "-vf",
        f"fps={FPS}",
        "-c:v",
        "libwebp_anim",
        "-quality",
        "80",
        "-compression_level",
        "6",
        "-loop",
        "1",
        out / "demo.webp",
    )
    for name, moment in {
        "launcher": "menu-first",
        "notification": "notification",
        "app": "app-open",
    }.items():
        path = [path for path, taken in frames if taken <= marks[moment]][-1]
        ffmpeg("-i", path, "-map_metadata", "-1", out / f"{name}.png")
    for name in (
        "demo.mp4",
        "demo.webp",
        "launcher.png",
        "notification.png",
        "app.png",
    ):
        print(f"{(out / name).stat().st_size:9} bytes  {out / name}")


main()
