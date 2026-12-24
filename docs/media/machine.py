"""The demo VM: its screen, its mouse and its keyboard. Used by record.py.

Everything goes through QEMU, so nothing inside the VM knows about the
recording. The screen is read over VNC on a local socket, which sends only what
changed. It is written to a lossless video as it comes in, and the time of every
frame is kept: the edit knows how long everything really took.
"""

import json
import math
import os
import pathlib
import random
import shutil
import socket
import struct
import subprocess
import tempfile
import threading
import time

KEYS = {
    " ": ("spc",),
    "/": ("slash",),
    "-": ("minus",),
    ".": ("dot",),
    "\n": ("ret",),
}


def wait_for(what, condition, timeout, interval=0.02):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if result := condition():
            return result
        time.sleep(interval)
    raise SystemExit(f"timed out waiting for {what}")


class Qmp:
    """The control socket of QEMU."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(path))
        self.file = self.sock.makefile("r")
        self.file.readline()
        self("qmp_capabilities")

    def __call__(self, command, **arguments):
        message = {"execute": command, "arguments": arguments}
        self.sock.sendall(json.dumps(message).encode() + b"\n")
        while True:
            reply = json.loads(self.file.readline())
            if "error" in reply:
                raise RuntimeError(reply["error"])
            if "return" in reply:
                return reply["return"]


class Screen(threading.Thread):
    """Keep a copy of the screen, and record it between start and stop."""

    def __init__(self, path):
        super().__init__(daemon=True)
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(path))
        self.stream = self.sock.makefile("rb", buffering=1 << 20)
        self.stream.read(12)
        self.sock.sendall(b"RFB 003.008\n")
        self.stream.read(self.stream.read(1)[0])
        self.sock.sendall(b"\x01")  # no password on a private socket
        self.stream.read(4)
        self.sock.sendall(b"\x01")
        self.size = struct.unpack(">HH", self.stream.read(4))
        self.stream.read(16)
        self.stream.read(struct.unpack(">I", self.stream.read(4))[0])
        self.sock.sendall(
            struct.pack(">BxxxBBBBHHHBBBxxx", 0, 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
        )
        # Raw pixels, and tell us when the size changes.
        self.sock.sendall(struct.pack(">BxHii", 2, 2, 0, -223))
        self.pixels = bytearray(self.size[0] * self.size[1] * 4)
        self.lock = threading.Lock()
        self.encoder = None
        self.times = []
        self.start()

    def request(self, incremental=True):
        self.sock.sendall(struct.pack(">BBHHHH", 3, incremental, 0, 0, *self.size))

    def run(self):
        self.request(incremental=False)
        while kind := self.stream.read(1):
            if kind == b"\x00":
                self.update()
                self.request()
            elif kind == b"\x03":  # clipboard
                self.stream.read(3)
                self.stream.read(struct.unpack(">I", self.stream.read(4))[0])
            elif kind == b"\x01":  # colours
                _, count = struct.unpack(">xHH", self.stream.read(5))
                self.stream.read(6 * count)

    def update(self):
        count = struct.unpack(">xH", self.stream.read(3))[0]
        with self.lock:
            changed = False
            for _ in range(count):
                x, y, w, h, encoding = struct.unpack(">HHHHi", self.stream.read(12))
                if encoding == -223:
                    self.size = (w, h)
                    self.pixels = bytearray(w * h * 4)
                    self.request(incremental=False)
                    continue
                data = memoryview(self.stream.read(w * h * 4))
                stride = self.size[0] * 4
                for row in range(h):
                    offset = (y + row) * stride + x * 4
                    self.pixels[offset : offset + w * 4] = data[
                        row * w * 4 : (row + 1) * w * 4
                    ]
                changed = True
            if changed and self.encoder:
                self.keep()

    def keep(self):
        self.times.append(round(self.now(), 4))
        self.encoder.stdin.write(self.pixels)

    def now(self):
        return time.monotonic() - self.zero

    def record(self, path):
        with self.lock:
            self.zero = time.monotonic()
            self.times = []
            self.encoder = subprocess.Popen(
                ["ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgr0"]
                + ["-s", f"{self.size[0]}x{self.size[1]}", "-r", "30", "-i", "-"]
                + ["-c:v", "libx264rgb", "-preset", "ultrafast", "-crf", "0"]
                + ["-g", "60", "-threads", "4", str(path)],
                stdin=subprocess.PIPE,
            )
            self.keep()

    def stop(self):
        with self.lock:
            self.keep()
            encoder, self.encoder = self.encoder, None
        encoder.stdin.close()
        if encoder.wait():
            raise SystemExit("the recording could not be written")

    def area(self, x, y, w, h):
        """The pixels of a part of the screen, to see whether it changed."""
        stride = self.size[0] * 4
        with self.lock:
            return b"".join(
                bytes(self.pixels[row * stride + x * 4 : row * stride + (x + w) * 4])
                for row in range(y, y + h, 4)
            )


class Machine:
    def __init__(self, vm, directory):
        self.work = pathlib.Path(tempfile.mkdtemp(prefix="work-", dir=directory))
        log = (directory / "vm.log").open("w")
        self.process = subprocess.Popen(
            [vm / "bin/run-demo-vm", "-display", "none", "-serial", "stdio"]
            + ["-qmp", f"unix:{self.work}/qmp,server=on,wait=off"]
            + ["-vnc", f"unix:{self.work}/vnc"],
            env={
                **os.environ,
                "TMPDIR": str(self.work),
                "USE_TMPDIR": "1",
                "NIX_DISK_IMAGE": str(self.work / "disk.qcow2"),
            },
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=log,
        )
        self.shared = self.work / "xchg"
        self.at = (1280, 608)
        self.random = random.Random(7)

    def connect(self):
        wait_for("QEMU", (self.work / "vnc").exists, 60)
        time.sleep(0.5)
        self.qmp = Qmp(self.work / "qmp")
        wait_for("the desktop and cache.nixos.org", (self.shared / "state").exists, 180)
        self.screen = Screen(self.work / "vnc")

    def close(self):
        self.process.terminate()
        self.process.wait()
        shutil.rmtree(self.work)

    # What the observer in the VM reports, see vm.nix.

    def state(self):
        try:
            return (self.shared / "state").read_text()
        except FileNotFoundError:
            return ""

    def present(self, app):
        return f"present {app}" in self.state().splitlines()

    def window(self, name):
        """The place and size of a window: x, y, width and height."""
        for line in self.state().splitlines():
            fields = line.split(None, 8)
            if line.startswith("0x") and name in fields[6].lower():
                return tuple(int(field) for field in fields[2:6])
        return None

    def run(self, script, timeout=60):
        """Run a script in the VM, for preparations that are not recorded."""
        (self.shared / "run.new").write_text(script)
        (self.shared / "run.new").rename(self.shared / "run")
        time.sleep(0.2)
        wait_for(
            "a preparation",
            lambda: (
                not (self.shared / "run").exists()
                and not (self.shared / "running").exists()
            ),
            timeout,
        )
        return (self.shared / "run.log").read_text()

    # Input

    def key(self, *names):
        keys = [{"type": "qcode", "data": name} for name in names]
        self.qmp("send-key", keys=keys, **{"hold-time": 40})

    def type(self, text, pace=0.085):
        """Type like a person: not every key takes the same time."""
        for char in text:
            self.key(*KEYS.get(char, (char,)))
            time.sleep(pace * self.random.uniform(0.6, 1.5))

    def point(self, x, y):
        width, height = self.screen.size
        events = [
            {"type": "abs", "data": {"axis": "x", "value": round(x * 32767 / width)}},
            {"type": "abs", "data": {"axis": "y", "value": round(y * 32767 / height)}},
        ]
        self.qmp("input-send-event", events=events)
        self.at = (x, y)

    def path(self, seconds, place):
        """Follow place(0) to place(1), slowly at both ends."""
        start = time.monotonic()
        part = 0
        while part < 1:
            part = min(1, (time.monotonic() - start) / seconds)
            self.point(*place(part**3 * (10 - 15 * part + 6 * part**2)))
            time.sleep(0.012)

    def move(self, x, y, seconds=None):
        """Move the pointer there in a slight curve."""
        x0, y0 = self.at
        distance = math.hypot(x - x0, y - y0)
        if seconds is None:
            seconds = 0.35 + distance / 2600

        def place(part):
            bend = math.sin(math.pi * part) * 0.06
            return (
                x0 + (x - x0) * part - (y - y0) * bend,
                y0 + (y - y0) * part + (x - x0) * bend,
            )

        self.path(seconds, place)

    def button(self, down):
        event = {"type": "btn", "data": {"down": down, "button": "left"}}
        self.qmp("input-send-event", events=[event])

    def click(self):
        self.button(True)
        time.sleep(0.07)
        self.button(False)
