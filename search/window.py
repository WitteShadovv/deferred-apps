"""The windows of the app search. This is the only file that knows zenity.

A replacement needs these functions, and nothing else has to change:

  has_display()                       is there a desktop to show windows on?
  confirm(attribute, plan, entry)     the question, True if the user accepts
  Progress(text)                      update(percent, text), close(), and a
                                      `descriptor` that is ready once the user has
                                      cancelled. check() then raises a WindowError
                                      if the window broke instead.
  show_error(message, details, name)  returns after the user has read it
  ask_words(text)                     what to search for, None after Cancel
  choose(words, apps)                 an attribute of `apps`, None after Cancel

`plan` is the event of `run --events`, `entry` and `apps` come from search.py. All of
their texts can contain anything.
"""

import contextlib
import html
import locale
import os
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

import run
from run import one_line

import search

ZENITY = "zenity"  # default.nix puts the full path here
TITLE = "Get Apps"


# ----------------------------------------------------------------------------
# Texts
# ----------------------------------------------------------------------------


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
    if text := run.sandbox_text(plan):
        lines += [markup(text), ""]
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


def zenity_environment():
    # ZENITY_CANCEL=0 or DIALOG_CANCEL=0, for example, would turn Cancel into OK
    names = ("ZENITY_", "DIALOG_")
    found = {k: v for k, v in os.environ.items() if not k.startswith(names)}
    if locale.getencoding().upper() != "UTF-8":
        # zenity refuses the letters in the texts then, for example with LC_ALL=C
        found["LC_ALL"] = "C.UTF-8"
    return found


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
                env=zenity_environment(),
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
        """Not every end is an answer: zenity also ends when it cannot show a window.

        0 is OK. 1 is Cancel, a closed window or an extra button.
        """
        status = self.process.wait()
        self.messages.seek(0)
        messages = self.messages.read().decode(errors="replace").strip()
        if status not in (0, 1) or (status and "ailed to open display" in messages):
            why = f"signal {-status}" if status < 0 else f"exit status {status}"
            raise WindowError(messages[-1000:] or f"zenity: {why}")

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
    # Even if this process is killed, nothing in there outlives the session
    runtime = os.environ.get("XDG_RUNTIME_DIR") or None
    with tempfile.TemporaryDirectory(prefix="deferred-apps-", dir=runtime) as directory:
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


def ask_words(text):
    # Not markup, but an underscore would underline the next letter
    text = breakable(one_line(text)).replace("_", "__")
    status, output = dialog("--entry", "--width=420", option("text", text))
    return one_line(output, search.MAX_QUERY) if status == 0 else None


def choose(words, apps):
    arguments = ["--list", "--width=640", "--height=480", "--ok-label=Open"]
    arguments.append(option("text", markup(f"Apps for “{one_line(words, 60)}”")))
    arguments += [f"--column={name}" for name in ("ID", "Name", "Kind", "Status")]
    arguments += ["--hide-column=1", "--print-column=1"]
    # One cell per line. As an argument, a name could be taken for an option.
    cells = []
    for app in apps:
        cells += [app["attribute"], app["name"], app["generic"], run.status_text(app)]
    text = "".join(f"{one_line(cell) or ' '}\n" for cell in cells)
    attributes = [app["attribute"] for app in apps]
    while True:
        status, picked = dialog(*arguments, text=text)
        if status != 0:
            return None
        if picked in attributes:
            return picked
        # Open without a selected row: show the list again
