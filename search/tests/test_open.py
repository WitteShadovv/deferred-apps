"""Tests of open.py, window.py and main.py, with a fake zenity and a fake `run`.

Run with: python3 -m unittest discover -s search/tests
"""

import contextlib
import importlib.util
import io
import json
import os
import re
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(HERE), str(HERE / "tests")]

import test_run

# Writes its arguments to $FAKE/windows and behaves as $FAKE/<kind> says
ZENITY = """\
import json, os, sys, time
from pathlib import Path
fake = Path(os.environ["FAKE"])
kind = sys.argv[2].removeprefix("--")
if (fake / "no-display").exists():
    sys.exit("(zenity:1): Gtk-WARNING **: 01:02:03.004: Failed to open display")
if (fake / "crash").exists():
    os.kill(os.getpid(), 9)
with open(fake / "windows", "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\\n")
if kind == "progress":
    if (fake / "cancel").exists():
        time.sleep(0.2)
        sys.exit(int((fake / "cancel").read_text() or 1))
    for line in sys.stdin:
        with open(fake / "progress", "a") as log:
            log.write(line)
    sys.exit(0)
if (fake / "stay").exists():
    time.sleep(60)
answers = fake / kind
if answers.exists():
    status, _, output = answers.read_text().partition(" ")
    if status == "1":
        # As the real one does
        status = os.environ.get("ZENITY_CANCEL", os.environ.get("DIALOG_CANCEL", status))
    print(output)
    sys.exit(int(status))
sys.exit(0)
"""

# Writes events, sleeps, and notes a SIGTERM. $FAKE/run and $FAKE/run-yes (with
# consent) are programs for it: a JSON list of events, numbers (seconds), {"exit": N} and
# "deaf" for a process that ignores SIGTERM from then on
RUN = """\
import json, os, signal, sys, time
from pathlib import Path
fake = Path(os.environ["FAKE"])
arguments = sys.argv[1:]
with open(fake / "runs", "a") as log:
    log.write(json.dumps(arguments) + "\\n")
def stopped(*_):
    (fake / "stopped").touch()
    os._exit(143)
signal.signal(signal.SIGTERM, stopped)
for step in json.loads((fake / ("run-yes" if "--accept" in arguments else "run")).read_text()):
    if isinstance(step, (int, float)):
        time.sleep(step)
    elif step == "deaf":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    elif "exit" in step:
        os._exit(step["exit"])
    else:
        print(json.dumps(step), flush=True)
        if step["event"] == "starting":
            signal.signal(signal.SIGTERM, signal.SIG_DFL)
(fake / "app").touch()
"""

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
    "outpath": "/nix/store/x-kdenlive",
}
ENTRY = {"name": "Kdenlive"}


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, HERE / file)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module  # dataclasses need it
    spec.loader.exec_module(module)
    return module


class OpenTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.fake = Path(temporary.name)

        modules = mock.patch.dict(sys.modules)
        modules.start()
        self.addCleanup(modules.stop)
        search = types.ModuleType("search")
        search.load_index = lambda: {"kdePackages.kdenlive": dict(ENTRY)}
        search.rank = lambda words, index: []
        search.icon = lambda attribute: None
        sys.modules["search"] = search
        run = load("run", "run.py")
        # The computer that runs the tests may have flatnix
        no_flatnix = mock.patch.object(run.sandbox, "is_used", lambda: False)
        no_flatnix.start()
        self.addCleanup(no_flatnix.stop)
        for number in run.STOP_SIGNALS:
            self.addCleanup(signal.signal, number, signal.getsignal(number))
        self.addCleanup(signal.set_wakeup_fd, -1)
        self.window = load("window", "window.py")
        self.open = load("search_open", "open.py")

        zenity = self.fake / "zenity"
        zenity.write_text(f"#!{sys.executable}\n{ZENITY}")
        zenity.chmod(0o755)
        (self.fake / "fake_run.py").write_text(RUN)
        self.window.ZENITY = str(zenity)
        self.open.SHOW_AFTER = 0
        self.open.EARLY_EXIT = 0.5
        self.open.run_command = lambda *arguments: [
            sys.executable,
            str(self.fake / "fake_run.py"),
            *arguments,
        ]
        environment = mock.patch.dict(
            os.environ,
            {
                "FAKE": str(self.fake),
                "XDG_RUNTIME_DIR": str(self.fake),
                "WAYLAND_DISPLAY": "none",
            },
        )
        environment.start()
        self.addCleanup(environment.stop)

    def program(self, name, *steps):
        (self.fake / name).write_text(json.dumps(steps))

    def answer(self, kind, status, output=""):
        (self.fake / kind).write_text(f"{status} {output}")

    def lines(self, name):
        file = self.fake / name
        return (
            [json.loads(line) for line in file.read_text().splitlines()]
            if file.exists()
            else []
        )

    def windows(self, kind):
        return [window for window in self.lines("windows") if window[1] == f"--{kind}"]

    def start(self, attribute="kdePackages.kdenlive"):
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            status = self.open.open_app(attribute)
        self.errors = errors.getvalue()
        return status

    def exists(self, name):
        return (self.fake / name).exists()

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
            [
                ["kdePackages.kdenlive"],
                ["kdePackages.kdenlive", "--accept", PLAN["outpath"]],
            ],
        )
        (question,) = self.windows("question")
        text = next(item for item in question if item.startswith("--text="))
        self.assertIn("Free &lt;video&gt; editor &amp; more", text)
        self.assertIn("Download: 123 MB, needs 456 MB on disk", text)
        self.assertIn("kdePackages.kdenlive · kdenlive 26.1 · kdenlive.org", text)
        self.assertIn("--default-cancel", question)
        progress = (self.fake / "progress").read_text()
        self.assertIn("# Down\\\\loading &lt;b&gt;\npulsate:false\n40\n", progress)
        self.assertIn("\n99\n", progress)
        self.assertNotIn("100", progress)

    def test_no_download_without_consent(self):
        self.program("run", PLAN, {"exit": 10})
        self.answer("question", 1)
        self.assertEqual(self.start(), 130)
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])

    def test_variables_of_zenity_do_not_change_the_answer(self):
        self.program("run", PLAN, {"exit": 10})
        self.answer("question", 1)
        for name in ("ZENITY_CANCEL", "DIALOG_CANCEL"):
            with self.subTest(name), mock.patch.dict(os.environ, {name: "0"}):
                self.assertEqual(self.start(), 130)
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]] * 2)

    def test_changed_plan_is_asked_for_again(self):
        self.program("run", PLAN, {"exit": 10})
        self.program(
            "run-yes", {**PLAN, "outpath": "/nix/store/y-kdenlive"}, {"exit": 10}
        )

        def confirm(attribute, plan, entry):
            asked.append(plan["outpath"])
            return len(asked) < 2

        asked = []
        self.window.confirm = confirm
        self.assertEqual(self.start(), 130)
        self.assertEqual(asked, ["/nix/store/x-kdenlive", "/nix/store/y-kdenlive"])

    # Apps that are already here

    def test_ready_app_starts_without_a_window(self):
        self.open.SHOW_AFTER = 3
        self.program("run", {"event": "starting"})
        self.assertEqual(self.start(), 0)
        self.assertEqual(self.lines("windows"), [])
        self.assertEqual(self.lines("runs"), [["kdePackages.kdenlive"]])

    def test_large_output_of_the_app_does_not_block_it(self):
        noise = {"event": "noise", "text": "x" * 60_000}
        self.program("run", {"event": "starting"}, 0.1, *[noise] * 10)
        self.assertEqual(self.start(), 0)
        self.assertTrue(self.exists("app"))

    def test_accepted_app_on_disk_starts_after_a_new_lookup(self):
        # nixpkgs has changed, but there is nothing to download
        self.program("run", {"event": "lookup"}, 0.1, {"event": "starting"})
        self.assertEqual(self.start(), 0)
        self.assertEqual(self.windows("question"), [])
        self.assertTrue(self.exists("app"))

    # Cancel

    def test_cancel_stops_the_download(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 20, {"event": "starting"})
        (self.fake / "cancel").touch()
        self.assertEqual(self.start(), 130)
        self.assertTrue(self.exists("stopped"))
        self.assertFalse(self.exists("app"))
        self.assertEqual(self.windows("error"), [])

    def test_stop_leaves_a_started_app_alone(self):
        self.program("run", {"event": "starting"}, 1)
        work = self.open.Run("kdePackages.kdenlive")
        while not self.open.run.wait_for([work.descriptor]):
            pass
        time.sleep(0.1)
        self.assertFalse(work.started)  # not read yet, as with a late Cancel
        self.assertFalse(work.stop())
        self.assertEqual(work.process.wait(), 0)
        work.process.stdout.close()
        self.assertTrue(self.exists("app"))

    def deaf(self, *steps):
        """A run that no longer hears a SIGTERM."""
        self.open.STOP_TIMEOUT = 1
        self.program("run", "deaf", {"event": "lookup"}, *steps)
        work = self.open.Run("kdePackages.kdenlive")
        self.addCleanup(work.process.stdout.close)
        while not work.pending:
            self.open.run.wait_for([work.descriptor])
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

    def test_stop_when_the_process_has_just_ended(self):
        self.program("run", PLAN, {"exit": 10})
        work = self.open.Run("kdePackages.kdenlive")
        os.waitid(os.P_PID, work.process.pid, os.WEXITED | os.WNOWAIT)
        # poll() has not noticed the end yet, send_signal() does
        with mock.patch.object(work.process, "poll", side_effect=[None]):
            work.process.send_signal = lambda number: work.process.wait()
            self.assertTrue(work.stop())
        self.assertEqual(work.pending[-1]["event"], "plan")
        work.process.stdout.close()

    def test_sigterm_stops_the_download(self):
        self.program("run", PLAN, {"exit": 10})
        self.program("run-yes", PLAN, 20)
        timer = threading.Timer(1.5, os.kill, (os.getpid(), signal.SIGTERM))
        timer.start()
        self.assertEqual(self.start(), 143)
        self.assertTrue(self.exists("stopped"))

    # Errors

    def test_sigterm_leaves_a_started_app_alone(self):
        self.open.EARLY_EXIT = 10
        self.program("run", {"event": "starting"}, 1)
        timer = threading.Timer(0.6, os.kill, (os.getpid(), signal.SIGTERM))
        timer.start()
        self.assertEqual(self.start(), 0)
        while not self.exists("app"):
            time.sleep(0.05)

    def test_error_is_shown_with_details_on_request(self):
        error = {
            "event": "error",
            "code": "offline",
            "message": "No network.",
            "details": "log",
        }
        self.program("run", {"event": "lookup"}, error, {"exit": 1})
        self.answer("error", 1, "Details")
        self.assertEqual(self.start(), 1)
        (window,) = self.windows("error")
        self.assertIn("--text=<b>Kdenlive</b>\n\nNo network.", window)
        self.assertEqual(len(self.windows("text-info")), 1)
        self.assertIn("No network.", self.errors)

    def test_needed_setting_is_shown_without_a_click(self):
        error = {
            "code": "needs-module",
            "message": "Needs a change.",
            "details": "Add: a.b = true;",
        }
        self.program("run", {"event": "error", **error}, {"exit": 1})
        self.assertEqual(self.start(), 1)
        (window,) = self.windows("error")
        self.assertIn(
            "--text=<b>Kdenlive</b>\n\nNeeds a change.\n\nAdd: a.b = true;", window
        )
        self.assertNotIn("--extra-button=Details", window)

    def test_cancelled_is_no_error(self):
        self.program(
            "run", {"event": "error", "code": "cancelled", "message": "Stopped."}
        )
        self.assertEqual(self.start(), 130)
        self.assertEqual(self.windows("error"), [])

    def test_silent_end_is_an_error(self):
        self.program("run", {"exit": 3})
        self.assertEqual(self.start(), 1)
        self.assertIn("could not be started", self.errors)

    def test_app_that_fails_at_once_is_reported(self):
        self.program("run", {"event": "starting"}, {"exit": 1})
        self.assertEqual(self.start(), 1)
        self.assertIn("stopped right after", self.errors)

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
        self.assertEqual(self.lines("runs"), [])

    def test_without_a_display(self):
        del os.environ["WAYLAND_DISPLAY"]
        with mock.patch.dict(os.environ, {"DISPLAY": ""}):
            self.assertEqual(self.start(), 1)
        self.assertEqual(self.lines("runs"), [])
        self.assertEqual(self.lines("windows"), [])

    def test_window_that_cannot_be_shown(self):
        self.program("run", PLAN, {"exit": 10})
        for reason, message in (
            ("no-display", "Failed to open display"),
            ("crash", "signal 9"),
        ):
            with self.subTest(reason):
                (self.fake / reason).touch()
                for wait in (0, 5):  # in the progress window, in the question
                    self.open.SHOW_AFTER = wait
                    self.assertEqual(self.start(), 1)
                    self.assertIn("cannot show a window", self.errors)
                    self.assertIn(message, self.errors)
                (self.fake / reason).unlink()

    def test_unknown_end_of_a_window_is_no_cancel(self):
        self.open.SHOW_AFTER = 5
        self.program("run", PLAN, {"exit": 10})
        for status in (255, 5):  # a wrong option, a timeout
            with self.subTest(status):
                self.answer("question", status)
                self.assertEqual(self.start(), 1)
                self.assertIn("cannot show a window", self.errors)

    def test_unknown_end_of_the_progress_window(self):
        self.program("run", 20, {"event": "starting"})
        (self.fake / "cancel").write_text("255")
        self.assertEqual(self.start(), 1)
        self.assertIn("cannot show a window", self.errors)
        self.assertTrue(self.exists("stopped"))

    def test_locale_without_utf_8(self):
        # zenity refuses the letters in the texts there
        code = (
            f"import sys; sys.path.insert(0, {str(HERE)!r}); import window\n"
            "print(window.zenity_environment()['LC_ALL'])"
        )
        for before, after in (("C", "C.UTF-8"), ("C.UTF-8", "C.UTF-8"), ("", "")):
            with self.subTest(before):
                found = subprocess.run(
                    [sys.executable, "-c", code],
                    check=True,
                    env={**os.environ, "LC_ALL": before, "LANG": "C.UTF-8"},
                    capture_output=True,
                    text=True,
                ).stdout
                self.assertEqual(found.strip(), after)

    def test_windows_end_with_a_killed_open(self):
        (self.fake / "stay").touch()
        (self.fake / "main.py").write_text(
            "import sys, time\n"
            f"sys.path.insert(0, {str(HERE)!r})\n"
            "import window\n"
            f"window.ZENITY = {self.window.ZENITY!r}\n"
            "question = window.Window('--question')\n"
            "print(question.process.pid, flush=True)\n"
            "time.sleep(60)\n"
        )
        with subprocess.Popen(
            [sys.executable, self.fake / "main.py"], stdout=subprocess.PIPE, text=True
        ) as process:
            window = os.pidfd_open(int(process.stdout.readline()))
            self.addCleanup(os.close, window)
            process.kill()
            self.assertTrue(select.select([window], [], [], 15)[0])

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
        self.assertIn("red\nsecond", self.errors)

    # Picking twice

    def test_second_pick_does_nothing(self):
        with self.open.picked_once("kdePackages.kdenlive"):
            self.assertEqual(self.start(), 0)
        self.assertEqual(self.lines("runs"), [])

    # Texts

    def question(self, **changes):
        text = self.window.question_text(
            "kdePackages.kdenlive", {**PLAN, **changes}, "Kdenlive"
        )
        return text.replace("\u200b", "")

    def test_lock_without_a_runtime_directory(self):
        # Another user could hold a lock in /tmp
        del os.environ["XDG_RUNTIME_DIR"]
        os.environ["XDG_STATE_HOME"] = str(self.fake / "state")
        with self.open.picked_once("kdePackages.kdenlive"):
            locks = list((self.fake / "state").rglob("open-*.lock"))
        self.assertEqual(len(locks), 1)

    def test_icon_is_removed_at_the_end_of_the_session(self):
        icon = self.fake / "x.svg"
        icon.touch()
        with self.window.icon_theme(str(icon)) as (changes, name):
            directory = Path(changes["XDG_DATA_DIRS"].split(":")[0])
            self.assertEqual(directory.parent, self.fake)
            self.assertTrue((directory / "icons" / f"{name}.svg").exists())
        self.assertFalse(directory.exists())

    def test_direction_characters_are_removed(self):
        text = self.question(
            name="view\u202ere", description="Safe \u202egro.live\u2066"
        )
        self.assertIn("view re 26.1 · kdenlive.org", text)
        self.assertIn("Safe gro.live\n", text)

    def test_unusual_homepages(self):
        for homepage in ("http://[evil", "ftp://a.org", "x", None):
            self.assertIn("· kdenlive 26.1</small>", self.question(homepage=homepage))

    def test_long_texts(self):
        text = self.window.question_text(
            "a", {**PLAN, "version": "9" * 4000, "description": "W" * 5000}, "A"
        )
        self.assertIn("kdenlive.org", text)
        self.assertLess(max(map(len, re.split(r"[\s\u200b]", text))), 60)

    def test_revision_is_short(self):
        self.assertIn(">nixpkgs: abcdef0<", self.question(nixpkgs="abcdef0123" * 4))
        self.assertIn(">nixpkgs: /home/x<", self.question(nixpkgs="/home/x"))

    def test_the_name_is_not_repeated(self):
        text = self.window.question_text("kdenlive", PLAN, "Kdenlive")
        self.assertIn("<small>kdenlive 26.1 · kdenlive.org</small>", text)

    def test_button_texts(self):
        label = self.window.accept_label
        self.assertEqual(label(PLAN), "Download and start")
        self.assertEqual(label({**PLAN, "download_bytes": 0}), "Start")

    def test_size_texts(self):
        text = self.open.run.size_text
        unfree = {**PLAN, "unfree": True}
        self.assertIn("Fetched from the vendor", text(unfree))
        self.assertIn("nothing to download", text({**unfree, "download_bytes": 0}))
        self.assertIn("nothing to download", text({**PLAN, "download_bytes": 0}))
        self.assertEqual(
            text({**PLAN, "download_bytes": None}), "Download size unknown."
        )
        self.assertEqual(self.open.run.human_size(2_340_000_000), "2.3 GB")


