"""From a picked app to a running one, with a question, progress and errors.

`deferred-apps run` looks the app up, downloads it and starts it. It runs as a separate
process, reports one JSON object per line, and can be stopped until it says "starting".
window.py shows what happens. This file is between the two.

GTK is only loaded when there is something to show. An app that was accepted before
starts without it.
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
from urllib.parse import unquote

import run
from run import one_line

import search

SHOW_AFTER = 0.4  # seconds; an accepted app starts faster and needs no window
EARLY_EXIT = 5.0  # seconds after the start in which a failure is reported
STOP_TIMEOUT = 15.0  # seconds that `run` has to clean up after Cancel

# Trying again does not help against these
FINAL_ERRORS = ("broken", "flatnix", "insecure", "missing", "needs-module", "sandbox")
FINAL_ERRORS += ("uncached",)
# The details of these are what the user has to do
SETTING_ERRORS = ("flatnix", "needs-module")
LINE_MAX = 1024 * 1024  # bytes that are kept of a line without an end
NO_DISPLAY = "This needs a desktop session. In a terminal, use: deferred-apps"

# ----------------------------------------------------------------------------
# The environment
# ----------------------------------------------------------------------------

_window = None
_environment = None  # as it was before the window changed it


def load_window():
    """The module window. Loading it takes a moment and changes the environment."""
    global _window, _environment
    if _window is None:
        _environment = run.user_environment()
        import window

        _window = window
    return _window


def app_environment():
    """What the app inherits: the environment of the user."""
    given = run.user_environment() if _environment is None else _environment
    environment = dict(given)
    environment.pop("DEFERRED_APPS_SEARCH_ICONS", None)
    return environment


def has_display():
    return bool(os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY"))


# ----------------------------------------------------------------------------
# The process that does the work
# ----------------------------------------------------------------------------


def run_command(attribute, *flags):
    program = os.path.join(os.path.dirname(os.path.realpath(__file__)), "main.py")
    return [sys.executable, "-I", program, "run", attribute, "--events", *flags]


class Run:
    """`deferred-apps run --events` and the events that it has written so far."""

    def __init__(self, attribute, *flags):
        self.attribute = attribute
        self.plan = None
        self.process = subprocess.Popen(
            run_command(attribute, *flags),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            env=app_environment(),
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
            self.partial = self.partial[-LINE_MAX:]
            for line in lines:
                try:
                    event = json.loads(line)
                except (ValueError, RecursionError):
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

    def signal(self, number):
        """Send this, unless the app starts.

        The process turns into the app right after it wrote "starting". So it gets a
        signal only while it is on hold and has not written that.
        """
        self.hold()
        if not self.started:
            self.process.send_signal(number)
        self.process.send_signal(signal.SIGCONT)

    def stop(self):
        """Stop the work and wait. Returns False if the app starts after all."""
        self.signal(signal.SIGTERM)
        # The request can come too late. Then the app still starts, and stays.
        deadline = time.monotonic() + STOP_TIMEOUT
        while not (self.started or self.finished):
            left = deadline - time.monotonic()
            if left <= 0:
                self.signal(signal.SIGKILL)
                break
            select.select([self.descriptor], [], [], left)
            self.read()
        if self.started:
            return False
        self.process.wait()
        return True

    def close(self):
        self.process.stdout.close()


# ----------------------------------------------------------------------------
# Without a window
# ----------------------------------------------------------------------------


def print_error(message, details=""):
    # Messages of Nix can contain anything, also commands for the terminal
    details = run.printable(run.ANSI_RE.sub("", str(details or ""))).strip()
    # The terminal may be closed by now, and the window must go on without it
    with contextlib.suppress(OSError):
        print(f"deferred-apps: {one_line(message)}", file=sys.stderr)
        if details:
            print(details, file=sys.stderr)


def starts_quietly(work):
    """Wait a moment for the start of an app that needs no question."""
    deadline = time.monotonic() + SHOW_AFTER
    try:
        while not (work.started or work.finished):
            work.read()
            if any(e["event"] in ("plan", "progress") for e in work.pending):
                return False
            left = deadline - time.monotonic()
            if left <= 0:
                return work.started
            run.wait_for([work.descriptor], left)
    except run.Cancelled:
        if work.stop():
            raise
    return work.started


def keeps_running(work):
    """Wait a moment for an app that fails right away. Its output must not block it."""
    deadline = time.monotonic() + EARLY_EXIT
    process = os.pidfd_open(work.process.pid)
    try:
        while work.process.poll() is None:
            left = deadline - time.monotonic()
            if work.finished and left <= 0:
                return True
            output = [] if work.finished else [work.descriptor]
            run.wait_for([process, *output], left if left > 0 else None)
            work.read()
    except run.Cancelled:
        return True  # The app goes on without this process
    finally:
        os.close(process)
    return work.process.returncode == 0 or time.monotonic() > deadline


def take_lock(attribute):
    """A lock for one app, or None if another window has it."""
    # Never in /tmp, where another user could hold the lock
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    if runtime:
        directory = os.path.join(runtime, "deferred-apps", "get")
    else:
        directory = run.state_directory("locks")
    os.makedirs(directory, mode=0o700, exist_ok=True)
    flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC
    lock = os.open(os.path.join(directory, f"open-{attribute}.lock"), flags, 0o600)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(lock)
        return None
    except BaseException:
        os.close(lock)
        raise
    return lock


# ----------------------------------------------------------------------------
# With the window
# ----------------------------------------------------------------------------


class Session:
    """What happens while the window is open.

    There is one app at a time. If the user leaves it, its process is asked to stop and
    stays in `ending` until it is gone. This process does not end before that.
    """

    def __init__(self, words="", files=(), kinds=()):
        self.gui = load_window()
        self.gui.check_display()
        self.loop = self.gui.Loop(self.failed)
        # What the picked app will open
        self.files = list(files)
        self.window = self.gui.Window(self, words, self.files, kinds)
        self.app = None  # the picked app
        self.card = None  # its page, a moment later
        self.lock = None
        self.plan = None  # what the card shows
        self.flags = []
        self.work = None
        self.cancelled = None  # the process that Cancel was pressed for
        self.ending = set()
        self.watches = {}
        self.timers = []
        self.closing = False
        self.status = 130  # that of a window that was closed

    def run(self):
        """Show the window until it is closed. Returns the exit status."""
        before = {
            number: signal.signal(number, self.on_signal)
            for number in run.stop_signals()
        }
        self.window.appear()
        try:
            run.check_stop()
            self.loop.run()
        finally:
            for number, handler in before.items():
                signal.signal(number, handler)
            self.unlock()
            for work in [self.work, *self.ending]:
                # Nothing is left here, except after a mistake in this program
                if work is not None and not (work.started or work.finished):
                    work.stop()
        return self.status

    # What the user does. window.py calls these.

    def pick(self, attribute):
        if self.app is not None or self.closing:
            return  # two clicks
        run.index_entry(attribute)
        self.open(attribute)
        if not self.take_lock():
            if self.card is None:
                self.forget_app()
            return
        self.begin()
        if not run.is_accepted(attribute):
            self.show_card()
        else:
            self.later(int(SHOW_AFTER * 1000), self.show_card)

    def accept(self):
        if self.plan is None or self.work is not None:
            return
        # Only for what was shown. If nixpkgs changes now, there is a new question.
        self.flags = ["--accept", self.plan["outpath"]]
        self.card.progress(None, self.gui.first_step(self.plan))
        self.begin()

    def cancel(self):
        self.card.cancelling()
        self.cancelled = self.work
        self.drop_work()

    def retry(self):
        if self.work is None and (self.lock is not None or self.take_lock()):
            self.card.looking_up()
            self.begin()

    def leave(self):
        """The user went back to the list."""
        self.card = None
        self.drop_work()
        self.forget_app()

    def close(self):
        if not self.closing:
            self.closing = True
            self.drop_work()
            self.finish()

    # The picked app

    def open(self, attribute, lock=None):
        self.app = search.result(attribute)
        self.name = one_line(self.app["name"], 80)
        self.lock = lock
        self.plan, self.flags = None, []

    def take_lock(self):
        """Returns False if the app cannot be started now, and says why."""
        try:
            self.lock = take_lock(self.app["attribute"])
        except OSError as error:
            self.cannot_start(error)
            return False
        if self.lock is None:
            self.window.tell(f"There is another window for {self.name} already.")
        return self.lock is not None

    def show_card(self):
        self.forget_timers()
        if self.card is None:
            self.card = self.window.open_card(self.app)
            self.card.looking_up()

    def forget_app(self):
        self.unlock()
        self.forget_timers()
        self.app = self.plan = self.cancelled = None
        self.status = 130

    def unlock(self):
        if self.lock is not None:
            os.close(self.lock)
            self.lock = None

    def later(self, milliseconds, function, *arguments):
        self.timers.append(self.gui.after(milliseconds, function, *arguments))

    def forget_timers(self):
        for cancel in self.timers:
            cancel()
        self.timers = []

    # Its process

    def begin(self, work=None):
        self.status = 130
        try:
            files = [flag for file in self.files for flag in ("--file", file)]
            self.work = work = work or Run(self.app["attribute"], *self.flags, *files)
        except OSError as error:
            self.cannot_start(error)
            return
        self.watch(work)

    def watch(self, work):
        self.unwatch(work)
        self.watches[work] = self.gui.watch(
            work.descriptor, lambda: self.on_output(work)
        )
        # Something may have been read already
        self.gui.after(0, self.on_output, work)

    def unwatch(self, work):
        if work in self.watches:
            self.watches.pop(work)()

    def on_output(self, work):
        if work not in self.watches:
            return
        work.read()
        if work.finished:
            self.unwatch(work)
        if work is self.work:
            self.on_events(work)
        elif work in self.ending and (work.started or work.finished):
            self.ended(work)

    def on_events(self, work):
        while work.pending:
            event = work.pending.pop(0)
            kind = event["event"]
            if kind == "starting":
                return self.started(work)
            if kind == "error":
                self.done(work)
                return self.on_error(event)
            if kind == "plan":
                work.plan = event
            if kind == "progress":
                self.on_progress(event)
        # The output of an app ends early, because it does not go through this process
        if work.finished and not work.started:
            self.done(work)
            if work.plan and work.process.returncode == run.EXIT_NOT_ACCEPTED:
                self.on_plan(work.plan)
            else:
                self.on_error({})
        return None

    def done(self, work):
        """This process has ended, or does so now."""
        self.unwatch(work)
        work.process.wait()
        work.close()
        self.work = None

    def on_plan(self, plan):
        if not run.is_store_path(plan.get("outpath")):
            self.on_error({"message": "Nix gave an answer that makes no sense."})
            return
        self.plan = plan
        self.show_card()
        self.card.ask(plan, changed=bool(self.flags))

    def on_progress(self, event):
        percent = event.get("percent")
        if isinstance(percent, bool) or not isinstance(percent, (int, float)):
            percent = None
        self.show_card()
        self.card.progress(
            None if percent is None else int(max(0, min(100, percent))),
            one_line(event.get("text")) or "Downloading",
        )

    def on_error(self, event):
        code = event.get("code")
        if code == "cancelled":
            self.after_cancel()
            return
        message = event.get("message") or f"{self.name} could not be started."
        self.show_error(message, event.get("details"), code)

    def cannot_start(self, error):
        self.show_error(f"{self.name} could not be started.", str(error))

    def show_error(self, message, details="", code=None):
        self.cancelled = None  # The end of that process must not hide this
        self.show_card()
        self.status = 1
        self.card.error(
            one_line(message),
            details,
            again=code not in FINAL_ERRORS,
            setting=code in SETTING_ERRORS,
        )
        print_error(message, details)

    # The end of the work

    def drop_work(self):
        """Stop the process without waiting for it. An app that has started stays."""
        work, self.work = self.work, None
        if work is None or work.started:
            return
        work.signal(signal.SIGTERM)
        self.ending.add(work)
        self.gui.after(int(STOP_TIMEOUT * 1000), self.force, work)
        self.watch(work)  # again, because an error in this program ends a watch

    def force(self, work):
        if work in self.ending:
            work.signal(signal.SIGKILL)

    def ended(self, work):
        self.ending.discard(work)
        self.unwatch(work)
        if not work.started:
            work.process.wait()
            work.close()
        if self.closing:
            self.finish()
        elif work.started:
            # The request to stop came too late
            if self.work is None and self.shows(work):
                self.work = work
                self.started(work)
        elif work is self.cancelled:
            self.after_cancel()

    def shows(self, work):
        """Is the app of this process on the card?"""
        return self.card is not None and self.app["attribute"] == work.attribute

    def after_cancel(self):
        """Back to the question. Without one there is nothing to go back to."""
        self.cancelled = None
        if self.plan:
            self.card.ask(self.plan)
        elif self.window.direct:
            self.window.close()
        else:
            self.window.pages.pop()

    def started(self, work):
        """The app opens now. Its window should not have to compete with this one."""
        self.unlock()
        self.forget_timers()
        self.window.disappear()
        process = os.pidfd_open(work.process.pid)

        def finish():
            stop_watching()
            os.close(process)

        def exited():
            finish()
            self.forget_timers()
            self.unwatch(work)
            if work.process.wait() == 0 or self.closing:
                self.finish(0)
                return
            self.work = None
            self.show_error(f"{self.name} stopped right after it was started.")
            self.window.appear()

        stop_watching = self.gui.watch(process, exited)
        self.later(int(EARLY_EXIT * 1000), self.finish, 0)

    def finish(self, status=None):
        """Leave the loop as soon as no process is left."""
        if status is not None:
            self.status = status
        self.closing = True
        if not self.ending:
            self.loop.quit()

    # Signals and mistakes

    def on_signal(self, number, _frame):
        # At any point of this program, so the work is done in the loop
        self.gui.after(0, self.stop, number)

    def stop(self, number):
        if self.work is not None and self.work.started:
            self.finish(0)
            return
        self.window.disappear()
        self.status = 128 + number
        self.close()

    def failed(self, error):
        self.drop_work()
        if self.app is None:
            self.window.tell("Something went wrong.")
        else:
            self.show_error("Something went wrong in this window.", repr(error))


# ----------------------------------------------------------------------------
# The commands
# ----------------------------------------------------------------------------


def report_no_window(error):
    print_error(f"cannot show a window: {error}")
    return 1


def pick(words, message=None, files=(), kinds=()):
    """The window with the list, for desktops and moments without a search.

    With files, it starts with the apps that open them.
    """
    if not has_display():
        print_error(f"{NO_DISPLAY} search")
        return 1
    try:
        run.catch_stop_signals()
        session = Session(one_line(words, search.MAX_QUERY), files, kinds)
        session.window.show_search()
        if message:
            session.window.tell(message)
        return session.run()
    except run.Cancelled as cancelled:
        return 128 + cancelled.number
    except OSError as error:
        return report_no_window(error)


def local_path(text):
    """The path of a file. Some programs give file:///a%20b, also where a path belongs."""
    for start in ("file:///", "file://localhost/"):
        if text.startswith(start):
            return "/" + os.fsdecode(
                unquote(text[len(start) :], errors="surrogateescape")
            )
    return os.path.abspath(text)


