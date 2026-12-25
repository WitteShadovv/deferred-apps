"""From a picked app to a running one, with a question, progress and errors.

window.py shows the windows. `deferred-apps run` looks the app up, downloads it and
starts it. It runs as a separate process, reports one JSON object per line, and can be
stopped until it says "starting".
"""

import contextlib
import fcntl
import json
import os
import select
import signal
import subprocess
import sys
import time

import run
import window
from run import one_line
from window import show_error

import search

SHOW_AFTER = 0.4  # seconds; a remembered lookup is faster and needs no window
EARLY_EXIT = 5.0  # seconds after the start in which a failure is reported
STOP_TIMEOUT = 15.0  # seconds that `run` has to clean up after Cancel
PICK_RESULTS = 50


# ----------------------------------------------------------------------------
# The process that does the work
# ----------------------------------------------------------------------------


def run_command(attribute, *flags):
    program = os.path.join(os.path.dirname(os.path.realpath(__file__)), "main.py")
    return [sys.executable, "-I", program, "run", attribute, "--events", *flags]


class Run:
    """`deferred-apps run --events` and the events that it has written so far."""

    def __init__(self, attribute, *flags):
        # The app inherits this environment
        environment = {
            k: v for k, v in os.environ.items() if k != "DEFERRED_APPS_SEARCH_ICONS"
        }
        self.process = subprocess.Popen(
            run_command(attribute, *flags),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            env=environment,
        )
        self.descriptor = self.process.stdout.fileno()
        os.set_blocking(self.descriptor, False)
        self.partial = b""
        self.pending = []
        self.started = False
        self.finished = False  # nothing more to read

    def read(self):
        """Move everything that is in the pipe to `pending`."""
        while not self.finished:
            try:
                data = os.read(self.descriptor, 65536)
            except BlockingIOError:
                return
            if not data:
                self.finished = True
                return
            if self.started:
                continue  # output of the app
            *lines, self.partial = (self.partial + data).split(b"\n")
            for line in lines:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if isinstance(event, dict) and isinstance(event.get("event"), str):
                    self.pending.append(event)
                    if event["event"] == "starting":
                        self.started = True
                        break

    def hold(self):
        """Pause the process, so that it writes nothing while its events are read."""
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGSTOP)
            # send_signal notices if the process has just ended, and then there is
            # nothing left to wait for
            with contextlib.suppress(ChildProcessError):
                os.waitid(
                    os.P_PID, self.process.pid, os.WSTOPPED | os.WEXITED | os.WNOWAIT
                )
        self.read()

    def stop(self):
        """Stop the work. Returns False if the app starts, and leaves it alone then.

        The process turns into the app right after it wrote "starting". So it gets a
        signal only while it is on hold and has not written that.
        """
        self.hold()
        if not self.started:
            self.process.send_signal(signal.SIGTERM)
        self.process.send_signal(signal.SIGCONT)
        # The request can come too late. Then the app still starts, and stays.
        deadline = time.monotonic() + STOP_TIMEOUT
        while not (self.started or self.finished):
            left = deadline - time.monotonic()
            if left > 0:
                select.select([self.descriptor], [], [], left)
                self.read()
                continue
            self.hold()
            if not self.started:
                self.process.kill()
            self.process.send_signal(signal.SIGCONT)
            break
        if self.started:
            return False
        self.process.wait()
        return True


def follow(work, name):
    """Show progress until something has to be decided.

    Returns ("started" | "cancelled" | "plan" | "error", event). "plan" means that
    `run` has ended, because the user has not agreed to this plan yet.
    """
    progress = None
    plan = {}
    text, percent = f"Looking up {name}…", None
    show_at = time.monotonic() + SHOW_AFTER
    try:
        while True:
            work.read()
            changed = False
            while work.pending:
                event = work.pending.pop(0)
                kind = event["event"]
                if kind == "starting":
                    return "started", event
                if kind == "error":
                    return "error", event
                if kind == "plan":
                    plan = event
                if kind == "progress":
                    text = event.get("text") or text
                    percent = event.get("percent")
                    changed = True
            if work.finished:
                if plan and work.process.wait() == run.EXIT_NOT_ACCEPTED:
                    return "plan", plan
                return "error", {}

            if progress is None and time.monotonic() >= show_at:
                progress = window.Progress(text)
                changed = True
            if progress is not None and changed:
                progress.update(percent, text)

            timeout = None if progress else max(0, show_at - time.monotonic())
            windows = [progress.descriptor] if progress else []
            ready = run.wait_for([work.descriptor, *windows], timeout)
            if progress is not None and progress.descriptor in ready:
                if not work.stop():
                    return "started", {}
                progress.check()
                return "cancelled", {}
    except run.Cancelled:
        if work.stop():
            raise
        return "started", {}
    finally:
        if progress is not None:
            progress.close()


