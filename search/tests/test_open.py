"""Tests of open.py and main.py, with a fake `run`. The window is the real one.

A robot reads the window and presses its buttons, see robot.py. The windows need a
display, such as Xvfb. Tests of the window alone are in test_window.py.

Run with: xvfb-run python3 -m unittest discover -s search/tests
"""

import contextlib
import faulthandler
import io
import json
import os
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "tests")]

import open as opener
import robot
import run
import test_run

import search

try:
    opener.load_window().check_display()
    WHY = None
except OSError as error:
    WHY = str(error)
needs_window = unittest.skipIf(WHY, WHY)

# Writes events, sleeps, and notes a SIGTERM. $FAKE/run and $FAKE/run-yes (with
# consent) are programs for it: a JSON list of events, numbers (seconds), {"exit": N} and
# "deaf" for a process that ignores SIGTERM from then on, "slow" for one that needs a
# second to stop, or "quiet" for one that closes its output as run.py does before it
# becomes the app
RUN = """\
import json, os, signal, sys, time
from pathlib import Path
fake = Path(os.environ["FAKE"])
arguments = sys.argv[1:]
with open(fake / "runs", "a") as log:
    log.write(json.dumps(arguments) + "\\n")
delay = 0
def stopped(*_):
    time.sleep(delay)
    (fake / "stopped").touch()
    os._exit(143)
signal.signal(signal.SIGTERM, stopped)
for step in json.loads((fake / ("run-yes" if "--accept" in arguments else "run")).read_text()):
    if isinstance(step, (int, float)):
        time.sleep(step)
    elif step == "deaf":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    elif step == "slow":
        delay = 1
    elif step == "quiet":
        os.close(1)
    elif "exit" in step:
        os._exit(step["exit"])
    else:
        print(json.dumps(step), flush=True)
        if step["event"] == "starting":
            signal.signal(signal.SIGTERM, signal.SIG_DFL)
(fake / "app").touch()
"""

TOO_LONG = 300  # seconds for one test; the slowest needs about ten

OUTPATH = f"/nix/store/{'x' * 32}-kdenlive-26.1"
PLAN = {
    "event": "plan",
    "name": "kdenlive",
    "version": "26.1",
    "description": "Free <video> editor & more",
    "homepage": "https://kdenlive.org/en/",
    "unfree": False,
    "download_bytes": 123_400_000,
    "unpacked_bytes": 456_000_000,
    "will_build": False,
    "nixpkgs": "abc123",
    "outpath": OUTPATH,
}
INDEX = {
    "kdePackages.kdenlive": test_run.entry(
        "Kdenlive", generic="Video Editor", size_upto=500_000_000
    ),
    "gimp": test_run.entry("GIMP", generic="Image Editor", size_upto=None),
}