def open_files(texts):
    """Find an app for files that no app on this computer opens."""
    if not texts:
        return pick("")
    if not has_display():
        print_error(f"{NO_DISPLAY} search")
        return 1
    files = [file for file in map(local_path, texts) if os.path.isfile(file)]
    if not files:
        print_error("The file was not found.", texts[0])
        pick("", "The file was not found.")
        return 1
    try:
        kinds = load_window().file_kinds(files)
    except OSError as error:
        return report_no_window(error)
    # One app opens them all, so they have to be of the same kind
    same = [file for file in files if kinds[file] == kinds[files[0]]]
    message = None
    if len(same) < len(files):
        message = "The files are of different kinds. Only the first kind is opened."
    return pick("", message, same, kinds[files[0]])


def open_app(attribute):
    """Start an app. The window only opens if there is something to ask or to say."""
    work = lock = problem = None
    try:
        run.catch_stop_signals()
        run.index_entry(attribute)
        if not has_display():
            print_error(f"{NO_DISPLAY} run")
            return 1
        try:
            if (lock := take_lock(attribute)) is None:
                return 0  # the window for this app is already open
            work = Run(attribute)
        except OSError as error:
            problem = error  # A click has no terminal, so the window tells about it
        quick = work and run.is_accepted(attribute) and starts_quietly(work)
        if quick:
            os.close(lock)
            lock = None
            if keeps_running(work):
                return 0
        session = Session()
        session.open(attribute, lock)
        lock = None
        if problem:
            session.cannot_start(problem)
        elif quick:
            session.show_error(f"{session.name} stopped right after it was started.")
        else:
            session.show_card()
            session.begin(work)
        work = None
        return session.run()
    except run.Cancelled as cancelled:
        return 128 + cancelled.number
    except run.Failure as failure:
        print_error(failure.message, failure.details)
        if has_display():
            pick(attribute, failure.message)
        return 1
    except OSError as error:
        return report_no_window(error)
    finally:
        if work is not None and not (work.started or work.finished):
            work.stop()
        if lock is not None:
            os.close(lock)
