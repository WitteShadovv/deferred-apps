"""The start path of deferred-apps: look an app up, download it, become it.

    deferred-apps run ATTRIBUTE [--yes | --accept OUTPATH] [--events] [--file FILE]...

One lookup in nixpkgs serves free and unfree apps. It also writes the derivation,
which is what unfree apps are built from. After it:

  free app     only ever copied from a binary cache. If no cache has it, that is
               an error before anyone is asked.
  unfree app   its vendor files are fetched and prepared on this computer.

Rules for this file:
  - Only attributes from the index are accepted. Nothing is started in any other way.
  - Consent is for one store path. If the lookup finds another one, because nixpkgs
    has changed, there is a new question.
  - Arguments of commands are lists, and values reach Nix with --argstr only.
  - On a computer with flatnix, an app only starts through a wrapper that flatnix has
    built and that was checked just before. Every failure ends in a message. The home
    directory never says what to start, see the rules of sandbox.py.
  - The process becomes the app. So "starting" is written before that, and with
    --events a request to stop is ignored from then on.
"""

import argparse
import contextlib
import errno
import fcntl
import hashlib
import json
import os
import re
import select
import signal
import stat
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from urllib.parse import parse_qs, quote, unquote, urlsplit

import entries
import sandbox

import search

STORE_DIR = "/nix/store"

EXIT_OK = 0
EXIT_FAILED = 1
EXIT_NOT_ACCEPTED = 10  # there is a plan, but nobody has said yes

# Always with fullmatch: "$" also matches before a final newline
ATTRIBUTE_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_'-]*(\.[A-Za-z_][A-Za-z0-9_'-]*)*")
ATTRIBUTE_MAX = 200  # it becomes a file name
STORE_NAME = r"/[0-9a-z]{32}-[A-Za-z0-9+._?=-]{1,211}"

DETAILS_MAX = 20_000  # characters

DAY = 24 * 60 * 60
CHECK_AGAIN_AFTER = DAY  # for a nixpkgs that can change without a new name
FREE_SPACE_LEFT = 512 * 1024**2  # stays free after a download
FREE_SPACE_LEFT_UNFREE = 1024**3  # the size of the vendor files is unknown
CANCEL_GRACE = 0.15  # seconds; see hand_over
STOP_TIMEOUT = 10  # seconds that Nix has to end

NIX_FEATURES = ["--extra-experimental-features", "nix-command flakes"]

# The lookup runs before anyone was asked. So the code in nixpkgs may not build
# anything or use the network.
LOOKUP_LIMITS = ["--option", "allow-import-from-derivation", "false"]
LOOKUP_LIMITS += ["--option", "restrict-eval", "true", "--option", "allowed-uris", ""]
LOOKUP_LIMITS += ["--option", "substitute", "false"]
# No option covers builtins.getFlake. It uses the proxy, or programs such as git from
# PATH, so the lookup gets a proxy that does not exist and no programs.
DEAD_PROXY = "http://127.0.0.1:1"

# The configuration of the user and overlays are left out, so that the result
# depends on nixpkgs only and can be remembered. `meta` comes first: the paths of
# a broken or insecure package cannot be evaluated.
LOOKUP = """
{ nixpkgs, attribute }:
let
  pkgs = import (/. + nixpkgs) {
    config = { allowUnfree = true; };
    overlays = [ ];
  };
  inherit (pkgs) lib;
  package = lib.attrByPath (lib.splitString "." attribute) null pkgs;
  meta = package.meta or { };
  program = lib.getBin package;
  plain = builtins.unsafeDiscardStringContext;
  # What flatnix builds its wrapper from: the outputs that a profile would install, also
  # of propagated packages
  outputs = package: lib.unique ([ (lib.head package.outputs) ] ++ package.meta.outputsToInstall or [ ]);
  paths = package: map (output: plain package.${output}.outPath) (outputs package);
  propagated = lib.filter lib.isDerivation (package.propagatedUserEnvPkgs or [ ]);
  text = value: if builtins.isString value then plain value else null;
  first = value: if builtins.isList value && value != [ ] then builtins.head value else value;
in
if !(lib.isDerivation package) then
  { status = "missing"; }
else if meta.insecure or false || meta.knownVulnerabilities or [ ] != [ ] then
  {
    status = "insecure";
    details = builtins.filter builtins.isString (meta.knownVulnerabilities or [ ]);
  }
else if meta.unsupported or false then
  { status = "unsupported"; }
else if meta.broken or false then
  { status = "broken"; }
else
  {
    status = "ok";
    name = plain (lib.getName package);
    version = plain (lib.getVersion package);
    description = text (meta.description or null);
    homepage = text (first (meta.homepage or null));
    unfree = meta.unfree or false;
    program = text (meta.mainProgram or null);
    outpath = plain program.outPath;
    output = program.outputName;
    drv = plain package.drvPath;
    system = pkgs.stdenv.hostPlatform.system;
    fhs = package ? fhsenv;
    outputs = outputs package;
    paths = lib.unique (lib.concatMap paths ([ package ] ++ propagated));
  }
"""


class Failure(Exception):
    """The app cannot be started. `message` is one sentence for the user."""

    def __init__(self, code, message, details=""):
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details.strip()[-DETAILS_MAX:]


class Cancelled(Failure):
    def __init__(self, number=signal.SIGTERM):
        super().__init__("cancelled", "Cancelled, nothing was started.")
        self.number = number


# ----------------------------------------------------------------------------
# Requests to stop
# ----------------------------------------------------------------------------

STOP_SIGNALS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
_stop_pipe = None  # gets the number of the signal, None when used as a library
_events_pipe = None  # where the events go, None without --events


def stop_signals():
    """Without SIGHUP under `nohup`, which ignores it for the app as well."""
    ignored = signal.getsignal(signal.SIGHUP) == signal.SIG_IGN
    return [n for n in STOP_SIGNALS if not (ignored and n == signal.SIGHUP)]


def catch_stop_signals():
    """From now on, signals only end the work where check_stop or wait_for runs.

    An exception out of a handler could hit between the start of a process and the
    moment it is known, and leave it running unseen.
    """
    global _stop_pipe
    if _stop_pipe is None:
        _stop_pipe, writer = os.pipe2(os.O_NONBLOCK | os.O_CLOEXEC)
        signal.set_wakeup_fd(writer, warn_on_full_buffer=False)
    for number in stop_signals():
        signal.signal(number, lambda *_: None)


def wait_for(descriptors=(), timeout=None):
    """Wait until something can be read. Returns the descriptors that can be.

    Raises Cancelled if asked to stop, or if nobody reads the events any more.
    """
    poll = select.poll()
    for descriptor in descriptors:
        poll.register(descriptor, select.POLLIN)
    if _stop_pipe is not None:
        poll.register(_stop_pipe, select.POLLIN)
    if _events_pipe is not None:
        poll.register(_events_pipe, 0)  # only reports that the reader has gone
    ready = [
        descriptor
        for descriptor, _ in poll.poll(None if timeout is None else timeout * 1000)
    ]
    if _stop_pipe in ready:
        raise Cancelled(os.read(_stop_pipe, 512)[0])
    if _events_pipe in ready:
        raise Cancelled(signal.SIGPIPE)
    return ready


def check_stop():
    wait_for(timeout=0)


