"""The window of deferred-apps: one question, progress with Cancel, errors.

This file shows windows and nothing else. `deferred-apps run` looks the app up,
downloads it and starts it. It runs as a separate process, reports one JSON
object per line, and can be stopped until it says "starting".
"""

import contextlib
import fcntl
import html
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

import run

import search

ZENITY = "zenity"  # default.nix puts the full path here
TITLE = "Get Apps"

SHOW_AFTER = 0.4  # seconds; a remembered lookup is faster and needs no window
EARLY_EXIT = 5.0  # seconds after the start in which a failure is reported
STOP_TIMEOUT = 15.0  # seconds that `run` has to clean up after Cancel


# ----------------------------------------------------------------------------
# Texts
# ----------------------------------------------------------------------------


def one_line(text, limit=300):
    """For text from outside. Characters that change the direction become spaces."""
    text = " ".join(run.printable(str(text or "")).split())
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def breakable(text):
    """zenity breaks lines only between words, and a long word widens the window."""
    return re.sub(r"(\S{45})(?=\S)", "\\1\u200b", text)


def markup(text):
    return html.escape(breakable(text), quote=False)


def host(url):
    try:
        parts = urlsplit(str(url or ""))
        return parts.hostname if parts.scheme in ("http", "https") else None
    except ValueError:
        return None


def question_text(attribute, plan, name):
    """The question as Pango markup. Everything from outside is escaped.

    The title comes from the index, all other lines from nixpkgs, which decides
    what starts. So a wrong entry in the index can be seen.
    """
    lines = [f"<big><b>{markup(one_line(name))}</b></big>"]
    if plan.get("description"):
        lines.append(markup(one_line(plan["description"])))
    lines += ["", markup(run.size_text(plan)), ""]
    # Each part has its own limit, so that no part can push another one out
    package = [one_line(plan.get(key), 60) for key in ("name", "version")]
    origin = [] if package[0] == attribute else [attribute]
    origin += [" ".join(filter(None, package)), one_line(host(plan.get("homepage")))]
    small = [" · ".join(filter(None, origin))]
    if revision := one_line(plan.get("nixpkgs"), 80):
        if re.fullmatch(r"[0-9a-f]{40}", revision):
            revision = revision[:7]
        small.append(f"nixpkgs: {revision}")
    if plan.get("warning"):
        small.append(one_line(plan["warning"]))
    lines += [f"<small>{markup(line)}</small>" for line in small]
    return "\n".join(lines)


def accept_label(plan):
    return "Start" if plan.get("download_bytes") == 0 else "Download and start"


# ----------------------------------------------------------------------------
# Windows
# ----------------------------------------------------------------------------


def option(name, text):
    # zenity turns backslash sequences into characters
    return f"--{name}=" + text.replace("\\", "\\\\")