class Case(unittest.TestCase):
    """open.py in this process, with the program below instead of run.py."""

    def setUp(self):
        # A window that waits for ever says where, and does not hold up the other checks
        faulthandler.dump_traceback_later(TOO_LONG, exit=True)
        self.addCleanup(faulthandler.cancel_dump_traceback_later)
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.fake = Path(temporary.name)
        (self.fake / "fake_run.py").write_text(RUN)

        def patch(owner, name, value):
            change = mock.patch.object(owner, name, value)
            change.start()
            self.addCleanup(change.stop)

        def command(*arguments):
            return [sys.executable, str(self.fake / "fake_run.py"), *arguments]

        patch(search, "_index", INDEX)
        patch(run, "_stop_pipe", None)
        # The computer that runs the tests may have flatnix
        patch(run.sandbox, "is_used", lambda: False)
        patch(opener, "run_command", command)
        patch(opener, "SHOW_AFTER", 0.1)
        patch(opener, "EARLY_EXIT", 0.5)
        # The next window looks at the environment of this test
        patch(opener, "_window", None)
        patch(opener, "_environment", None)
        for number in run.STOP_SIGNALS:
            self.addCleanup(signal.signal, number, signal.getsignal(number))
        self.addCleanup(signal.set_wakeup_fd, -1)
        self.addCleanup(robot.install(opener, self.fake))
        home = {
            "FAKE": str(self.fake),
            "HOME": str(self.fake),
            "XDG_RUNTIME_DIR": str(self.fake),
        }
        environment = mock.patch.dict(os.environ, home)
        environment.start()
        self.addCleanup(environment.stop)
        for name in ("XDG_STATE_HOME", "XDG_DATA_HOME", "DEFERRED_APPS_NIXPKGS"):
            os.environ.pop(name, None)

    def accepted(self, attribute="kdePackages.kdenlive"):
        """The user has said yes to this app before."""
        app = {"outpath": OUTPATH, "program": "kdenlive", "unfree": False}
        run.write_json(run.state_directory("accepted", f"{attribute}.json"), app)

    def program(self, name, *steps):
        (self.fake / name).write_text(json.dumps(steps))

    def answers(self, **answers):
        (self.fake / "answers").write_text(json.dumps(answers))

    def lines(self, name):
        file = self.fake / name
        return (
            [json.loads(line) for line in file.read_text().splitlines()]
            if file.exists()
            else []
        )

    def read(self, name):
        file = self.fake / name
        return file.read_text().strip() if file.exists() else ""

    def states(self):
        """The states that the window has shown, each change once."""
        states = [window["state"] for window in self.lines("windows")]
        before = [None, *states]
        return [now for now, last in zip(states, before, strict=False) if now != last]

    def windows(self):
        """The same without those that a fast computer skips."""
        found = []
        for state in self.states():
            if state not in ("lookup", "cancelling", *found[-1:]):
                found.append(state)
        return found

    def texts(self, state):
        """Everything that was to read in this state."""
        windows = [w for w in self.lines("windows") if w["state"] == state]
        return [text for window in windows for text in window["texts"]]

    def start(self, attribute="kdePackages.kdenlive"):
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            status = opener.open_app(attribute)
        self.errors = errors.getvalue()
        self.assertNotIn("Traceback", self.errors)
        return status

    def pick(self, words=""):
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            status = opener.pick(words)
        self.errors = errors.getvalue()
        self.assertNotIn("Traceback", self.errors)
        return status

    def exists(self, name):
        return (self.fake / name).exists()

    def processes(self):
        """What is left of the work."""
        found = []
        for file in Path("/proc").glob("[0-9]*/cmdline"):
            with contextlib.suppress(OSError):
                if f"{self.fake}/fake_run.py".encode() in file.read_bytes():
                    found.append(file.parent.name)
        return found