def ends_with_parent():
    """For Popen(preexec_fn=...): a program that gets SIGTERM when this process ends.

    Otherwise a killed command leaves its downloads and windows behind.
    """
    import ctypes  # only here, because searching does not need it

    prctl = ctypes.CDLL(None, use_errno=True).prctl
    parent = os.getpid()

    def in_child():
        prctl(1, signal.SIGTERM, 0, 0, 0)  # PR_SET_PDEATHSIG
        if os.getppid() != parent:  # it ended before the line above
            os._exit(1)

    return in_child


# ----------------------------------------------------------------------------
# Output
# ----------------------------------------------------------------------------


def human_size(count):
    if count < 1_000_000:
        return "less than 1 MB"
    if count < 1_000_000_000:
        return f"{count / 1_000_000:.0f} MB"
    return f"{count / 1_000_000_000:.1f} GB"


def size_text(plan):
    count, unpacked = plan["download_bytes"], plan["unpacked_bytes"]
    if count == 0:
        text = "Already on this computer, nothing to download."
        return f"Proprietary. {text}" if plan["unfree"] else text
    if plan["unfree"]:
        return "Proprietary. Fetched from the vendor and prepared on this computer. Size unknown."
    if count is None:
        return "Download size unknown."
    text = f"Download: {human_size(count)}"
    return f"{text}, needs {human_size(unpacked)} on disk" if unpacked else text


def sandbox_text(plan):
    """What the sandbox of flatnix does to this app, or an empty text without flatnix."""
    box = plan.get("sandbox")
    if not box:
        return ""
    text = "Runs in the sandbox of flatnix, "
    if box["app_id"]:
        text += f"with the permissions of {box['app_id']} on Flathub."
    else:
        text += "without internet, sound or access to your files."
    if box["tools_bytes"]:
        size = human_size(box["tools_bytes"])
        text += f" The sandbox can need another {size} of build tools."
    return text


def status_text(app):
    """What a result of the search costs. The same words as in the Noctalia plugin."""
    if app["state"] == "ready":
        return "Ready"
    if app["needs_module"]:
        return "Needs a system setting"
    if app["limited"]:
        return "Limited in the sandbox"
    if app["unfree"]:
        return "Proprietary"
    if app["size_upto"]:
        return f"Up to {human_size(app['size_upto'])}"
    return "Size unknown"


class Events:
    """One JSON object per line, on a descriptor that the app does not get."""

    def __init__(self):
        global _events_pipe
        sys.stdout.flush()
        self.descriptor = fcntl.fcntl(sys.stdout.fileno(), fcntl.F_DUPFD_CLOEXEC, 3)
        _events_pipe = self.descriptor

    def __call__(self, event, **fields):
        line = json.dumps({"event": event, **fields}) + "\n"
        data = line.encode()
        try:
            while data:
                data = data[os.write(self.descriptor, data) :]
        except BrokenPipeError:
            # Nobody is watching any more, so do not surprise anyone with an app
            raise Cancelled(signal.SIGPIPE) from None

    def detach_app(self):
        """Give the app nothing that ends or fills up when the reader leaves."""
        null = os.open(os.devnull, os.O_RDWR)
        os.dup2(null, 0)
        os.dup2(null, 1)
        with contextlib.suppress(OSError):
            if stat.S_ISFIFO(os.fstat(2).st_mode):
                os.dup2(null, 2)
        with contextlib.suppress(OSError):
            os.setsid()


class Text:
    """The same for people, on stderr."""

    def __init__(self):
        self.last = None

    def __call__(self, event, **fields):
        line = None
        if event == "lookup":
            line = "Looking the app up…"
        elif event == "plan":
            line = self.plan(fields)
        elif event == "progress":
            line = fields["text"]
            if fields["percent"] is not None:
                line += f": {fields['percent'] // 10 * 10}%"
        elif event == "error":
            line = f"deferred-apps: {fields['message']}"
            if fields["details"]:
                line += "\n\n" + fields["details"]
        if line and line != self.last:
            print(printable(line), file=sys.stderr, flush=True)
            self.last = line

    @staticmethod
    def plan(plan):
        lines = [" ".join(filter(None, (plan["name"], plan["version"])))]
        lines += [plan[key] for key in ("description", "homepage") if plan[key]]
        lines.append(size_text(plan))
        lines += filter(None, [sandbox_text(plan)])
        lines.append(f"nixpkgs: {plan['nixpkgs']}")
        if plan["warning"]:
            lines.append(plan["warning"])
        return "\n".join(map(one_line, lines))

    def detach_app(self):
        pass


def printable(text):
    return "".join(c if c.isprintable() or c == "\n" else " " for c in text)


def one_line(text, limit=300):
    """For text from outside. Characters that change the direction become spaces."""
    text = " ".join(printable(str(text or "")).split())
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


# ----------------------------------------------------------------------------
# Files
# ----------------------------------------------------------------------------


def base_directory(variable, default):
    # The specification says to ignore relative paths
    path = os.environ.get(variable) or ""
    return (
        path if path.startswith("/") else os.path.join(os.path.expanduser("~"), default)
    )


def state_directory(*parts):
    return os.path.join(
        base_directory("XDG_STATE_HOME", ".local/state"), "deferred-apps", "get", *parts
    )


def cache_directory(*parts):
    if sandbox.is_used():
        return os.path.join(sandbox.directory(), *parts)
    return os.path.join(
        base_directory("XDG_CACHE_HOME", ".cache"), "deferred-apps", "get", *parts
    )


def accepted_directory(box):
    """The accepted apps, and with flatnix their wrappers."""
    return cache_directory("accepted") if box else state_directory("accepted")


def read_json(path):
    """The object in this file, or None. A damaged file counts as missing."""
    try:
        # Without O_NONBLOCK, opening a named pipe would wait forever
        descriptor = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK)
        with open(descriptor, encoding="utf-8") as file:
            if not stat.S_ISREG(os.fstat(descriptor).st_mode):
                return None
            value = json.load(file)
    except (OSError, ValueError, RecursionError):
        return None
    return value if isinstance(value, dict) else None