def watch_start(work, name):
    """Report an app that fails right away. Its output must not block it."""
    deadline = time.monotonic() + EARLY_EXIT
    process = os.pidfd_open(work.process.pid)
    try:
        while work.process.poll() is None:
            left = deadline - time.monotonic()
            if work.finished and left <= 0:
                return 0
            output = [] if work.finished else [work.descriptor]
            run.wait_for([process, *output], left if left > 0 else None)
            work.read()
    except run.Cancelled:
        return 0  # The app goes on without this process
    finally:
        os.close(process)
    if work.process.returncode == 0 or time.monotonic() > deadline:
        return 0
    show_error(f"{name} stopped right after it was started.")
    return 1


# ----------------------------------------------------------------------------
# From a picked attribute to a running app
# ----------------------------------------------------------------------------


@contextlib.contextmanager
def picked_once(attribute):
    """Yields a function that ends the lock, or None if a window is open."""
    # Never in /tmp, where another user could hold the lock
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime:
        directory = os.path.join(runtime, "deferred-apps", "get")
    else:
        directory = run.state_directory("locks")
    os.makedirs(directory, mode=0o700, exist_ok=True)
    flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW
    lock = os.open(os.path.join(directory, f"open-{attribute}.lock"), flags, 0o600)
    closed = False

    def release():
        nonlocal closed
        if not closed:
            os.close(lock)
            closed = True

    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield None
        else:
            yield release
    finally:
        release()


def report(event, name):
    if event.get("code") == "cancelled":
        return 130
    message = event.get("message") or f"{name} could not be started."
    # The setting is what the user needs to know, so do not hide it
    hidden = event.get("code") not in ("needs-module", "flatnix")
    show_error(message, event.get("details"), name, hidden)
    return 1


def ask_and_start(attribute, entry, release):
    name = entry["name"]
    flags = []
    while True:
        work = Run(attribute, *flags)
        kind, event = follow(work, name)
        if kind == "started":
            release()
            return watch_start(work, name)
        if kind == "cancelled":
            return 130
        if kind == "error":
            return report(event, name)
        if not window.confirm(attribute, event, entry):
            return 130
        # Only for what was shown. If nixpkgs changes now, there is a new question.
        flags = ["--accept", str(event.get("outpath"))]


def find_and_pick(words):
    """Search until the user has picked an app. Returns None after Cancel."""
    text = "What do you need? For example: video editor"
    while True:
        if not words and (words := window.ask_words(text)) is None:
            return None
        if apps := search.search(words, PICK_RESULTS, search.ready_attributes()):
            return window.choose(words, apps)
        text = f"No app found for “{one_line(words, 60)}”. Try other words."
        words = ""


def pick(words):
    """Search in a window, for desktops and moments without a search of their own."""
    if not window.has_display():
        show_error(
            "This needs a desktop session. In a terminal, use: deferred-apps search"
        )
        return 1
    try:
        run.catch_stop_signals()
        attribute = find_and_pick(one_line(words, search.MAX_QUERY))
    except run.Cancelled as cancelled:
        return 128 + cancelled.number
    except OSError as error:
        show_error("The search could not be shown.", str(error))
        return 1
    return 130 if attribute is None else open_app(attribute)


def open_app(attribute):
    name = one_line(attribute, 80)
    try:
        run.catch_stop_signals()
        entry = run.index_entry(attribute)
        name = one_line(entry["name"], 80)
        if not window.has_display():
            show_error(
                "This needs a desktop session. In a terminal, use: deferred-apps run"
            )
            return 1
        with picked_once(attribute) as release:
            if release is None:
                return 0  # The window for this app is already open
            return ask_and_start(attribute, {**entry, "name": name}, release)
    except run.Cancelled as cancelled:
        return 128 + cancelled.number
    except run.Failure as failure:
        # Before this is known to be an app, `name` is only what somebody typed
        show_error(failure.message, failure.details)
        return 1
    except window.WindowError as error:
        print(
            f"deferred-apps: cannot show a window: {run.printable(str(error))}",
            file=sys.stderr,
        )
        return 1
    except (OSError, ValueError) as error:
        show_error(f"{name} could not be started.", str(error))
        return 1