@needs_window
class OpenTest(Case):
    # New apps

    def test_asks_then_downloads_then_starts(self):
        self.program("run", {"event": "lookup"}, 0.1, PLAN, {"exit": 10})
        self.program(
            "run-yes",
            PLAN,
            {"event": "progress", "percent": 40, "text": "Down\\loading\n<b>"},
            0.2,
            {"event": "progress", "percent": 100, "text": ""},
            0.2,
            {"event": "starting"},
        )
        self.assertEqual(self.start(), 0)
        self.assertTrue(self.exists("app"))
        self.assertEqual(
            self.lines("runs"),
            [["kdePackages.kdenlive"], ["kdePackages.kdenlive", "--accept", OUTPATH]],
        )
        self.assertEqual(self.windows(), ["question", "progress"])
        question = self.texts("question")
        for text in (
            "Kdenlive",
            "Free <video> editor & more",
            "123 MB",
            "456 MB",
            "Open source",
            "kdePackages.kdenlive 26.1",
            "kdenlive.org",
            "nixpkgs abc123",
        ):
            self.assertIn(text, question)
        self.assertIn("Down\\loading <b> · 40%", self.texts("progress"))

    def test_no_download_without_consent(self):
        self.program("run", PLAN, {"exit": 10})
        for answer in ("close", "escape"):
            with self.subTest(answer):
                self.answers(question=answer)
                self.assertEqual(self.start(), 130)
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]] * 2)

    def test_changed_plan_is_asked_for_again(self):
        other = OUTPATH.replace("x" * 32, "y" * 32)
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", {**PLAN, "outpath": other}, {"exit": 10})
        self.answers(question=["accept", "accept", "close"])
        self.assertEqual(self.start(), 130)
        self.assertEqual(
            [r[1:] for r in self.lines("runs")][1:],
            [["--accept", OUTPATH], ["--accept", other]],
        )
        self.assertTrue(any("has changed" in text for text in self.texts("question")))

    def test_answers_that_make_no_sense(self):
        for events in (
            [{**PLAN, "outpath": "/nix/store/x; rm"}, {"exit": 10}],
            [{"event": "plan"}, {"exit": 10}],
            [{"exit": 10}],
        ):
            with self.subTest(events):
                self.program("run", *events)
                self.assertEqual(self.start(), 1)
        self.assertNotIn("question", self.windows())

    def test_unusual_values_in_events(self):
        odd = {"version": 3, "description": ["x"], "homepage": 7, "nixpkgs": None}
        self.program("run", {**PLAN, **odd, "download_bytes": "many"}, {"exit": 10})
        steps = [
            {"event": "progress", "percent": p} for p in ("9", None, -5, 1e99, True)
        ]
        self.program(
            "run-yes", {"event": "progress"}, *steps, 0.1, {"event": "starting"}
        )
        self.assertEqual(self.start(), 0)
        self.assertIn("Size unknown", self.texts("question"))

    def test_output_that_is_not_json(self):
        (self.fake / "noise.py").write_text(
            "import json, sys\n"
            "sys.stdout.buffer.write(b'x' * 3_000_000)\n"
            "sys.stdout.buffer.write(b'\\n\\xff\\x00\\n{\\n[]\\n7\\n' + b'[' * 90_000 + b'\\n')\n"
            f"print(json.dumps({PLAN!r}))\n"
            "sys.exit(10)\n"
        )
        command = [sys.executable, str(self.fake / "noise.py")]
        self.answers(question="close")
        with mock.patch.object(opener, "run_command", lambda *_: command):
            self.assertEqual(self.start(), 130)
        self.assertIn("question", self.windows())

    # Apps that are already here

    def test_ready_app_starts_without_a_window(self):
        self.accepted()
        opener.SHOW_AFTER = 5
        self.program("run", {"event": "starting"})
        self.assertEqual(self.start(), 0)
        self.assertIsNone(opener._window)  # GTK was not even loaded
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])

    def test_large_output_of_the_app_does_not_block_it(self):
        noise = {"event": "noise", "text": "x" * 60_000}
        self.program("run", {"event": "starting"}, 0.1, *[noise] * 10)
        for accepted in (False, True):  # with the window and without
            with self.subTest(accepted):
                self.assertEqual(self.start(), 0)
                self.assertTrue(self.exists("app"))
                (self.fake / "app").unlink()
                self.accepted()

    def test_the_app_goes_on_without_this_process(self):
        self.program("run", {"event": "starting"}, 0.2, "quiet", 4)
        for accepted in (False, True):  # with the window and without
            with self.subTest(accepted):
                began = time.monotonic()
                self.assertEqual(self.start(), 0)
                self.assertLess(time.monotonic() - began, 3)
                self.assertFalse(self.exists("app"))
                self.assertNotIn("error", self.windows())
                self.assertNotIn("could not be started", self.errors)
                while not self.exists("app"):
                    time.sleep(0.05)
                (self.fake / "app").unlink()
                self.accepted()

    def test_accepted_app_on_disk_starts_after_a_new_lookup(self):
        # nixpkgs has changed, but there is nothing to download
        self.accepted()
        self.program("run", {"event": "lookup"}, 1, {"event": "starting"})
        self.assertEqual(self.start(), 0)
        self.assertEqual(self.states(), ["lookup"])
        self.assertTrue(self.exists("app"))

    # Cancel

    def test_cancel_stops_the_download_and_asks_again(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 20, {"event": "starting"})
        self.answers(question=["accept", "close"], progress="press Cancel")
        self.assertEqual(self.start(), 130)
        self.assertEqual(self.processes(), [])
        self.assertFalse(self.exists("app"))
        self.assertEqual(self.windows(), ["question", "progress", "question"])

    def test_closing_the_window_stops_the_work(self):
        self.program("run-yes", PLAN, 60)
        for state in ("lookup", "progress"):
            with self.subTest(state):
                self.program(
                    "run", PLAN, *([60] if state == "lookup" else [{"exit": 10}])
                )
                self.answers(**{state: "close"})
                began = time.monotonic()
                self.assertEqual(self.start(), 130)
                self.assertLess(time.monotonic() - began, 20)
                self.assertEqual(self.processes(), [])

    def test_escape_does_not_end_a_download(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 1, {"event": "starting"})
        self.answers(progress="escape")
        self.assertEqual(self.start(), 0)
        self.assertFalse(self.exists("stopped"))

    def test_stop_leaves_a_started_app_alone(self):
        self.program("run", {"event": "starting"}, 1)
        work = opener.Run("kdePackages.kdenlive")
        while not run.wait_for([work.descriptor]):
            pass
        time.sleep(0.1)
        self.assertFalse(work.started)  # not read yet, as with a late Cancel
        self.assertFalse(work.stop())
        self.assertEqual(work.process.wait(), 0)
        work.close()
        self.assertTrue(self.exists("app"))

    def deaf(self, *steps):
        """A run that no longer hears a SIGTERM."""
        opener.STOP_TIMEOUT = 1
        self.addCleanup(setattr, opener, "STOP_TIMEOUT", 15.0)
        self.program("run", "deaf", {"event": "lookup"}, *steps)
        work = opener.Run("kdePackages.kdenlive")
        self.addCleanup(work.close)
        while not work.pending:
            run.wait_for([work.descriptor])
            work.read()
        return work

    def test_app_that_starts_in_spite_of_a_cancel_stays_open(self):
        work = self.deaf(0.5, {"event": "starting"}, 2)
        self.assertFalse(work.stop())
        self.assertEqual(work.process.wait(), 0)
        self.assertTrue(self.exists("app"))

    def test_a_process_that_does_not_stop_is_killed(self):
        work = self.deaf(60, {"event": "starting"})
        self.assertTrue(work.stop())
        self.assertEqual(work.process.returncode, -signal.SIGKILL)

    def test_a_deaf_process_does_not_outlive_the_window(self):
        self.deaf(60).stop()
        self.answers(lookup="close")
        self.assertEqual(self.start(), 130)
        self.assertEqual(self.states(), ["lookup"])

    def test_stop_when_the_process_has_just_ended(self):
        self.program("run", PLAN, {"exit": 10})
        work = opener.Run("kdePackages.kdenlive")
        os.waitid(os.P_PID, work.process.pid, os.WEXITED | os.WNOWAIT)
        # poll() has not noticed the end yet, send_signal() does
        with mock.patch.object(work.process, "poll", side_effect=[None]):
            work.process.send_signal = lambda number: work.process.wait()
            self.assertTrue(work.stop())
        self.assertEqual(work.pending[-1]["event"], "plan")
        work.close()

    def test_sigterm_stops_the_download(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 20)
        timer = threading.Timer(2.5, os.kill, (os.getpid(), signal.SIGTERM))
        timer.start()
        self.assertEqual(self.start(), 143)
        self.assertEqual(self.windows()[-1], "progress")
        self.assertTrue(self.exists("stopped"))

    def test_nohup(self):
        """The window does not close with the terminal."""
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 3, {"event": "starting"})
        timer = threading.Timer(1.5, os.kill, (os.getpid(), signal.SIGHUP))
        timer.start()
        self.assertEqual(self.start(), 0)
        timer.join()
        self.assertFalse(self.exists("stopped"))

    def test_sigterm_leaves_a_started_app_alone(self):
        opener.EARLY_EXIT = 10
        self.program("run", {"event": "starting"}, 2)
        for accepted in (False, True):  # with the window and without
            with self.subTest(accepted):
                timer = threading.Timer(1.5, os.kill, (os.getpid(), signal.SIGTERM))
                timer.start()
                self.assertEqual(self.start(), 0)
                while not self.exists("app"):
                    time.sleep(0.05)
                timer.join()
                (self.fake / "app").unlink()
                self.accepted()

    # Errors

    def test_error_is_shown_with_details_on_request(self):
        error = {
            "event": "error",
            "code": "offline",
            "message": "No network.",
            "details": "the log",
        }
        self.program("run", {"event": "lookup"}, error, {"exit": 1})
        self.assertEqual(self.start(), 1)
        self.assertIn("No network.", self.texts("error"))
        self.assertIn("Details", self.texts("error"))
        self.assertNotIn("the log", self.texts("error"))
        self.assertIn("No network.\nthe log", self.errors)

    def test_error_is_shown_without_a_terminal(self):
        # The terminal was closed, or its log is on a full disk
        error = {"event": "error", "code": "offline", "message": "No network."}
        self.program("run", {"event": "lookup"}, error, {"exit": 1})
        reader, writer = os.pipe()
        os.close(reader)
        for number in (writer, os.open("/dev/full", os.O_WRONLY)):
            (self.fake / "windows").unlink(missing_ok=True)
            stream = open(number, "w", buffering=1)  # noqa: SIM115
            # Without the message the window would wait forever
            timer = threading.Timer(10, os.kill, (os.getpid(), signal.SIGTERM))
            timer.start()
            with contextlib.redirect_stderr(stream):
                status = opener.open_app("gimp")
            timer.cancel()
            with contextlib.suppress(OSError):
                stream.close()
            self.assertEqual(status, 1)
            self.assertIn("No network.", self.texts("error"))

    def test_the_end_of_an_older_process_does_not_hide_an_error(self):
        error = {"event": "error", "code": "offline", "message": "No network."}
        self.program("run", "slow", {"event": "lookup"}, 0.3, error, {"exit": 1})
        self.answers(
            list=["pick gimp", "pick gimp", "close"],
            lookup=["back", None],
            error="wait 2 then close",
        )
        self.assertEqual(self.pick(), 1)
        self.assertEqual(self.states(), [*["list", "lookup"] * 2, "error"])

    def test_a_mistake_during_the_lookup_can_be_read(self):
        self.program("run", "slow", {"event": "lookup"}, 30)
        self.answers(error=["wait 2 then press Try Again then close", "close"])
        with (
            contextlib.redirect_stderr(io.StringIO()),
            mock.patch.object(opener.Session, "on_events", side_effect=TypeError("oh")),
            mock.patch.object(opener, "Run", side_effect=opener.Run) as started,
        ):
            self.assertEqual(opener.open_app("gimp"), 1)
        self.assertIn("Something went wrong in this window.", self.texts("error"))
        self.assertEqual(started.call_count, 2)
        self.assertEqual(self.processes(), [])

    def test_files_that_cannot_be_written_are_an_error_in_the_window(self):
        (self.fake / "deferred-apps").write_text("not a directory")
        self.assertEqual(self.start(), 1)
        self.assertIn("Kdenlive could not be started.", self.texts("error"))
        self.assertIn("deferred-apps", self.errors)
        (self.fake / "windows").unlink()
        self.answers(list=["pick gimp", "close"], error="back")
        self.assertEqual(self.pick(), 130)
        self.assertEqual(self.states(), ["list", "error", "list"])
        self.assertIn("GIMP could not be started.", self.texts("error"))
        self.assertEqual(self.lines("runs"), [])

    def test_try_again_after_the_files_can_be_written(self):
        self.program("run", PLAN, {"exit": 10})
        self.answers(error="press Try Again", question="close")
        real, calls = opener.take_lock, []

        def take_lock(attribute):
            calls.append(attribute)
            if len(calls) == 1:
                raise PermissionError(13, "Permission denied")
            return real(attribute)

        with mock.patch.object(opener, "take_lock", take_lock):
            self.assertEqual(self.start(), 130)
        self.assertEqual(calls, ["kdePackages.kdenlive"] * 2)
        self.assertEqual(self.windows(), ["error", "question"])

    def test_process_that_cannot_be_started(self):
        with mock.patch.object(opener, "run_command", lambda *_: ["/nowhere/x"]):
            self.assertEqual(self.start(), 1)
        self.assertIn("Kdenlive could not be started.", self.texts("error"))
        self.assertIn("/nowhere/x", self.errors)

    def test_try_again(self):
        self.program("run", PLAN, {"exit": 10})
        error = {"event": "error", "code": "offline", "message": "No network."}
        self.program("run-yes", PLAN, error, {"exit": 1})
        self.answers(error=["press Try Again", "close"])
        self.assertEqual(self.start(), 1)
        # What was accepted stays accepted, but only that
        runs = [arguments[1:] for arguments in self.lines("runs")]
        self.assertEqual(runs, [[], ["--accept", OUTPATH], ["--accept", OUTPATH]])

    def test_try_again_on_a_busy_computer(self):
        # The second error is there before the robot has looked at the window again
        real = opener.Session.begin

        def begin(session, *work):
            real(session, *work)
            time.sleep(1)

        with mock.patch.object(opener.Session, "begin", begin):
            self.test_try_again()

    def test_needed_setting_is_shown_without_a_click(self):
        error = {"message": "Needs a change.", "details": "Add:\n\na.b = true;"}
        for code in ("needs-module", "flatnix"):
            with self.subTest(code):
                event = {"event": "error", "code": code, **error}
                self.program("run", event, {"exit": 1})
                self.assertEqual(self.start(), 1)
                texts = self.texts("error")
                self.assertIn("Needs a change.", texts)
                self.assertIn("Add:\n\na.b = true;", texts)
                self.assertIn("Copy", texts)
                self.assertNotIn("Try Again", texts)
                (self.fake / "windows").unlink()

    def test_no_directory_for_the_sandboxes(self):
        # The window has to open, because a click has no other place for the error
        error = {"event": "error", "code": "failed", "message": "No directory."}
        self.program("run", error, {"exit": 1})
        self.accepted()
        with (
            mock.patch.object(run.sandbox, "is_used", lambda: True),
            mock.patch.object(run.sandbox, "directories", lambda: ["/nowhere/x"]),
        ):
            for start in (self.start, self.pick):
                with self.subTest(start.__name__):
                    self.answers(list=["pick kdePackages.kdenlive", "close"])
                    self.assertEqual(start(), 1)
                    self.assertIn("No directory.", self.texts("error"))
                    (self.fake / "windows").unlink()

    def test_sandbox_is_named_before_the_download(self):
        box = {"app_id": None, "tools_bytes": 0}
        self.program("run", {**PLAN, "sandbox": box}, {"exit": 10})
        self.answers(question="close")
        self.assertEqual(self.start(), 130)
        text = "Runs in the sandbox of flatnix, without internet, sound or access to your files."
        self.assertIn(text, self.texts("question"))

    def test_cancelled_is_no_error(self):
        self.program(
            "run", {"event": "error", "code": "cancelled", "message": "Stopped."}
        )
        self.assertEqual(self.start(), 130)
        self.assertNotIn("error", self.windows())

    def test_silent_end_is_an_error(self):
        self.program("run", {"exit": 3})
        self.assertEqual(self.start(), 1)
        self.assertIn("Kdenlive could not be started.", self.texts("error"))

    def test_app_that_fails_at_once_is_reported(self):
        self.program("run", {"event": "starting"}, {"exit": 1})
        for accepted in (False, True):  # with the window and without
            with self.subTest(accepted):
                self.assertEqual(self.start(), 1)
                text = "Kdenlive stopped right after it was started."
                self.assertIn(text, self.texts("error"))
                (self.fake / "windows").unlink()
                self.accepted()

    def test_only_apps_of_the_index(self):
        for attribute in (
            "hello",
            "--expr",
            "a;b",
            "../x",
            "/nix/store/x",
            "kdePackages.kdenlive\n",
        ):
            with self.subTest(attribute):
                self.assertEqual(self.start(attribute), 1)
                self.assertIn("not in the list of apps", self.errors)
        self.assertEqual(self.lines("runs"), [])
        self.assertEqual(self.windows(), ["list"])

    def test_without_a_display(self):
        with mock.patch.dict(os.environ, {"DISPLAY": "", "WAYLAND_DISPLAY": ""}):
            self.assertEqual(self.start(), 1)
            self.assertIn("deferred-apps run", self.errors)
            self.assertEqual(self.pick(), 1)
            self.assertIn("deferred-apps search", self.errors)
        self.assertEqual(self.lines("runs"), [])
        self.assertEqual(self.lines("windows"), [])

    def test_display_that_does_not_answer(self):
        self.program("run", PLAN, 60)
        code = (
            f"import sys; sys.path.insert(0, {str(HERE)!r})\n"
            "import open as opener\n"
            f"opener.run_command = lambda *_: {opener.run_command('gimp')!r}\n"
            "sys.exit(opener.open_app('gimp'))\n"
        )
        done = subprocess.run(
            [sys.executable, "-c", code],
            check=False,
            env={**os.environ, "DISPLAY": ":54321", "WAYLAND_DISPLAY": ""},
            capture_output=True,
            text=True,
            timeout=test_run.WAIT,
        )
        self.assertEqual(done.returncode, 1, done.stderr)
        self.assertIn("deferred-apps: cannot show a window", done.stderr)
        self.assertNotIn("Traceback", done.stderr)
        self.assertTrue(self.exists("stopped"))

    def test_a_killed_window_takes_the_work_with_it(self):
        # With the real run.py, and a lookup that does not end
        (self.fake / "real_run.py").write_text(
            f"import sys; sys.path.insert(0, {str(HERE)!r})\n"
            "import run\n"
            "run.search.FLATNIX_SYSTEM_FILE = '/nowhere'\n"
            "sys.exit(run.main(['gimp', '--events']))\n"
        )
        code = (
            f"import sys; sys.path.insert(0, {str(HERE)!r})\n"
            "import open as opener, signal\n"
            f"command = [sys.executable, {str(self.fake / 'real_run.py')!r}]\n"
            "opener.run_command = lambda *_: command\n"
            "print(opener.Run('gimp').process.pid, flush=True)\n"
            "signal.pause()\n"
        )
        (self.fake / "nix-instantiate").write_text(
            f"#!{sys.executable}\nimport os, time\n"
            f"open({str(self.fake / 'nix-pid')!r}, 'w').write(str(os.getpid()))\n"
            "time.sleep(60)\n"
        )
        (self.fake / "nix-instantiate").chmod(0o755)
        (self.fake / "default.nix").touch()
        environment = {
            **os.environ,
            "PATH": f"{self.fake}:{os.environ['PATH']}",
            "DEFERRED_APPS_NIXPKGS": str(self.fake),
        }
        process = subprocess.Popen(
            [sys.executable, "-c", code],
            stdout=subprocess.PIPE,
            text=True,
            env=environment,
        )
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        work = os.pidfd_open(int(process.stdout.readline()))
        self.addCleanup(os.close, work)
        deadline = time.monotonic() + test_run.WAIT
        while not (pid := self.read("nix-pid")) and time.monotonic() < deadline:
            time.sleep(0.05)
        nix = os.pidfd_open(int(pid))
        self.addCleanup(os.close, nix)
        process.kill()
        for descriptor in (work, nix):
            self.assertTrue(select.select([descriptor], [], [], 15)[0])

    def test_mistakes_in_this_program_do_not_end_in_silence(self):
        self.program("run", PLAN, {"exit": 10})
        self.answers(error="close")
        with (
            contextlib.redirect_stderr(io.StringIO()) as errors,
            mock.patch.object(opener.Session, "on_plan", side_effect=TypeError("oh")),
        ):
            self.assertEqual(opener.open_app("gimp"), 1)
        self.assertIn("Something went wrong in this window.", self.texts("error"))
        self.assertIn("Traceback", errors.getvalue())

    def test_no_commands_for_the_terminal(self):
        error = {
            "event": "error",
            "code": "failed",
            "message": "Bad\x1b[2J.",
            "details": "\x1b]0;TITLE\x07\x1b[31mred\x1b[0m\nsecond \u202eline",
        }
        self.program("run", error, {"exit": 1})
        self.assertEqual(self.start(), 1)
        for character in "\x1b\x07\u202e":
            self.assertNotIn(character, self.errors)
            self.assertNotIn(character, "".join(self.texts("error")))
        self.assertIn("red\nsecond", self.errors)

    # Picking twice

    def test_second_pick_does_nothing(self):
        lock = opener.take_lock("kdePackages.kdenlive")
        self.addCleanup(os.close, lock)
        self.assertEqual(self.start(), 0)
        self.answers(list="pick kdePackages.kdenlive then close")
        self.assertEqual(self.pick(), 130)
        self.assertEqual(self.lines("runs"), [])
        self.assertEqual(self.windows(), ["list"])

    def test_lock_without_a_runtime_directory(self):
        # Another user could hold a lock in /tmp
        del os.environ["XDG_RUNTIME_DIR"]
        os.environ["XDG_STATE_HOME"] = str(self.fake / "state")
        os.close(opener.take_lock("kdePackages.kdenlive"))
        self.assertEqual(len(list((self.fake / "state").rglob("open-*.lock"))), 1)

    # The list

    def test_from_the_list_to_the_app(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, {"event": "starting"})
        self.answers(list="pick gimp")
        self.assertEqual(self.pick("image editor"), 0)
        self.assertEqual(self.lines("runs")[0], ["gimp"])
        self.assertEqual(self.windows(), ["list", "question", "progress"])

    def test_enter_opens_the_first_result(self):
        self.program("run", PLAN, {"exit": 10})
        self.answers(list="enter then type video then enter", question="close")
        self.assertEqual(self.pick(), 130)
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])

    def test_back_to_the_list_and_to_another_app(self):
        self.program("run", {"event": "lookup"}, 60)
        self.answers(
            list=["pick gimp", "pick kdePackages.kdenlive", "pick gimp", "close"],
            lookup=["back", "escape", "back"],
        )
        self.assertEqual(self.pick(), 130)
        self.assertEqual(self.states(), ["list", "lookup"] * 3 + ["list"])

    def test_ready_app_starts_from_the_list(self):
        self.accepted("gimp")
        opener.SHOW_AFTER = 5
        self.program("run", {"event": "starting"})
        self.answers(list="pick gimp")
        self.assertEqual(self.pick(), 0)
        self.assertEqual(self.windows(), ["list"])
        self.assertTrue(self.exists("app"))