class WithRunTest(test_run.Case):
    """open.py together with the real run.py. Only Nix and zenity are stand-ins."""

    def setUp(self):
        super().setUp()
        self.write("zenity", f"#!{sys.executable}\n{ZENITY}", 0o755)
        self.write(
            "open-driver.py",
            "import os, sys\n"
            "base = os.environ['FAKE_BASE']\n"
            f"sys.path.insert(0, {str(HERE)!r})\n"
            "import open as opener, window\n"
            "window.search.INDEX = base + '/index.json'\n"
            "window.ZENITY = base + '/zenity'\n"
            "opener.EARLY_EXIT = 0.5\n"
            "opener.run_command = lambda *arguments: [\n"
            f"    sys.executable, base + '/driver.py', {str(HERE)!r},"
            " *arguments, '--events']\n"
            "confirm = window.confirm\n"
            "def confirm_and_change(*arguments):\n"
            "    answer = confirm(*arguments)\n"
            "    if os.path.exists(base + '/next'):\n"
            "        os.replace(base + '/next', base + '/scenario.json')\n"
            "        os.replace(base + '/registry', base + '/conf/registry.json')\n"
            "    return answer\n"
            "window.confirm = confirm_and_change\n"
            "sys.exit(opener.open_app(sys.argv[1]))\n",
        )
        self.environment |= {
            "FAKE": self.base,
            "XDG_RUNTIME_DIR": self.base,
            "WAYLAND_DISPLAY": "none",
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
        return self.read("windows").count('"--question"')

    def test_accept_then_start_again(self):
        self.assertEqual((self.open(), self.questions()), (0, 1))
        self.assertEqual((self.open(), self.questions()), (0, 1))
        self.assertEqual(self.read("started"), "viewer 1\n" * 2)

    def test_changed_package_is_asked_for(self):
        self.accept()
        self.forget_calls()
        self.new_nixpkgs("b")
        self.app("other-thing", version="9")
        os.rename(self.ready_made, self.outpath)
        self.write("question", "1 ")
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


class PickTest(unittest.TestCase):
    """The search window. Each test gives the answers of its windows in order."""

    def setUp(self):
        modules = mock.patch.dict(sys.modules)
        modules.start()
        self.addCleanup(modules.stop)
        self.window = load("window", "window.py")
        self.open = load("search_open", "open.py")
        self.windows = []
        self.opened = []
        self.answers = []

        def dialog(*arguments, text=None):
            self.windows.append((*arguments, text))
            return self.answers.pop(0)

        self.window.dialog = dialog
        self.open.open_app = lambda attribute: self.opened.append(attribute) or 0
        for number in self.open.run.STOP_SIGNALS:
            self.addCleanup(signal.signal, number, signal.getsignal(number))
        environment = mock.patch.dict(
            os.environ, {"WAYLAND_DISPLAY": "none", "XDG_STATE_HOME": "/nowhere"}
        )
        environment.start()
        self.addCleanup(environment.stop)

    def pick(self, words, *answers):
        self.answers = list(answers)
        status = self.open.pick(words)
        self.assertEqual(self.answers, [])
        return status, [window[0] for window in self.windows]

    def test_words_lead_to_a_list(self):
        result = self.pick("photo editor", (0, "gimp"))
        self.assertEqual(result, (0, ["--list"]))
        self.assertEqual(self.opened, ["gimp"])

    def test_asks_for_words_first(self):
        result = self.pick("", (0, "photo editor"), (0, "gimp"))
        self.assertEqual(result, (0, ["--entry", "--list"]))

    def test_nothing_found_asks_again(self):
        result = self.pick("qqqqqqqq <qqqqqqqq>", (0, "gimp"), (1, ""))
        self.assertEqual(result, (130, ["--entry", "--list"]))
        text = self.windows[0][2]
        self.assertIn("No app found for “qqqqqqqq <qqqqqqqq>”", text)

    def test_names_are_no_options_and_no_markup(self):
        app = {
            "attribute": "gimp",
            "name": "--title=<b>x</b>\n\x1b[2J",
            "generic": "",
            "state": "new",
            "needs_module": None,
            "unfree": True,
            "size_upto": None,
        }
        self.answers = [(0, "gimp"), (1, "")]
        self.assertEqual(self.window.choose("--help <b>\\n", [app]), "gimp")
        *arguments, cells = self.windows[0]
        self.assertEqual(
            cells.split("\n"), ["gimp", "--title=<b>x</b> [2J", " ", "Proprietary", ""]
        )
        self.assertIn("--text=Apps for “--help &lt;b&gt;\\\\n”", arguments)
        self.assertNotIn("x</b>", " ".join(arguments))
        self.window.ask_words("a_b")
        self.assertIn("--text=a__b", self.windows[1])

    def test_ok_without_a_choice_shows_the_list_again(self):
        result = self.pick("gimp", (0, ""), (0, "hello"), (0, "gimp"))
        self.assertEqual(result, (0, ["--list"] * 3))
        self.assertEqual(self.opened, ["gimp"])

    def test_cancel(self):
        self.assertEqual(self.pick("", (1, "")), (130, ["--entry"]))
        self.assertEqual(self.opened, [])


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