def has_display():
    return bool(os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY"))


class Window:
    """A process of zenity. It ends together with this one."""

    def __init__(self, *arguments):
        # A file, because nobody reads a pipe while the window is open
        self.messages = tempfile.TemporaryFile()  # noqa: SIM115 - closed in close()
        try:
            self.process = subprocess.Popen(
                [ZENITY, f"--title={TITLE}", *arguments],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=self.messages,
                text=True,
                preexec_fn=run.ends_with_parent(),  # noqa: PLW1509 - no threads
            )
        except BaseException:
            self.messages.close()
            raise
        self.descriptor = os.pidfd_open(self.process.pid)

    def write(self, text):
        # The window may close at any moment. The descriptor reports that.
        with contextlib.suppress(OSError):
            self.process.stdin.write(text)
            self.process.stdin.flush()

    def wait(self):
        """Wait until the window is closed. Returns (exit status, output)."""
        run.wait_for([self.descriptor])
        self.check()
        return self.process.wait(), self.process.stdout.read().strip()

    def check(self):
        """Not every end is an answer: zenity also ends when it cannot show a window."""
        status = self.process.wait()
        self.messages.seek(0)
        messages = self.messages.read().decode(errors="replace").strip()
        if status < 0 or (status and "ailed to open display" in messages):
            raise WindowError(messages[-1000:] or f"zenity: signal {-status}")

    def close(self):
        if self.process.poll() is None:
            self.process.terminate()
        self.process.wait()
        with contextlib.suppress(OSError):
            self.process.stdin.close()
        self.process.stdout.close()
        self.messages.close()
        os.close(self.descriptor)


class WindowError(OSError):
    pass


def dialog(*arguments, text=None):
    """Show a window until it is closed. Returns (exit status, output)."""
    window = Window(*arguments)
    try:
        window.write(text or "")
        with contextlib.suppress(OSError):
            window.process.stdin.close()
        return window.wait()
    finally:
        window.close()


@contextlib.contextmanager
def icon_theme(path):
    """Make a PNG file known to zenity, which only takes names of icons."""
    if not path or not os.path.isfile(path):
        yield {}, "package-x-generic"
        return
    with tempfile.TemporaryDirectory(prefix="deferred-apps-") as directory:
        name = "deferred-apps-picked"
        os.mkdir(os.path.join(directory, "icons"))
        link = os.path.join(directory, "icons", name + os.path.splitext(path)[1])
        os.symlink(path, link)
        shared = os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
        yield {"XDG_DATA_DIRS": f"{directory}:{shared}"}, name


@contextlib.contextmanager
def environment(changes):
    before = {name: os.environ.get(name) for name in changes}
    os.environ.update(changes)
    try:
        yield
    finally:
        for name, value in before.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value


def confirm(attribute, plan, entry):
    with icon_theme(search.icon(attribute)) as (changes, icon), environment(changes):
        status, _ = dialog(
            "--question",
            f"--icon={icon}",
            "--width=420",
            option("ok-label", accept_label(plan)),
            "--cancel-label=Cancel",
            # The Enter that picked the app must not also accept the download
            "--default-cancel",
            option("text", question_text(attribute, plan, entry["name"])),
        )
    return status == 0


def show_error(message, details="", name="", hidden=True):
    """`hidden`: the details are only shown after a click."""
    message = one_line(message)
    # Messages of Nix can contain anything, also commands for the terminal
    details = run.printable(run.ANSI_RE.sub("", str(details or ""))).strip()
    print(f"deferred-apps: {message}", file=sys.stderr)
    if details:
        print(details, file=sys.stderr)
    if not has_display():
        return
    text = markup(message)
    if name:
        text = f"<b>{markup(name)}</b>\n\n{text}"
    if details and not hidden:
        text += "\n\n" + markup(details)
    arguments = ["--error", "--width=420", option("text", text)]
    if details and hidden:
        arguments.append("--extra-button=Details")
    try:
        _, output = dialog(*arguments)
        if output == "Details":
            dialog("--text-info", "--width=720", "--height=480", text=details)
    except OSError as error:
        print(
            f"deferred-apps: cannot show a window: {run.printable(str(error))}",
            file=sys.stderr,
        )


class Progress(Window):
    """A progress window. Its Cancel button ends the process of the window."""

    def __init__(self, text):
        super().__init__(
            "--progress",
            "--pulsate",
            "--width=420",
            option("text", markup(one_line(text))),
        )

    def update(self, percent, text):
        lines = []
        if text:
            lines.append("# " + markup(one_line(text)).replace("\\", "\\\\"))
        if percent is None:
            lines.append("pulsate:true")
        else:
            # At 100 zenity offers an OK button
            lines += ["pulsate:false", str(max(0, min(99, int(percent))))]
        self.write("\n".join(lines) + "\n")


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

    def stop(self):
        """Stop the work. Returns False if the app has already been started.

        The process turns into the app right after it wrote "starting". So hold
        it, look what it has written, and only then decide. Without this a late
        Cancel could end an app that has just opened.
        """
        if self.process.poll() is None:
            self.process.send_signal(signal.SIGSTOP)
            # send_signal notices if the process has just ended, and then there is
            # nothing left to wait for
            with contextlib.suppress(ChildProcessError):
                os.waitid(
                    os.P_PID, self.process.pid, os.WSTOPPED | os.WEXITED | os.WNOWAIT
                )
        self.read()
        if self.started:
            self.process.send_signal(signal.SIGCONT)
            return False
        self.process.send_signal(signal.SIGTERM)
        self.process.send_signal(signal.SIGCONT)
        try:
            self.process.wait(STOP_TIMEOUT)
        except subprocess.TimeoutExpired:
            self.process.kill()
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
                progress = Progress(text)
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
    base = (
        os.environ.get("XDG_RUNTIME_DIR")
        or tempfile.gettempdir() + f"/deferred-apps-{os.getuid()}"
    )
    directory = os.path.join(base, "deferred-apps", "get")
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
    hidden = event.get("code") != "needs-module"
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
        if not confirm(attribute, event, entry):
            return 130
        # Only for what was shown. If nixpkgs changes now, there is a new question.
        flags = ["--accept", str(event.get("outpath"))]


PICK_RESULTS = 50


def ask_words(text):
    """What to search for, or None."""
    status, output = dialog("--entry", "--width=420", option("text", markup(text)))
    return one_line(output, search.MAX_QUERY) if status == 0 else None


def choose(words):
    """Search and show the results in a list. Returns an attribute or None."""
    text = "What do you need? For example: video editor"
    while True:
        if not words and (words := ask_words(text)) is None:
            return None
        apps = search.search(words, PICK_RESULTS, search.ready_attributes())
        if not apps:
            text, words = (
                f"No app found for “{one_line(words, 60)}”. Try other words.",
                "",
            )
            continue
        rows = []
        for app in apps:
            rows += [
                app["attribute"],
                app["name"],
                app["generic"],
                run.status_text(app),
            ]
        status, picked = dialog(
            "--list",
            "--width=640",
            "--height=480",
            "--ok-label=Open",
            option("text", markup(f"Apps for “{one_line(words, 60)}”")),
            *(f"--column={name}" for name in ("ID", "Name", "Kind", "Status")),
            "--hide-column=1",
            "--print-column=1",
            *rows,
        )
        if status != 0:
            return None
        if picked in (app["attribute"] for app in apps):
            return picked
        # OK without a selected row: show the list again


def pick(words):
    """Search in a window, for desktops and moments without a search of their own."""
    if not has_display():
        show_error(
            "This needs a desktop session. In a terminal, use: deferred-apps search"
        )
        return 1
    try:
        run.catch_stop_signals()
        attribute = choose(one_line(words, search.MAX_QUERY))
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
        if not has_display():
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
    except WindowError as error:
        print(
            f"deferred-apps: cannot show a window: {run.printable(str(error))}",
            file=sys.stderr,
        )
        return 1
    except (OSError, ValueError) as error:
        show_error(f"{name} could not be started.", str(error))
        return 1