def write_json(path, value):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    temporary = f"{path}.{os.getpid()}.tmp"
    with contextlib.suppress(FileNotFoundError):
        os.unlink(temporary)
    try:
        # "x" does not follow a link that an app has put here
        with open(temporary, "x", encoding="utf-8") as file:
            json.dump(value, file)
        os.replace(temporary, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(temporary)
        raise


def is_store_path(value, suffix=""):
    pattern = re.escape(STORE_DIR) + STORE_NAME + re.escape(suffix)
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


# ----------------------------------------------------------------------------
# Index
# ----------------------------------------------------------------------------


def load_index():
    return search.load_index()


def suggestion(text, index):
    """What to type instead, for people who know only the name of the app."""
    # Without any letters, such as "???", the search has all apps
    best = search.rank(text, index)[:1] if search.split(text) else []
    return f"Did you mean: deferred-apps open {best[0]}" if best else ""


def index_entry(attribute):
    try:
        index = load_index()
        entry = index.get(attribute)
        if entry is not None and not isinstance(entry["name"], str):
            raise TypeError(f"the name of {attribute} is not a text")
        if entry is None:
            hint = suggestion(attribute, index)
    except (OSError, ValueError, LookupError, TypeError, AttributeError) as error:
        raise Failure(
            "failed", "The list of apps could not be read.", repr(error)
        ) from None
    if entry is None:
        raise Failure("not-in-index", "This app is not in the list of apps.", hint)
    if len(attribute) > ATTRIBUTE_MAX or not ATTRIBUTE_RE.fullmatch(attribute):
        raise Failure("not-in-index", "This is not the name of an app.")
    return entry


# ----------------------------------------------------------------------------
# flatnix
# ----------------------------------------------------------------------------


def sandbox_for(entry):
    """The sandbox that this app has to start in, or None on a computer without flatnix."""
    app_id = entry.get("app_id")
    return sandbox.find(app_id if isinstance(app_id, str) else None)


FLATNIX_OFF = Failure(
    "flatnix",
    "flatnix puts the apps of this computer in a sandbox, but not picked apps yet.",
    "Add this to your configuration, on NixOS to that of the system, and rebuild:\n\n"
    "security.flatnix.imperativeRun.enable = true;",
)


def check_sandbox(box):
    """Ask flatnix if it can wrap apps, before the user is asked anything."""
    if box.command is None:
        raise Failure(
            "flatnix",
            "flatnix puts the apps of this computer in a sandbox, but its command is unknown.",
            "Turn the search on in Home Manager, next to flatnix:\n\n"
            "programs.deferredApps.search.enable = true;",
        )
    if not os.path.exists(box.command):
        # For example if flatnix is only turned on in the Home Manager of a NixOS that
        # has its module. Then flatnix leaves the command to NixOS.
        raise Failure(
            "flatnix",
            "flatnix puts the apps of this computer in a sandbox, but its command is missing.",
            "Add this to the configuration of NixOS and rebuild:\n\n"
            "security.flatnix.enable = true;\n"
            "security.flatnix.imperativeRun.enable = true;\n\n"
            f"Not found: {box.command}",
        )
    # It looks at its own settings first, and then does not find this flake
    _, output = nix_output([box.command, "run", "--print-wrapper", "/nonexistent#app"])
    if "imperativeRun" in output:
        raise FLATNIX_OFF
    if "unknown command" in output:
        raise Failure(
            "flatnix",
            "flatnix is too old to put picked apps in its sandbox.",
            f"There is no command: {box.command} run",
        )


# ----------------------------------------------------------------------------
# Which nixpkgs
# ----------------------------------------------------------------------------


@dataclass
class Nixpkgs:
    ref: str
    key: str  # names the directory with the remembered lookups
    label: str  # revision, or what else tells the version
    pinned: bool
    path: str | None = None  # directory to import; None: ask Nix for it

    @property
    def warning(self):
        if self.pinned:
            return None
        return "This nixpkgs is not pinned to a revision, so the version of the app can change."


def short_hash(text):
    return hashlib.sha256(text.encode()).hexdigest()[:32]


def nixpkgs_at_path(path, revision=None, ref=None):
    real = os.path.realpath(path)
    in_store = real.startswith(STORE_DIR + "/")
    if in_store:
        # The name of a store path changes with its content
        label = revision or real.removeprefix(STORE_DIR + "/")
    else:
        label = ref or path
    return Nixpkgs(ref or path, short_hash(real), label, in_store, real)


def nixpkgs_from_ref(ref):
    if ref.startswith("/"):
        return nixpkgs_at_path(ref)
    try:
        url = urlsplit(ref)
    except ValueError:
        url = None
    if url is None or ref.startswith("-") or not ref.isprintable():
        raise Failure(
            "failed", "The setting DEFERRED_APPS_NIXPKGS is not a valid reference.", ref
        )
    query = parse_qs(url.query)
    revision = (query.get("rev") or [None])[0]
    if url.scheme == "path" and url.path.startswith("/"):
        return nixpkgs_at_path(unquote(url.path), revision, ref)
    if url.scheme == "github" and not revision:
        match = re.search(r"/([0-9a-f]{40})$", url.path)
        revision = match and match[1]
    if ref == "nixpkgs" or ref == "flake:nixpkgs":
        return nixpkgs_from_registry()
    pinned = bool(revision or query.get("narHash"))
    return Nixpkgs(ref, short_hash(ref), revision or ref, pinned)


def is_branch(reference):
    """Does an entry of a registry name a branch or a revision?"""
    return bool(reference.get("ref") or reference.get("rev"))


def nixpkgs_from_registry():
    """Read the registries directly: this happens at every start and search."""
    if sandbox.is_used():
        user, system = sandbox.CONFIG, sandbox.SYSTEM_NIX
    else:
        user = base_directory("XDG_CONFIG_HOME", ".config")
        system = os.environ.get("NIX_CONF_DIR") or "/etc/nix"
    files = [os.path.join(system, "registry.json")]
    if user:
        files.insert(0, os.path.join(user, "nix/registry.json"))
    targets = {}
    for file in files:
        flakes = (read_json(file) or {}).get("flakes")
        for entry in flakes if isinstance(flakes, list) else []:
            with contextlib.suppress(AttributeError, KeyError, TypeError):
                # An entry for one branch, such as nixpkgs/nixos-25.11, is only for that
                if is_branch(entry["from"]):
                    continue
                # The first file wins
                targets.setdefault(entry["from"]["id"], entry["to"])

    name = "nixpkgs"
    target = targets.pop(name, None)
    while (
        isinstance(target, dict)
        and target.get("type") == "indirect"
        and not is_branch(target)
    ):
        name = str(target.get("id"))
        target = targets.pop(name, None)  # pop, so that a circle ends
    if not isinstance(target, dict):
        return Nixpkgs(
            f"flake:{name}", short_hash(f"flake:{name}"), f"flake:{name}", False
        )

    revision = target.get("rev")
    if target.get("type") == "path" and str(target.get("path")).startswith("/"):
        return nixpkgs_at_path(target["path"], revision, f"path:{target['path']}")
    where = "/".join(str(target[k]) for k in ("owner", "repo", "ref") if target.get(k))
    return Nixpkgs(
        f"flake:{name}",
        short_hash(json.dumps(target, sort_keys=True)),
        str(revision or where or target.get("url") or f"flake:{name}"),
        bool(revision or target.get("narHash")),
    )


def find_nixpkgs():
    ref = os.environ.get("DEFERRED_APPS_NIXPKGS")
    return nixpkgs_from_ref(ref) if ref else nixpkgs_from_registry()


# ----------------------------------------------------------------------------
# Running Nix
# ----------------------------------------------------------------------------

# The same as in cli/deferred-apps.py. It also covers the title of a window.
ANSI_RE = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)?|.)")
NETWORK_RE = re.compile(
    r"Could(?: not|n't) (?:resolve|connect)|Failed to connect|Network is unreachable"
    r"|Temporary failure in name resolution|Timeout was reached|Connection timed out"
    r"|have Internet access"
)
INTERRUPTED_RE = re.compile(
    r"unable to download '|\(curl error: |Connection reset by peer"
)
# What a cache says when it is down. A cache without access rights answers 401 or 403,
# and trying again does not help then.
CACHE_DOWN_RE = re.compile(r"unable to download '[^']*': (?!HTTP error 4(?!08|29))")
# A proprietary app and its vendor files. With more, parts of nixpkgs are missing.
FEW_BUILDS = 10
INTERRUPTED = "interrupted", "The download was interrupted. Please try again."
DISK_RE = re.compile(r"No space left on device|Disk quota exceeded|disk is full")
DAEMON_RE = re.compile(
    r"cannot connect to socket|not allowed to connect|cannot open connection to remote"
)