@needs_window
class WithRunTest(test_run.Case):
    """open.py together with the real run.py. Only Nix and the user are stand-ins."""

    def setUp(self):
        super().setUp()
        self.write(
            "open-driver.py",
            "import os, sys\n"
            "base = os.environ['FAKE_BASE']\n"
            f"sys.path[:0] = [{str(HERE)!r}, {str(HERE / 'tests')!r}]\n"
            "import open as opener, robot, run\n"
            "run.STORE_DIR = base + '/store'\n"
            "run.search.INDEX = base + '/index.json'\n"
            "opener.EARLY_EXIT = 0.5\n"
            "opener.run_command = lambda *arguments: [\n"
            f"    sys.executable, base + '/driver.py', {str(HERE)!r},"
            " *arguments, '--events']\n"
            "robot.install(opener, base)\n"
            "accept = opener.Session.accept\n"
            "def change_and_accept(session):\n"
            "    if os.path.exists(base + '/next'):\n"
            "        os.replace(base + '/next', base + '/scenario.json')\n"
            "        os.replace(base + '/registry', base + '/conf/registry.json')\n"
            "    accept(session)\n"
            "opener.Session.accept = change_and_accept\n"
            "sys.exit(opener.open_app(sys.argv[1]))\n",
        )
        self.environment |= {
            "XDG_RUNTIME_DIR": self.base,
            "DISPLAY": os.environ.get("DISPLAY", ""),
            "GTK_THEME": "Adwaita:dark",  # the window ignores it, the app may not
            "LC_ALL": "C.UTF-8",  # Python sets LC_CTYPE without it
        }

    def open(self):
        self.write_json("scenario.json", self.scenario)
        done = subprocess.run(
            [sys.executable, self.path("open-driver.py"), "viewer"],
            check=False,
            env=self.environment,
            capture_output=True,
            text=True,
            timeout=test_run.WAIT,
        )
        self.assertNotIn("Traceback", done.stderr)
        return done.returncode

    def questions(self):
        """How often the window asked. The log has several lines for one question."""
        states = [
            json.loads(line)["state"] for line in self.read("windows").splitlines()
        ]
        return sum(
            state == "question" != last
            for state, last in zip(states, [None, *states], strict=False)
        )

    def test_accept_then_start_again(self):
        self.assertEqual((self.open(), self.questions()), (0, 1))
        self.assertEqual((self.open(), self.questions()), (0, 1))
        self.assertEqual(self.read("started"), "viewer 1\n" * 2)

    def test_the_app_gets_the_environment_of_the_user(self):
        self.write("answers", json.dumps({"question": "accept"}))
        app = f"{self.ready_made}/bin/viewer"
        self.write(app, "#!/bin/sh\nenv -0 >$FAKE_BASE/app-environment\n", 0o755)
        self.assertEqual((self.open(), self.questions()), (0, 1))
        found = self.read("app-environment").split("\0")
        found = dict(line.split("=", 1) for line in found if line)
        # The shell sets these itself
        for name in ("PWD", "SHLVL", "_", "OLDPWD"):
            found.pop(name, None)
        self.maxDiff = None
        self.assertEqual(found, self.environment)

    def test_changed_package_is_asked_for(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app("other-thing", version="9")
        os.rename(self.ready_made, self.outpath)
        self.write("answers", json.dumps({"question": "close"}))
        self.assertEqual((self.open(), self.questions()), (130, 1))
        self.assertEqual(self.read("started"), "")

    def test_package_that_changes_during_the_question(self):
        first, registry = self.scenario, self.read("conf/registry.json")
        self.scenario = {}
        self.app(version="2")
        self.write_json("next", self.scenario)
        self.new_nixpkgs("b")
        os.replace(self.path("conf/registry.json"), self.path("registry"))
        self.write("conf/registry.json", registry)
        self.scenario = first
        self.assertEqual((self.open(), self.questions()), (0, 2))
        self.assertEqual(self.read("started"), "viewer 2\n")


class CommandTest(unittest.TestCase):
    """main.py, together with fake copies of the other modules."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.home = Path(temporary.name)
        source = (HERE / "main.py").read_text()
        (self.home / "main.py").write_text(
            source.replace('ICONS = ""', 'ICONS = "/icons"')
        )
        fake = "import os\ndef main(arguments):\n    print(NAME, arguments, 'DEFERRED_APPS_SEARCH_ICONS' in os.environ)\n    return 10\n"
        for name in ("run", "search"):
            (self.home / f"{name}.py").write_text(fake.replace("NAME", repr(name)))

    def command(self, *arguments):
        result = subprocess.run(
            [sys.executable, "-I", self.home / "main.py", *arguments],
            check=False,
            env={
                k: v for k, v in os.environ.items() if k != "DEFERRED_APPS_SEARCH_ICONS"
            },
            capture_output=True,
            text=True,
        )
        return result.returncode, result.stdout

    def test_search(self):
        expected = (10, "search ['--json', '--', '-x', 'editor'] True\n")
        self.assertEqual(
            self.command("search", "--json", "--", "-x", "editor"), expected
        )

    def test_run_does_not_pass_the_icons_to_the_app(self):
        self.assertEqual(
            self.command("run", "gimp", "--yes"), (10, "run ['gimp', '--yes'] False\n")
        )

    def test_usage(self):
        self.assertEqual(self.command("--help")[0], 0)
        self.assertEqual(self.command("open", "--help")[0], 0)
        for arguments in ([], ["open", "a", "b"], ["remove", "gimp"]):
            with self.subTest(arguments):
                self.assertEqual(self.command(*arguments), (2, ""))


if __name__ == "__main__":
    unittest.main()