def nix_environment(offline=False):
    if sandbox.is_used():
        environment = sandbox.environment()
        if is_offline():  # flatnix can need build tools
            environment["NIX_CONFIG"] = "substitute = false"
    else:
        environment = {
            name: value
            for name, value in os.environ.items()
            # These would change what the lookup finds
            if name not in ("NIX_PATH", "NIXPKGS_CONFIG")
            and not name.startswith("NIXPKGS_ALLOW_")
        }
    environment["LC_ALL"] = "C"  # failures are recognised by their English text
    if offline:
        for name in [n for n in environment if n.lower().endswith("_proxy")]:
            del environment[name]
        for name in ("http_proxy", "https_proxy", "all_proxy"):
            environment[name] = DEAD_PROXY
        environment["PATH"] = "/nonexistent"
    return environment


def stop_process(process):
    # flatnix runs Nix itself, so the whole group has to end
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(STOP_TIMEOUT)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()


def run_nix(command, on_line, offline=False):
    """Run Nix and hand over each line that it writes. Returns the exit status."""
    import shutil  # only here, because searching does not need it

    check_stop()
    path = sandbox.nix_path() if sandbox.is_used() else None  # None: PATH
    try:
        process = subprocess.Popen(
            [shutil.which(command[0], path=path) or command[0], *command[1:]],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            env=nix_environment(offline),
            process_group=0,
            preexec_fn=ends_with_parent(),  # noqa: PLW1509 - no threads
        )
    except FileNotFoundError:
        raise Failure(
            "failed", "Nix was not found.", f"Not in {path or 'PATH'}: {command[0]}"
        ) from None
    except OSError as error:
        raise Failure("failed", "Nix could not be started.", str(error)) from None
    descriptor = process.stdout.fileno()
    partial = b""
    try:
        while True:
            wait_for([descriptor])
            data = os.read(descriptor, 65536)
            *lines, partial = (partial + data).split(b"\n")
            for line in lines:
                on_line(line.decode(errors="replace"))
            if not data:
                break
        if partial:
            on_line(partial.decode(errors="replace"))
        return process.wait()
    finally:
        if process.poll() is None:
            stop_process(process)
        process.stdout.close()


def nix_output(command, offline=False):
    lines = []
    status = run_nix(command, lines.append, offline)
    return status, "\n".join(lines)


def split_warnings(messages):
    """Nix goes on after a warning, so only the errors tell why it failed."""
    errors, warnings, target = [], [], None
    begin = 0  # of the last warning
    for line in messages.splitlines():
        if line.startswith("warning:"):
            target, begin = warnings, len(warnings)
        elif line.startswith("error:") or target is None:
            target = errors
        target.append(line)
        # Not the last try. Nix can print the answer of the server before these words.
        if target is warnings and "retrying in" in line:
            del warnings[begin:]
    return "\n".join(errors), "\n".join(warnings)


def explain(messages, what):
    """Turn the messages of a failed Nix command into a Failure."""
    errors, warnings = split_warnings(messages)
    if DAEMON_RE.search(messages):
        if re.search(r"ermission denied|not allowed to connect", messages):
            return Failure("failed", "The Nix daemon refused this user.", messages)
        return Failure("daemon", "The Nix daemon is not running.", messages)
    if DISK_RE.search(messages):
        return Failure("disk", "The disk is full.", messages)
    if re.search(
        r"substituter that can build it|build these paths|is not valid", errors
    ):
        errors += warnings  # which tell why no cache had it
    if NETWORK_RE.search(errors):
        return Failure("offline", "There is no connection to the server.", messages)
    if INTERRUPTED_RE.search(errors):
        return Failure(*INTERRUPTED, messages)
    return Failure("failed", what, messages)


# ----------------------------------------------------------------------------
# Lookup
# ----------------------------------------------------------------------------


def is_offline():
    """The same variable as for the launchers."""
    return os.environ.get("DEFERRED_APPS_OFFLINE") == "1"


def refuse_offline():
    if is_offline():
        raise Failure(
            "offline", "Downloads are turned off.", "DEFERRED_APPS_OFFLINE=1 is set."
        )


def locate(nixpkgs):
    """The directory to import. Downloads nixpkgs if it is not here yet."""
    if nixpkgs.path is None:
        refuse_offline()
        status, output = nix_output(
            ["nix", *NIX_FEATURES, "flake", "metadata", "--json", nixpkgs.ref]
        )
        found = last_json(output)
        path = found.get("path") if found else None
        if status != 0 or not isinstance(path, str) or not path.startswith("/"):
            raise explain(output, "nixpkgs could not be downloaded.")
        nixpkgs.path = path
    if not os.path.exists(os.path.join(nixpkgs.path, "default.nix")):
        raise Failure("failed", "nixpkgs was not found on this computer.", nixpkgs.path)
    return nixpkgs.path


def last_json(output):
    """The object among the lines, which can also be warnings."""
    for line in reversed(output.splitlines()):
        if line.startswith("{"):
            with contextlib.suppress(ValueError):
                value = json.loads(line)
                if isinstance(value, dict):
                    return value
    return None


def last_error(output):
    """Without the trace of Nix before it, which also prints the code that ran."""
    return output.rpartition("error:")[2]


def is_text(value):
    return value is None or isinstance(value, str)


def is_complete(found):
    return (
        isinstance(found, dict)
        and isinstance(found.get("name"), str)
        and all(
            is_text(found.get(k))
            for k in ("version", "description", "homepage", "program")
        )
        and isinstance(found.get("unfree"), bool)
        and is_store_path(found.get("outpath"))
        and is_store_path(found.get("drv"), ".drv")
        and isinstance(found.get("output"), str)
        and isinstance(found.get("system"), str)
        and isinstance(found.get("fhs"), bool)
        and is_list_of(is_output_name, [found["output"]])
        and is_list_of(is_output_name, found.get("outputs"))
        and is_list_of(is_store_path, found.get("paths"))
    )


def is_output_name(value):
    return (
        isinstance(value, str)
        and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_+-]*", value) is not None
    )


def is_list_of(is_valid_item, value):
    return isinstance(value, list) and bool(value) and all(map(is_valid_item, value))


def is_recent(nixpkgs, when):
    if nixpkgs.pinned:
        return True
    # In this order, because a huge number cannot be subtracted
    return (
        isinstance(when, (int, float))
        and when <= time.time()
        and when > time.time() - CHECK_AGAIN_AFTER
    )


def lookup_file(nixpkgs, attribute):
    return cache_directory(nixpkgs.key, f"{attribute}.json")


def remembered_lookup(nixpkgs, attribute):
    found = read_json(lookup_file(nixpkgs, attribute))
    if not is_complete(found) or not is_recent(nixpkgs, found.get("time")):
        return None
    # Garbage collection removes the derivation, and only a lookup writes it again
    if found["unfree"] and not any(
        map(os.path.exists, (found["outpath"], found["drv"]))
    ):
        return None
    return found


REFUSED = {
    "missing": ("missing", "Your nixpkgs does not have this app."),
    "insecure": ("insecure", "This app has known security problems."),
    "unsupported": ("broken", "This app does not run on this kind of computer."),
    "broken": ("broken", "This app is marked as broken in your nixpkgs."),
}


def look_up(nixpkgs, attribute):
    """Ask nixpkgs about one app. Takes seconds, so the answer is remembered."""
    path = locate(nixpkgs)
    status, output = nix_output(
        ["nix-instantiate", "--eval", "--strict", "--json", "--read-write-mode"]
        + [*LOOKUP_LIMITS, "-I", f"nixpkgs={path}"]
        + ["--expr", LOOKUP, "--argstr", "nixpkgs", path]
        + ["--argstr", "attribute", attribute],
        offline=True,
    )
    found = last_json(output)
    if status != 0 or found is None:
        raise explain_lookup(output)
    state = found.get("status")
    if state in REFUSED:
        details = found.get("details") or [attribute]
        raise Failure(*REFUSED[state], "\n".join(map(str, details)))
    if state != "ok" or not is_complete(found):
        raise Failure("failed", "Nix gave an answer that makes no sense.", output)
    found["time"] = time.time()
    # Without the file, the next start only takes longer
    with contextlib.suppress(OSError):
        write_json(lookup_file(nixpkgs, attribute), found)
    return found


# What nixpkgs says -> code and sentence
LOOKUP_ERRORS = {
    r"known vulnerabilities|marked as insecure|- insecure:": (
        "insecure",
        "This app, or a part of it, has known security problems.",
    ),
    r"not available on the requested hostPlatform|- unsupported:": REFUSED[
        "unsupported"
    ],
    r"marked as broken|- broken:": (
        "broken",
        "This app, or a part of it, is marked as broken in your nixpkgs.",
    ),
    r"has been (?:removed|renamed|replaced)|was (?:removed|renamed)": (
        "missing",
        "Your nixpkgs does not have this app any more.",
    ),
}


def explain_lookup(output):
    # First, because a warning about the disk must not hide a security problem
    for pattern, reason in LOOKUP_ERRORS.items():
        if re.search(pattern, last_error(output)):
            return Failure(*reason, output)
    return explain(output, "Your nixpkgs could not look this app up.")


# ----------------------------------------------------------------------------
# What a download would do
# ----------------------------------------------------------------------------

SIZE_RE = re.compile(r"fetched \(([0-9.]+) (\w+) download, ([0-9.]+) (\w+) unpacked\)")
UNITS = {"B": 1, "KiB": 1024, "MiB": 1024**2, "GiB": 1024**3, "TiB": 1024**4}


@dataclass
class Transfer:
    download_bytes: int | None = 0
    unpacked_bytes: int | None = 0
    builds: int = 0


def is_valid(path):
    """Failed builds leave files behind, so an existing path is not enough."""
    if not os.path.exists(path):
        return False
    status, output = nix_output(["nix-store", "--check-validity", path])
    if status != 0 and "is not valid" not in output:
        raise explain(output, "Nix could not be asked about this app.")
    return status == 0


def needed(found, box):
    """The store paths that a start needs. flatnix builds its wrapper from more of them."""
    return list(dict.fromkeys([found["outpath"], *(found["paths"] if box else [])]))


def targets(found, box):
    """What Nix has to realise: a finished copy, or the way to make one."""
    if not found["unfree"]:
        return needed(found, box)
    outputs = [found["output"], *(found["outputs"] if box else [])]
    return [f"{found['drv']}!{','.join(dict.fromkeys(outputs))}"]


def examine(found, box):
    """Ask Nix what a download would do. Raises a Failure if it cannot work."""
    status, output = nix_output(
        ["nix-store", "--realise", "--dry-run", *targets(found, box)]
    )
    if status != 0:
        raise explain(output, "Nix could not be asked about this app.")

    size = SIZE_RE.search(output)
    builds = re.search(r"(?:these (\d+)|this) derivations? will be built", output)
    count = int(builds[1] or 1) if builds else 0
    # Nix only tells about caches that do not answer, and goes on without them. With the
    # setting `fallback`, it calls that an error.
    problems = "\n".join(split_warnings(output))
    if NETWORK_RE.search(problems) and not size:
        raise Failure("offline", "There is no connection to the server.", output)
    # A proprietary app does not need the cache if all it builds from is here
    alone = found["unfree"] and 0 < count <= FEW_BUILDS
    if CACHE_DOWN_RE.search(problems) and not size and not alone:
        raise Failure(*INTERRUPTED, output)
    # Nix says this and still reports success
    if "know how to build these paths" in output or (builds and not found["unfree"]):
        # Without space for its cache, Nix does not find what the binary caches have
        if DISK_RE.search(output):
            raise Failure("disk", "The disk is full.", output)
        raise Failure(
            "uncached",
            "This app is not available ready-made and would have to be built on this computer.",
            output,
        )
    transfer = Transfer(builds=count)
    if size:
        transfer.download_bytes = round(float(size[1]) * UNITS.get(size[2], 1))
        transfer.unpacked_bytes = round(float(size[3]) * UNITS.get(size[4], 1))
    elif "will be fetched" in output:
        transfer.download_bytes = transfer.unpacked_bytes = None
    if transfer.builds:
        # The number of Nix leaves out the vendor files, which are most of it
        transfer.download_bytes = None
    return transfer


def check_space(found, transfer):
    try:
        disk = os.statvfs(STORE_DIR)
    except OSError:
        return
    free = disk.f_bavail * disk.f_frsize
    margin = FREE_SPACE_LEFT_UNFREE if transfer.builds else FREE_SPACE_LEFT
    needed = (transfer.unpacked_bytes or 0) + margin
    if free < needed:
        raise Failure(
            "disk",
            "There is not enough free space on the disk.",
            f"{found['name']} needs {human_size(needed)}, and {human_size(free)} are free.",
        )


def make_plan(nixpkgs, attribute, found, transfer, box):
    tools = sandbox.FHS_TOOLS if found["fhs"] else 0
    return {
        "attribute": attribute,
        "name": found["name"],
        "version": found["version"],
        "description": found["description"],
        "homepage": found["homepage"],
        "unfree": found["unfree"],
        "download_bytes": transfer.download_bytes,
        "unpacked_bytes": transfer.unpacked_bytes,
        "will_build": transfer.builds > 0,
        "nixpkgs": nixpkgs.label,
        "warning": nixpkgs.warning,
        "outpath": found["outpath"],
        "sandbox": box and {"app_id": box.app_id, "tools_bytes": tools},
    }


# ----------------------------------------------------------------------------
# Accepted apps
# ----------------------------------------------------------------------------


def accepted_app(attribute, box, directory=None):
    """What was started before with the consent of the user, or None.

    The question told if the app gets a sandbox. So there is a new one if flatnix came
    or went.
    """
    directory = directory or accepted_directory(box)
    app = read_json(os.path.join(directory, f"{attribute}.json"))
    if (
        app is None
        or not is_store_path(app.get("outpath"))
        or not is_program_name(app.get("program"))
        or not isinstance(app.get("unfree"), bool)
        or is_store_path(app.get("wrapper")) != (box is not None)
    ):
        return None
    return app


def is_accepted(attribute):
    """Has the user agreed to this app before, with the sandbox of today?"""
    try:
        return accepted_app(attribute, sandbox_for(index_entry(attribute))) is not None
    except OSError:
        # Without a directory for the sandboxes. The start fails and tells about it.
        return False


def was_accepted(attribute, found, before, box):
    """Did the user agree to this app, with these permissions?"""
    if box is not None and before is None:
        # After a restart, `directory` of sandbox.py can be empty. The copy in the home
        # directory only saves the question. The wrapper is built again.
        before = accepted_app(attribute, box, state_directory("accepted"))
    return (
        before is not None
        and before["outpath"] == found["outpath"]
        and before.get("app_id") == (box and box.app_id)
    )


def is_current(nixpkgs, app):
    return app.get("key") == nixpkgs.key and is_recent(nixpkgs, app.get("time"))


def starts_at_once(nixpkgs, app, box):
    return app is not None and is_current(nixpkgs, app) and is_here(app, box)


def is_here(app, box):
    """Is everything on disk? A wrapper is only good for the settings it was built with."""
    if box is not None and app.get("sandbox") != box.key:
        return False
    return os.path.exists(app["wrapper"] if box else app["outpath"])


def ready_attributes():
    """Accepted before, still on disk, and looked up in the current nixpkgs."""
    try:
        files = os.listdir(accepted_directory(sandbox.is_used()))
    except OSError:
        return set()
    candidates = [
        name.removesuffix(".json") for name in files if name.endswith(".json")
    ]
    candidates = [name for name in candidates if ATTRIBUTE_RE.fullmatch(name)]
    if not candidates:
        return set()
    try:
        nixpkgs = find_nixpkgs()
    except Failure:
        return set()
    index = load_index()
    ready = set()
    for name in candidates:
        box = sandbox_for(index.get(name, {}))
        if starts_at_once(nixpkgs, accepted_app(name, box), box):
            ready.add(name)
    return ready


# ----------------------------------------------------------------------------
# Download
# ----------------------------------------------------------------------------


class Lock:
    """Only one start of an app downloads at a time, the others wait for it.

    The file holds the time of the last start after a download. Whoever was already
    waiting then has nothing left to do: picking twice must not start twice.
    """

    def __init__(self, attribute):
        directory = state_directory("locks")
        os.makedirs(directory, mode=0o700, exist_ok=True)
        # The start writes into this file. An app with access to the directory could
        # have put a link to another file here.
        flags = os.O_RDWR | os.O_CREAT | os.O_CLOEXEC | os.O_NOFOLLOW
        self.descriptor = os.open(
            os.path.join(directory, f"{attribute}.lock"), flags, 0o600
        )

    def take(self, report):
        waiting = False
        while True:
            try:
                fcntl.flock(self.descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return
            except BlockingIOError:
                if not waiting:
                    report(
                        "progress",
                        percent=None,
                        text="Waiting for a download that is running",
                    )
                    waiting = True
            wait_for(timeout=0.2)

    def started_since(self, began):
        try:
            last = int(os.pread(self.descriptor, 32, 0))
        except ValueError:
            return False
        # A time in the future comes from a clock that was wrong
        return began < last <= time.time_ns()

    def note_start(self):
        with contextlib.suppress(OSError):
            os.ftruncate(self.descriptor, 0)
            os.pwrite(self.descriptor, b"%d" % time.time_ns(), 0)

    def forget_start(self):
        with contextlib.suppress(OSError):
            os.ftruncate(self.descriptor, 0)


def is_busy(attribute):
    """Does another start hold the lock? Its download has already used space."""
    try:
        lock = Lock(attribute)
    except OSError:
        return False
    try:
        fcntl.flock(lock.descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    finally:
        os.close(lock.descriptor)
    return False


class DownloadLog:
    """Follows the JSON log of Nix and reports progress.

    Activity 100 copies a store path and 105 builds one. Result 105 is the progress
    of an activity, result 106 the expected total.
    """

    def __init__(self, report, transfer):
        self.report = report
        self.builds = transfer.builds > 0
        self.text = "Downloading"
        if transfer.download_bytes:
            self.text += f" {human_size(transfer.download_bytes)}"
        self.messages = []
        self.copied = {}
        self.expected = 0
        self.running = {}  # builds: activity -> does it fetch vendor files?
        self.last = None

    def show(self, percent, text):
        if (percent, text) != self.last:
            self.last = (percent, text)
            self.report("progress", percent=percent, text=text)

    def begin(self):
        if self.builds:
            self.show(None, "Downloading what is needed to prepare the app")
        else:
            self.show(0, self.text)

    def line(self, line):
        if not line.startswith("@nix "):
            self.messages.append(line)
            return
        try:
            entry = json.loads(line[5:])
            self.entry(entry, entry.get("action"), entry.get("type"))
        except (ValueError, TypeError, KeyError, IndexError, AttributeError):
            return  # a newer Nix may log other things

    def entry(self, entry, action, kind):
        if action == "msg":
            if entry["level"] <= 1:
                self.messages.append(ANSI_RE.sub("", entry["msg"]))
        elif action == "start" and kind == 100:
            self.copied[entry["id"]] = 0
        elif action == "start" and kind == 105:
            self.running[entry["id"]] = fetches_source(entry["fields"][0])
            self.show_build()
        elif action == "stop" and entry["id"] in self.running:
            del self.running[entry["id"]]
            self.show_build()
        elif action == "result" and kind == 106 and entry["fields"][0] == 100:
            self.expected = max(self.expected, entry["fields"][1])
        elif action == "result" and kind == 105 and entry["id"] in self.copied:
            self.copied[entry["id"]] = entry["fields"][0]
            if self.expected and not self.builds:
                percent = min(99, 100 * sum(self.copied.values()) // self.expected)
                percent = max(percent, (self.last or (0,))[0] or 0)
                # Unpacking and checking the last part can take several seconds
                self.show(
                    percent, self.text if percent < 99 else "Finishing the download"
                )

    def show_build(self):
        if any(self.running.values()):
            self.show(None, "Fetching from the vendor")
        elif self.running:
            self.show(None, "Preparing the app on this computer")


def fetches_source(derivation):
    """Only derivations with a known result, such as a vendor file, use the network."""
    if not is_store_path(derivation, ".drv"):
        return False
    try:
        with open(derivation, "rb") as file:
            start = file.read(4096)
    except OSError:
        return False
    return re.match(rb'Derive\(\[\("[^"]*","[^"]*","[^"]+"', start) is not None


def add_root(attribute, outpath):
    """Protect the app from garbage collection. It also works without."""
    link = state_directory("roots", attribute)
    if os.path.realpath(link) == outpath:
        return
    try:
        os.makedirs(os.path.dirname(link), mode=0o700, exist_ok=True)
        nix_output(
            ["nix-store", "--realise", outpath, "--add-root", link, "--indirect"]
        )
    except Cancelled:
        raise
    except (OSError, Failure):
        pass


def download(found, transfer, box, report):
    check_space(found, transfer)
    log = DownloadLog(report, transfer)
    log.begin()
    status = run_nix(
        ["nix-store", "--realise", *targets(found, box)]
        + ["--log-format", "internal-json"],
        log.line,
    )
    if status != 0 or not all(map(is_valid, needed(found, box))):
        messages = "\n".join(log.messages)
        failed = (
            "could not be prepared" if transfer.builds else "could not be downloaded"
        )
        raise explain(messages, f"{found['name']} {failed}.")


# ----------------------------------------------------------------------------
# The sandbox of flatnix
# ----------------------------------------------------------------------------


def nixpkgs_in_store(nixpkgs):
    """A copy of nixpkgs with a hash. `flatnix run` reads nothing without one."""
    path = os.path.realpath(locate(nixpkgs))
    if not is_store_path(path):
        copy = Nixpkgs(f"path:{quote(path)}", nixpkgs.key, nixpkgs.label, False)
        path = os.path.realpath(locate(copy))
    _, output = nix_output(["nix-store", "--query", "--hash", path])
    try:
        return path, sandbox.sri_hash(output.strip().rpartition("\n")[2])
    except ValueError:
        raise explain(output, "nixpkgs could not be read.") from None


def add_flake(files):
    """Put the files into the store, where nobody can change them any more."""
    # Even if this process is killed, nothing in there outlives the session
    runtime = os.environ.get("XDG_RUNTIME_DIR") or None
    with tempfile.TemporaryDirectory(prefix="deferred-apps-", dir=runtime) as directory:
        flake = os.path.join(directory, "deferred-apps-sandbox")
        os.mkdir(flake)
        for name, text in files.items():
            with open(os.path.join(flake, name), "w", encoding="utf-8") as file:
                file.write(text)
        status, output = nix_output(["nix-store", "--add", flake])
    path = output.strip().rpartition("\n")[2]
    if status != 0 or not is_store_path(path) or not sandbox.has_only(path, files):
        raise explain(output, "The sandbox could not be prepared.")
    return path


def wrap(nixpkgs, attribute, found, program, box, report):
    """Let flatnix build its wrapper. Returns the store path of the wrapper."""
    report("progress", percent=None, text="Preparing the sandbox")
    path, nar_hash = nixpkgs_in_store(nixpkgs)
    flake = add_flake(
        sandbox.flake_files(
            nixpkgs=path,
            narHash=nar_hash,
            system=found["system"],
            attribute=attribute,
            outpath=found["outpath"],
            program=program,
        )
    )
    app_id = ["--app-id", box.app_id] if box.app_id else []
    status, output = nix_output(
        [box.command, "run", "--print-wrapper", *app_id, f"path:{flake}"]
    )
    last = output.strip().rpartition("\n")[2]
    wrapper = sandbox.wrapper_of(last, STORE_DIR, program)
    if status == 0 and wrapper:
        return wrapper
    if "this is not the accepted package" in last_error(output):
        # A nixpkgs without a fixed revision has changed since the lookup
        with contextlib.suppress(OSError):
            os.unlink(lookup_file(nixpkgs, attribute))
        raise Failure(
            "failed", "Your nixpkgs has just changed. Please try again.", output
        )
    # What flatnix says itself is one line at the end
    if "imperativeRun" in last:
        raise FLATNIX_OFF
    if "not running it unsandboxed" in last:
        raise Failure(
            "sandbox",
            f"flatnix has no sandbox for {found['name']}, so it was not started.",
            output,
        )
    raise explain(output, f"The sandbox for {found['name']} could not be prepared.")


def commands_of(app, box, files):
    """The command to start, or several for an app that takes one file at a time.

    With flatnix, raises sandbox.Refused if the app has no sandbox.
    """
    if box is None:
        program = os.path.join(app["outpath"], "bin", app["program"])
        words = file_words(app["outpath"], program) if files else None
    else:
        wrapper = app["wrapper"]
        program = sandbox.sandboxed_program(wrapper, app["program"], box.app_id)
        # Only something that Nix has built or downloaded has references
        status, output = nix_output(["nix-store", "--query", "--references", wrapper])
        references = output.splitlines()
        if status != 0 or app["outpath"] not in references:
            raise sandbox.Refused(f"{wrapper} is not a wrapper of {app['outpath']}")
        words = files and sandbox.file_words(wrapper, app["program"], references)
    if not files:
        return [[program]]
    return entries.with_files(words or [program], files)


def file_words(outpath, program):
    """How the desktop entry of the app starts this program with a file, or None."""
    name = os.path.basename(program)
    found = []
    for file, keys, words in entries.read(os.path.join(outpath, "share/applications")):
        # The program can come after `env NAME=value`
        place = next(
            (i for i, w in enumerate(words) if os.path.basename(w) == name), None
        )
        if place is not None:
            found.append((file, keys, [program, *words[place + 1 :]]))
    return entries.best(found)


# ----------------------------------------------------------------------------
# Start
# ----------------------------------------------------------------------------


def user_environment():
    """The environment as it was given to this process.

    Python sets LC_CTYPE=C.UTF-8 if there is no language, or one that it does not find.
    """
    environment = dict(os.environ)
    with contextlib.suppress(OSError), open("/proc/self/environ", "rb") as file:
        given = re.search(rb"\0LC_CTYPE=([^\0]*)", b"\0" + file.read())
        environment.pop("LC_CTYPE", None)
        if given:
            environment["LC_CTYPE"] = os.fsdecode(given[1])
    return environment


def is_program_name(name):
    return (
        isinstance(name, str)
        and name not in ("", ".", "..")
        and not re.search(r"[/\0]", name)
    )


def desktop_programs(outpath):
    """Programs that the desktop entries of the package start."""
    for _, _, words in entries.read(os.path.join(outpath, "share/applications")):
        yield os.path.basename(words[0])


def find_program(found):
    """The name in nixpkgs is wrong or missing for some packages."""
    directory = os.path.join(found["outpath"], "bin")

    def works(name):
        path = os.path.join(directory, name)
        return (
            is_program_name(name) and os.path.isfile(path) and os.access(path, os.X_OK)
        )

    try:
        available = sorted(os.listdir(directory))
    except OSError:
        available = []
    windows = [n for n in desktop_programs(found["outpath"]) if works(n)]
    guesses = [found["program"], found["name"]]
    # nixpkgs often names the command line tool, such as HandBrakeCLI. The desktop
    # entries name what has a window.
    guesses = [*guesses, *windows] if found["program"] in windows else windows + guesses
    if len(available) == 1:
        guesses += available
    for name in guesses:
        if name and works(name):
            return name
    raise Failure(
        "failed",
        "The app is downloaded, but the program to start was not found.",
        f"Expected: {found['program'] or found['name']}\nAvailable: {' '.join(available) or 'none'}",
    )


def hand_over(commands, report, lock=None):
    """Become the app. Returns only by an exception, and then nothing was started.

    With several commands, the others start next to it.
    """
    command, *others = commands
    environment = user_environment()
    if sandbox.is_used():
        # The launcher of flatnix can ask Nix something outside of the sandbox
        environment["NIX_USER_CONF_FILES"] = os.devnull
    # A request that arrives from here on waits, until it is clear what it means
    signals = stop_signals()
    signal.pthread_sigmask(signal.SIG_BLOCK, signals)
    try:
        if lock is not None:
            lock.note_start()
        # The last check. Nothing slow, such as a file, may come before the report.
        check_stop()
        if pending := signal.sigpending() & set(signals):
            raise Cancelled(min(pending))
        report("starting")
    except BaseException:
        if lock is not None:
            lock.forget_start()  # so that whoever waits does not count on it
        signal.pthread_sigmask(signal.SIG_UNBLOCK, signals)
        raise
    if isinstance(report, Events):
        # The reader knows now that the app starts, so requests have no effect any
        # more. Unblock only after that, and before SIG_DFL: Linux keeps a blocked
        # signal waiting even if it is ignored.
        for number in signals:
            signal.signal(number, signal.SIG_IGN)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, signals)
        # Someone may press Cancel before "starting" has been read, and would
        # otherwise hit the app
        time.sleep(CANCEL_GRACE)
    report.detach_app()
    # The app inherits what is ignored or blocked. Python itself ignores the last two.
    for number in (*signals, signal.SIGPIPE, signal.SIGXFSZ):
        signal.signal(number, signal.SIG_DFL)
    # In a terminal, Ctrl+C counts up to here: it ends this process before the start
    signal.pthread_sigmask(signal.SIG_UNBLOCK, signals)
    try:
        for other in others:
            os.posix_spawn(other[0], other, environment)
        os.execve(command[0], command, environment)
    except OSError as error:
        if lock is not None:
            lock.forget_start()  # so that whoever waits does not count on it
        if error.errno == errno.ENOEXEC:
            why = "This system cannot run the program of this app."
        else:
            why = "This system did not allow the app to start."
        raise Failure("failed", why, f"{command[0]}: {error.strerror}") from None


# ----------------------------------------------------------------------------
# The whole way
# ----------------------------------------------------------------------------


def check(attribute):
    """Everything that can be refused without asking Nix."""
    entry = index_entry(attribute)
    if module := entry.get("needs_module"):
        lines = [f"{module} = true;"]
        if entry.get("unfree"):
            lines.append("nixpkgs.config.allowUnfree = true;")
        raise Failure(
            "needs-module",
            "This app only works after a change to your system configuration.",
            "On NixOS, add this to your configuration, often /etc/nixos/configuration.nix:\n\n"
            + "\n".join(lines)
            + "\n\nThen run: sudo nixos-rebuild switch",
        )
    return entry


def prepare(nixpkgs, attribute, box):
    """Look the app up. Returns what was found and what is missing on disk."""
    found = remembered_lookup(nixpkgs, attribute) or look_up(nixpkgs, attribute)
    if all(map(is_valid, needed(found, box))):
        return found, None
    refuse_offline()
    return found, examine(found, box)


# The new version may work another time. Others, such as "insecure", are about the app.
TEMPORARY_ERRORS = ("daemon", "disk", "interrupted", "offline", "uncached")


def start_again(app, box, report, files):
    """Start an accepted app. Returns if its wrapper has to be built again."""
    try:
        commands = commands_of(app, box, files)
    except sandbox.Refused:
        return
    hand_over(commands, report)


def run(attribute, accept, report, began=None, files=()):
    """Start the app. Returns an exit status only if that did not happen.

    `accept` is the store path that the user has agreed to, or True for any. `files` are
    absolute paths for the app to open.
    """
    files = list(files)
    began = time.time_ns() if began is None else began
    box = sandbox_for(check(attribute))
    nixpkgs = find_nixpkgs()
    before = accepted_app(attribute, box)
    if isinstance(accept, str) and before and before["outpath"] != accept:
        before = None  # the question was about another version
    if starts_at_once(nixpkgs, before, box):
        start_again(before, box, report, files)
    if box is not None:
        check_sandbox(box)

    report("lookup")
    try:
        found, missing = prepare(nixpkgs, attribute, box)
        if (
            missing is not None
            and before is not None
            and is_here(before, box)
            and not is_busy(attribute)
        ):
            check_space(found, missing)
    except Failure as failure:
        # The version from before nixpkgs changed is better than nothing
        if (
            failure.code in TEMPORARY_ERRORS
            and before is not None
            and is_here(before, box)
        ):
            report(
                "progress",
                percent=None,
                text=f"{failure.message} Starting the version that is already here",
            )
            start_again(before, box, report, files)
        raise

    # An app that was accepted and is still here. The path is the same, also when
    # nixpkgs has changed. After garbage collection there is a new question, and also if
    # the app would get the permissions of another app on Flathub.
    another = isinstance(accept, str) and accept != found["outpath"]
    known = not another and was_accepted(attribute, found, before, box)
    if missing is not None or not known:
        plan = make_plan(nixpkgs, attribute, found, missing or Transfer(), box)
        report("plan", **plan)
        if accept is not True and accept != found["outpath"]:
            return EXIT_NOT_ACCEPTED

    lock = Lock(attribute)
    lock.take(report)
    # The other start does not know the files
    if not files and lock.started_since(began):
        started = accepted_app(attribute, box)
        if started and started["outpath"] == found["outpath"]:
            report("starting")
            return EXIT_OK
    if missing is not None and not all(map(is_valid, needed(found, box))):
        download(found, missing, box, report)
    app = {
        "version": 1,
        "attribute": attribute,
        "outpath": found["outpath"],
        "program": find_program(found),
        "unfree": found["unfree"],
        "key": nixpkgs.key,
        "nixpkgs": nixpkgs.label,
        "time": found["time"],
    }
    if box is not None:
        app["wrapper"] = wrap(nixpkgs, attribute, found, app["program"], box, report)
        app["sandbox"] = box.key
        app["app_id"] = box.app_id
    try:
        commands = commands_of(app, box, files)
    except sandbox.Refused as refused:
        raise Failure(
            "sandbox",
            f"The sandbox for {found['name']} does not work, so it was not started.",
            str(refused),
        ) from None
    add_root(attribute, app.get("wrapper") or app["outpath"])
    write_json(state_directory("accepted", f"{attribute}.json"), app)
    if box is not None:
        write_json(os.path.join(accepted_directory(box), f"{attribute}.json"), app)
    hand_over(commands, report, lock)
    return EXIT_FAILED  # not reached


def main(argv=None):
    began = time.time_ns()
    parser = argparse.ArgumentParser(
        prog="deferred-apps run", description="Download and start an app."
    )
    parser.add_argument("attribute", metavar="ATTRIBUTE")
    consent = parser.add_mutually_exclusive_group()
    consent.add_argument(
        "--yes", action="store_true", help="accept whatever nixpkgs has for this app"
    )
    consent.add_argument(
        "--accept", metavar="OUTPATH", help="accept only this store path"
    )
    parser.add_argument(
        "--events", action="store_true", help="print one JSON object per event"
    )
    parser.add_argument(
        "--file",
        action="append",
        default=[],
        metavar="FILE",
        help="open this file, can be given more than once",
    )
    arguments = parser.parse_args(argv)

    catch_stop_signals()
    report = Events() if arguments.events else Text()
    try:
        try:
            accept = arguments.yes or arguments.accept
            files = list(map(os.path.abspath, arguments.file))
            status = run(arguments.attribute, accept, report, began, files)
        except OSError as error:
            code = "disk" if error.errno in (errno.ENOSPC, errno.EDQUOT) else "failed"
            message = (
                "The disk is full." if code == "disk" else "A file could not be used."
            )
            raise Failure(code, message, str(error)) from None
    except Failure as failure:
        with contextlib.suppress(Cancelled, OSError):
            report(
                "error",
                code=failure.code,
                message=failure.message,
                details=failure.details,
            )
        return 128 + failure.number if isinstance(failure, Cancelled) else EXIT_FAILED
    if status == EXIT_NOT_ACCEPTED and not arguments.events:
        print("Add --yes to download and start it.", file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main())
