#!/usr/bin/env python3
"""deferred-apps: see and manage the apps installed by Deferred Apps.

Every launcher ships a manifest, share/deferred-apps/apps.d/<name>.json. This
command reads the manifests of all profiles and asks Nix about the packages.

These rules hold everywhere in this file:
  - Text from a manifest is untrusted. `parse_manifest` checks everything that
    becomes a file name or an argument, and `clean` everything that is printed.
  - Only `clean` and `sandbox` remove something: links in our own GC root directory,
    and the stored answer of one app.
  - Only `stop` sends a signal: to a launcher of the same user, while it downloads.
And one for `rescue`: it changes no file and switches to nothing.
"""

import argparse
import contextlib
import errno
import fcntl
import json
import os
import pwd
import re
import select
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
from dataclasses import dataclass, field

# The build replaces this with the store directory of the Nix that built it
STORE_DIR = "/nix/store"

JSON_SCHEMA = 1
MANIFEST_SCHEMA = 1
MANIFEST_MAX_BYTES = 64 * 1024
MANIFEST_DIR = "deferred-apps/apps.d"

EXIT_OK = 0
EXIT_FAILED = 1
EXIT_USAGE = 2
EXIT_NO_SUCH_APP = 3
EXIT_NO_NIX = 4

EXIT_CODES_HELP = """\
exit codes:
  0  success
  1  something failed, or doctor found an error
  2  wrong usage, or a confirmation is needed (--yes)
  3  no such app
  4  Nix is missing or does not answer
"""

# Always use these with fullmatch: "$" also matches before a final newline.
# Names are part of a store path, so they cannot have other characters. A dot
# or a dash at the start would allow "..", hidden files and options.
NAME_RE = re.compile(r"[A-Za-z0-9+_?=][A-Za-z0-9+._?=-]{0,200}")
STORE_PATH_RE = re.compile(
    re.escape(STORE_DIR) + r"/[0-9a-z]{32}-[A-Za-z0-9+_?=][A-Za-z0-9+._?=-]{0,210}"
)
COPY_RE = re.compile(r"(/[A-Za-z0-9_][A-Za-z0-9._-]*)+/ready/[A-Za-z0-9+._?=-]+")
UPDATE_ROOT = ".update-"
# A directory of a launcher while it downloads, see make_temp_roots in wrappers/common.sh
DOWNLOAD_ROOTS_RE = re.compile(r"\.download-.+-[A-Za-z0-9]{6}")
FOLDER_NAME_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,99}")
FOLDER_PARENT_RE = re.compile(r"(/[A-Za-z0-9_][A-Za-z0-9._-]*)+")
ATTR_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_'+-]*(\.[A-Za-z0-9_][A-Za-z0-9_'+-]*)*")
# Printable ASCII without spaces and "#", which starts the attribute
FLAKE_REF_RE = re.compile(r"(?!-)[!\"$-~]{1,1000}")

LOGIN_RE = re.compile(r"(?<=:)//[^/\s'\"]*@")
ANSI_RE = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)?|.)")


class CliError(Exception):
    """Ends the command with a message and an exit code."""

    def __init__(self, message, code=EXIT_FAILED):
        super().__init__(message)
        self.code = code


# =============================================================================
# Output
# =============================================================================


def clean(text):
    """Make text safe for a terminal: escape control and invisible characters."""
    text = ANSI_RE.sub("", str(text))
    return "".join(
        c
        if c.isprintable()
        else c.encode("unicode_escape", "backslashreplace").decode()
        for c in text
    )


def say(text=""):
    print(clean(text))


def warn(text):
    sys.stdout.flush()  # keep the order when both go to the same place
    print("deferred-apps: " + clean(text), file=sys.stderr, flush=True)


def print_json(value):
    text = json.dumps({"schema": JSON_SCHEMA, **value}, ensure_ascii=False)
    # Python also writes what is no Unicode, such as the broken name of a file. Other
    # programs refuse all of the output then.
    text = text.encode("utf-8", "replace").decode("utf-8")
    # ASCII only, so control characters cannot reach the terminal either
    print(json.dumps(json.loads(text), indent=2))


def human_size(size):
    if size is None:
        return "-"
    if size < 1024:
        return f"{size} B"
    for unit in ("KiB", "MiB", "GiB", "TiB"):
        size /= 1024
        if size < 1024 or unit == "TiB":
            return f"{size:.1f} {unit}"


def print_table(header, rows):
    rows = [header] + [[clean(cell) for cell in row] for row in rows]
    widths = [max(len(row[i]) for row in rows) for i in range(len(header))]
    for row in rows:
        print("  ".join(cell.ljust(w) for cell, w in zip(row, widths)).rstrip())


def confirm(question, refusal):
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise CliError(refusal, EXIT_USAGE)
    try:
        return input(f"{clean(question)} [y/N] ").strip().lower() in ("y", "yes")
    except EOFError:
        return False


# =============================================================================
# Manifests and menu entries
# =============================================================================


@dataclass
class App:
    name: str
    display_name: str
    mode: str
    # Every output that the launcher needs. Empty in pname mode.
    out_paths: list
    drv_path: str | None
    flake_ref: str | None
    attr: str | None
    exe: str | None
    desktop_id: str | None
    cli_only: bool
    gc_root: bool
    # With keepFor: how long after the last start the GC root stays
    keep_for_hours: int | None
    # If an update is missing, the launcher starts the version that ran last
    updates_in_background: bool
    # With keepCompressed: a file that exists while the app can be unpacked
    compressed_copy: str | None
    # With flatnix.ask: the launcher asks if the app should run in the sandbox
    asks_for_sandbox: bool
    manifest: str

    @property
    def installable(self):
        return f"{self.flake_ref}#{self.attr}"

    @property
    def copy_state(self):
        """None if the app is not in keepCompressed, otherwise "ready" or "missing"."""
        if not self.compressed_copy:
            return None
        return "ready" if os.path.exists(self.compressed_copy) else "missing"


def parse_manifest(data, file_name):
    """Turn the content of a manifest into an App. Raises ValueError."""
    try:
        raw = json.loads(data)
    except (ValueError, RecursionError) as error:
        raise ValueError(f"not valid JSON ({error})") from None
    if not isinstance(raw, dict):
        # The caller treats every unusable manifest alike
        raise ValueError("not a JSON object")  # noqa: TRY004
    schema = raw.get("schema")
    if type(schema) is not int or schema != MANIFEST_SCHEMA:
        raise ValueError(
            f"schema {str(schema)[:20]} is not supported, expected {MANIFEST_SCHEMA}"
        )

    def text(key, pattern=None, required=False):
        value = raw.get(key)
        if value is None and not required:
            return None
        if not isinstance(value, str) or not value:
            raise ValueError(f"'{key}' must be a non-empty string")
        if pattern and not pattern.fullmatch(value):
            raise ValueError(f"'{key}' has an invalid value")
        return value

    def flag(key):
        value = raw.get(key)
        if value is not None and not isinstance(value, bool):
            raise ValueError(f"'{key}' must be true or false")
        return bool(value)

    keep_for_hours = raw.get("keepForHours")
    if keep_for_hours is not None and (
        type(keep_for_hours) is not int or not 0 < keep_for_hours < 10**8
    ):
        raise ValueError("'keepForHours' has an invalid value")

    name = text("name", NAME_RE, required=True)
    if file_name != f"{name}.json":
        raise ValueError("'name' does not match the file name")
    mode = raw.get("mode")
    if mode not in ("package", "pname"):
        raise ValueError('\'mode\' must be "package" or "pname"')
    is_package = mode == "package"

    out_path = text("outPath", STORE_PATH_RE, required=is_package)
    # Only launchers that need more than one output have this
    out_paths = raw.get("outPaths")
    if out_paths is None:
        out_paths = [out_path] if out_path else []
    elif (
        not isinstance(out_paths, list)
        or not out_paths
        or not all(
            isinstance(path, str) and STORE_PATH_RE.fullmatch(path)
            for path in out_paths
        )
    ):
        raise ValueError("'outPaths' has an invalid value")

    compressed_copy = text("compressedCopy", COPY_RE)
    if compressed_copy and (
        not is_package
        or os.path.basename(compressed_copy) != os.path.basename(out_path)
    ):
        raise ValueError("'compressedCopy' has an invalid value")

    drv_path = text("drvPath", STORE_PATH_RE)
    if drv_path and not drv_path.endswith(".drv"):
        raise ValueError("'drvPath' has an invalid value")

    return App(
        name=name,
        display_name=text("displayName") or name,
        mode=mode,
        out_paths=out_paths,
        drv_path=drv_path,
        flake_ref=text("flakeRef", FLAKE_REF_RE, required=not is_package),
        attr=text("attr", ATTR_RE, required=not is_package),
        exe=text("exe"),
        desktop_id=text("desktopId"),
        cli_only=flag("cliOnly"),
        gc_root=flag("gcRoot"),
        keep_for_hours=keep_for_hours,
        updates_in_background=text("updates") == "background",
        compressed_copy=compressed_copy,
        asks_for_sandbox=flag("sandboxQuestion"),
        manifest="",
    )


def read_small_file(path):
    # A FIFO would block, and only regular files make sense
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    with open(fd, "rb") as file:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError("not a regular file")
        data = file.read(MANIFEST_MAX_BYTES + 1)
    if len(data) > MANIFEST_MAX_BYTES:
        raise ValueError("too large")
    return data


def read_manifest(path):
    app = parse_manifest(read_small_file(path), os.path.basename(path))
    app.manifest = path
    return app


def user_name():
    """Without it, the apps of this user would look like removed ones."""
    try:
        return os.environ.get("USER") or pwd.getpwuid(os.getuid()).pw_name
    except KeyError:
        return ""


# Like wrappers/directories.sh, which also takes a relative path as it is
def data_home():
    return os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")


def state_home():
    return os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")


def manifest_dirs():
    """Where manifests can be, most important first."""
    home = os.path.expanduser("~")
    user = user_name()
    shares = [data_home()]
    shares += (os.environ.get("XDG_DATA_DIRS") or "").split(":")
    shares.append("/run/current-system/sw/share")
    if NAME_RE.fullmatch(user):
        shares.append(f"/etc/profiles/per-user/{user}/share")
    shares += [
        f"{home}/.nix-profile/share",
        f"{state_home()}/nix/profile/share",
        "/nix/var/nix/profiles/default/share",
    ]
    dirs = []
    seen = set()
    for share in shares:
        # The XDG specification says to ignore relative paths
        if not share.startswith("/"):
            continue
        directory = os.path.join(share, MANIFEST_DIR)
        real = os.path.realpath(directory)
        if real not in seen:
            seen.add(real)
            dirs.append(directory)
    return dirs


@dataclass
class Manifests:
    apps: dict = field(default_factory=dict)
    problems: list = field(default_factory=list)
    # Apps with gcRoot in any manifest, because NixOS and Home Manager can both have one
    rooted: set = field(default_factory=set)

    def add_problem(self, file, message):
        self.problems.append({"file": file, "message": message})


def load_manifests():
    result = Manifests()
    for directory in manifest_dirs():
        try:
            names = sorted(os.listdir(directory))
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError as error:
            result.add_problem(directory, error.strerror)
            continue
        for name in names:
            if not name.endswith(".json"):
                continue
            path = os.path.join(directory, name)
            try:
                app = read_manifest(path)
            except OSError as error:
                result.add_problem(path, error.strerror)
            except ValueError as error:
                result.add_problem(path, str(error))
            else:
                result.apps.setdefault(app.name, app)
                if app.gc_root:
                    result.rooted.add(app.name)
    result.apps = dict(sorted(result.apps.items()))
    return result


def select_apps(manifests, names):
    """The named apps, or all of them without names."""
    if not names:
        return list(manifests.apps.values())
    missing = [name for name in names if name not in manifests.apps]
    if missing:
        raise CliError(f"no such app: {', '.join(missing)}", EXIT_NO_SUCH_APP)
    return [manifests.apps[name] for name in dict.fromkeys(names)]


def report_problems(manifests, need_apps=True):
    count = len(manifests.problems)
    if count:
        warn(f"skipped {count} unusable manifest(s), see: deferred-apps doctor")
    if need_apps and not manifests.apps:
        warn("found no apps")


def read_menu_entry(path):
    """The keys of the group [Desktop Entry], or None if there is no such file."""
    try:
        if not os.path.isfile(path):
            return None
        with open(path, encoding="utf-8", errors="replace") as file:
            lines = [line.strip() for line in file.read(MANIFEST_MAX_BYTES).split("\n")]
    except OSError:
        return None
    values = {}
    for line in (
        lines[lines.index("[Desktop Entry]") + 1 :]
        if ("[Desktop Entry]" in lines)
        else []
    ):
        if line.startswith("["):
            break
        key, _, value = line.partition("=")
        values.setdefault(key.strip(), value.strip())
    return values


# =============================================================================
# Nix
# =============================================================================

NIX_FALLBACK_DIRS = ("/run/current-system/sw/bin", "/nix/var/nix/profiles/default/bin")

# `nix --offline` turns off the binary caches, but it still downloads flakes that
# are not cached yet. These settings stop curl and git as well.
OFFLINE_ENV = {
    **{
        name: "http://127.0.0.1:9"
        for scheme in ("http", "https", "all")
        for name in (f"{scheme}_proxy", f"{scheme}_proxy".upper())
    },
    "no_proxy": "",
    "NO_PROXY": "",
    "GIT_ALLOW_PROTOCOL": "file",
}
# By-name apps need these features, also where the settings do not enable them
FEATURE_ARGS = ["--extra-experimental-features", "nix-command flakes"]
OFFLINE_ARGS = ["--offline", "--option", "download-attempts", "1"]

DRV_RE = re.compile(re.escape(STORE_DIR) + r"/[0-9a-z]{32}-[A-Za-z0-9+._?=-]+\.drv")

FETCHED_RE = re.compile(
    r"will be fetched \(([0-9.]+) ([KMGT]?i?B) download, ([0-9.]+) ([KMGT]?i?B) unpacked\)"
)
NO_CACHE = "in no cache"
UNITS = {"B": 1, "KiB": 1024, "MiB": 1024**2, "GiB": 1024**3, "TiB": 1024**4}


@dataclass
class Evaluation:
    """Store paths of an app. `paths` is None when they cannot be found out."""

    paths: list | None
    reason: str | None = None
    # Derivations that build the paths. They need not be in the store.
    drv_paths: list = field(default_factory=list)
    impure: bool = False


def path_name(path):
    return path[len(STORE_DIR) + 34 :]


def store_root(path):
    """The store path that a file is in, or None."""
    root = "/".join(path.split("/")[: STORE_DIR.count("/") + 2])
    return root if STORE_PATH_RE.fullmatch(root) else None


def error_summary(stderr):
    """The most useful line of an error message of Nix."""
    lines = [line.strip() for line in ANSI_RE.sub("", stderr or "").splitlines()]
    errors = [line for line in lines if line.startswith("error:") and len(line) > 6]
    lines = errors or [line for line in lines if line]
    # Addresses of binary caches can hold a password
    return LOGIN_RE.sub("//", lines[-1] if lines else "no error message")[:300]


def hide_secrets(url):
    """Cache URLs can hold a password or a token."""
    parts = urllib.parse.urlsplit(url)
    return urllib.parse.urlunsplit(
        (parts.scheme, parts.netloc.rpartition("@")[2], parts.path, "", "")
    )


def chunks(items, size=500):
    for start in range(0, len(items), size):
        yield items[start : start + size]


class Nix:
    def __init__(self):
        self.evaluations = {}

    @staticmethod
    def find(tool):
        found = shutil.which(tool)
        for directory in NIX_FALLBACK_DIRS:
            found = found or shutil.which(tool, path=directory)
        if not found:
            raise CliError(f"'{tool}' was not found, is Nix installed?", EXIT_NO_NIX)
        return found

    def run(
        self,
        tool,
        *args,
        env=None,
        timeout=None,
        show_errors=False,
        echo_errors=False,
    ):
        """Run a Nix command. With show_errors, its stderr goes to the user. With
        echo_errors, the user sees it and the caller gets it as well."""
        command = [self.find(tool), *args]
        if tool == "nix" and args != ("--version",):
            command += FEATURE_ARGS
        try:
            if echo_errors:
                return self.run_and_echo(command)
            return subprocess.run(
                command,
                env={**os.environ, **(env or {})},
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=None if show_errors else subprocess.PIPE,
                encoding="utf-8",
                errors="replace",
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired:
            return subprocess.CompletedProcess(
                command, 124, "", "error: no answer in time"
            )
        except OSError as error:
            raise CliError(
                f"cannot run {tool}: {error.strerror}", EXIT_NO_NIX
            ) from None

    @staticmethod
    def run_and_echo(command):
        lines = []
        with (
            tempfile.TemporaryFile("w+", encoding="utf-8", errors="replace") as output,
            subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL,
                stdout=output,
                stderr=subprocess.PIPE,
                encoding="utf-8",
                errors="replace",
            ) as process,
        ):
            for line in process.stderr:
                lines.append(line)
                print(clean(line.rstrip("\n")), file=sys.stderr, flush=True)
            process.wait()
            output.seek(0)
            return subprocess.CompletedProcess(
                command, process.returncode, output.read(), "".join(lines)
            )

    def query(self, *args, timeout=None):
        """Lines printed by a nix-store command that only reads the local store."""
        result = self.run("nix-store", *args, timeout=timeout)
        if result.returncode != 0:
            raise CliError(
                f"nix-store failed: {error_summary(result.stderr)}", EXIT_NO_NIX
            )
        return result.stdout.splitlines()

    def invalid(self, paths, timeout=None):
        """Which of these paths are not in the store. A directory that exists can
        be a leftover or a download in progress, so ask Nix."""
        missing = set()
        for part in chunks(sorted(set(paths))):
            missing.update(
                self.query(
                    "--check-validity", "--print-invalid", *part, timeout=timeout
                )
            )
        return missing

    def pending_builds(self, drv_path):
        """The recipes that a build of this one would still run."""
        result = self.run("nix", "build", "--no-link", "--dry-run", f"{drv_path}^out")
        if result.returncode != 0:
            raise CliError(f"nix failed: {error_summary(result.stderr)}")
        return {match[0] for match in DRV_RE.finditer(result.stderr)}

    def closure(self, paths):
        return set(self.query("-qR", *paths))

    def sizes(self, paths):
        sizes = {}
        for part in chunks(sorted(set(paths))):
            sizes.update(zip(part, map(int, self.query("-q", "--size", *part))))
        return sizes

    def evaluate(self, app, online=False):
        """Find the store paths of an app without downloading the package."""
        if app.mode == "package":
            return Evaluation(
                app.out_paths, drv_paths=[app.drv_path] if app.drv_path else []
            )
        key = (app.installable, online)
        if key not in self.evaluations:
            self.evaluations[key] = self.evaluate_flake(app, online)
        return self.evaluations[key]

    def evaluate_flake(self, app, online):
        env = {} if online else dict(OFFLINE_ENV)
        args = ["build", "--dry-run", "--json", "--no-link"]
        if not online:
            args += OFFLINE_ARGS
        result = self.run("nix", *args, app.installable, env=env)
        impure = False
        if result.returncode != 0 and "NIXPKGS_ALLOW_UNFREE" in (result.stderr or ""):
            # A launcher for an unfree package only exists if allowUnfree is set,
            # and it does the same
            impure = True
            env["NIXPKGS_ALLOW_UNFREE"] = "1"
            result = self.run("nix", *args, "--impure", app.installable, env=env)
        if result.returncode != 0:
            return Evaluation(None, error_summary(result.stderr))
        try:
            items = json.loads(result.stdout)
            paths = [path for item in items for path in item["outputs"].values()]
            drv_paths = [item["drvPath"] for item in items]
        except (ValueError, TypeError, KeyError, AttributeError):
            paths = drv_paths = []
        if not paths or not all(
            isinstance(path, str) and STORE_PATH_RE.fullmatch(path)
            for path in paths + drv_paths
        ):
            return Evaluation(None, "Nix did not print the store paths")
        return Evaluation(paths, None, drv_paths, impure)

    def dry_run(self, targets):
        """What `nix-store -r` would do: (download, unpacked, builds, error)"""
        result = self.run("nix-store", "-r", "--dry-run", *targets, env={"LC_ALL": "C"})
        output = result.stderr or ""
        if result.returncode != 0 or "don't know how to build" in output:
            problems = [
                line
                for line in output.splitlines()
                if line.startswith(("warning:", "error:")) and "http" in line
            ]
            return (
                None,
                None,
                False,
                error_summary(problems[-1]) if problems else NO_CACHE,
            )
        builds = "will be built" in output
        match = FETCHED_RE.search(output)
        if match:
            download, download_unit, unpacked, unpacked_unit = match.groups()
            return (
                round(float(download) * UNITS[download_unit]),
                round(float(unpacked) * UNITS[unpacked_unit]),
                builds,
                None,
            )
        if builds:
            return 0, 0, True, None
        return None, None, False, "the output of Nix was not understood"


def nix_settings(nix):
    """All settings, or an empty dict if the nix command cannot show them."""
    for command in (["config", "show"], ["show-config"]):
        result = nix.run("nix", *command, "--json", timeout=30)
        if result.returncode == 0:
            try:
                return {
                    name: item["value"]
                    for name, item in json.loads(result.stdout).items()
                }
            except (ValueError, KeyError, TypeError, AttributeError):
                break
    return {}


# =============================================================================
# GC roots and other files of the launchers
# =============================================================================


@dataclass
class Root:
    name: str
    target: str
    # False when Nix does not know the link, so that it protects nothing.
    # None when that cannot be checked.
    registered: bool | None
    # When the link was made or, with keepFor, when its app was started last
    date: float


def gc_root_dir():
    return os.path.abspath(os.path.join(data_home(), "deferred-apps/gcroots"))


def open_gc_root_dir():
    """A handle, so that nobody can swap the directory while we work in it."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        return os.open(gc_root_dir(), flags)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise CliError(
            f"cannot use {gc_root_dir()} as a directory: {error.strerror}"
        ) from None


def registered_links(names):
    """Names of our links that Nix knows as indirect GC roots, or None."""
    state_dir = os.environ.get("NIX_STATE_DIR") or "/nix/var/nix"
    ours = os.path.realpath(gc_root_dir())
    found = set()
    try:
        with os.scandir(f"{state_dir}/gcroots/auto") as entries:
            for entry in entries:
                try:
                    directory, name = os.path.split(os.readlink(entry.path))
                except OSError:
                    continue
                if name in names and os.path.realpath(directory) == ours:
                    found.add(name)
    except OSError:
        return None
    return found


def scan_roots():
    """All links that a launcher can have made, and the names of other files."""
    fd = open_gc_root_dir()
    if fd is None:
        return [], []
    links, others = {}, []
    try:
        for name in sorted(os.listdir(fd)):
            try:
                info = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISDIR(info.st_mode) and DOWNLOAD_ROOTS_RE.fullmatch(name):
                    continue
                target = os.readlink(name, dir_fd=fd)
                date = info.st_mtime
            except OSError:
                target = ""
            app_name = name.removeprefix(UPDATE_ROOT)
            if NAME_RE.fullmatch(app_name) and STORE_PATH_RE.fullmatch(target):
                links[name] = target, date
            else:
                others.append(name)
    finally:
        os.close(fd)
    known = registered_links(links)
    roots = [
        Root(name, target, None if known is None else name in known, date)
        for name, (target, date) in links.items()
    ]
    return roots, others


def root_belongs_to(root_name, app_name):
    # Nix names the roots of several outputs <name>, <name>-2, ...
    return (
        re.fullmatch(re.escape(app_name) + r"(-([2-9]|[1-9][0-9]+))?", root_name)
        is not None
    )


def root_owner(root_name, apps):
    # An update that was downloaded behind the app, see wrappers/update.sh
    if root_name.startswith(UPDATE_ROOT):
        return apps.get(root_name.removeprefix(UPDATE_ROOT))
    if root_name in apps:
        return apps[root_name]
    base = root_name.rpartition("-")[0]
    return apps[base] if base in apps and root_belongs_to(root_name, base) else None


def root_keeps(root, app, nix):
    """What a root of this app protects. In flatnix's recipe mode, the root leads
    to the launch command, and the app is one of its dependencies."""
    if root.target.partition("-")[2] == f"deferred-launch-{app.name}":
        if nix.invalid([root.target]):
            return set()
        return nix.closure([root.target])
    return {root.target}


def is_protected(app, paths, roots, nix):
    kept = [
        root_keeps(root, app, nix) for root in roots if root.registered is not False
    ]
    return set(paths) <= set().union(*kept)


def protected_until(app, paths, roots, nix):
    """When the timer of keepFor may remove the protection, in seconds since 1970.
    None without keepFor. Only for apps that are protected."""
    if not app.keep_for_hours:
        return None
    dates = [root.date for root in roots if root_keeps(root, app, nix) & set(paths)]
    return int(min(dates)) + app.keep_for_hours * 3600


def roots_of(app, roots, apps):
    return [root for root in roots if root_owner(root.name, apps) is app]


def state_dir():
    return f"{state_home()}/deferred-apps"


def update_record(app):
    """The file with the versions that ran, see wrappers/update.sh."""
    return f"{state_dir()}/updates/{app.name}"


def lock_dir():
    """Where launchers keep the lock and the state of a download."""
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    if runtime_dir:
        return f"{runtime_dir}/deferred-apps"
    return os.path.join(os.path.dirname(gc_root_dir()), "locks")


def versions_that_ran(app):
    """Store paths of the app, the last one first. Launchers note them only with
    updates in the background."""
    if not app.updates_in_background:
        return []
    try:
        with open(update_record(app), errors="replace") as file:
            ran = [line.partition("|")[0] for line in file.read(20000).splitlines()]
    except OSError:
        return []
    return [path for path in ran if STORE_PATH_RE.fullmatch(path)]


def version_until_update(app, nix):
    """The older version that the launcher starts because the installed one is missing,
    or None. Also right after a rebuild, before a launch has noticed the update."""
    ran = versions_that_ran(app)
    # A version that ran before is no update, so the launcher waits for it
    if not ran or set(ran) & set(app.out_paths) or not nix.invalid(app.out_paths):
        return None
    return ran[0]


def lock_file(app):
    """A launcher holds a lock on this file while it downloads the app."""
    return f"{lock_dir()}/{app.name}.lock"


def is_locked(path):
    try:
        with open(path) as lock:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        pass
    return False


def waiting_update(app, nix):
    """The update that is missing while the launcher starts an older version, or None.
    Only known after the first launch without it."""
    if not app.updates_in_background:
        return None
    record = update_record(app)
    try:
        with open(f"{record}.waiting", errors="replace") as file:
            waiting = file.readline(1000).rstrip("\n").split("|")
            failure = file.readline(1000).strip()
        with open(record, errors="replace") as file:
            old, _, old_version = file.readline(1000).rstrip("\n").partition("|")
    except OSError:
        return None
    if (
        len(waiting) != 3
        or waiting[0] not in app.out_paths
        or not STORE_PATH_RE.fullmatch(old)
        or not re.fullmatch(r"[1-9][0-9]{0,11}", waiting[2])
    ):
        return None
    if nix.invalid([old]):
        return None
    state = "waiting"
    try:
        with open(lock_file(app), errors="replace") as lock:
            downloading = lock.readline(1000).strip()
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        # It can also be the download of another version
        if downloading == waiting[0]:
            state = "downloading"
    except OSError:
        pass
    return {
        "state": state,
        "usedVersion": old_version or None,
        "version": waiting[1] or None,
        "missingSince": int(waiting[2]),
        "failure": failure.replace("{app}", app.name) or None,
    }


def stale_roots(manifests, roots, nix):
    """Pairs of a root that has no use any more, and why."""
    apps = manifests.apps
    invalid = nix.invalid([root.target for root in roots])
    # Without all manifests, an app that seems to be gone may well be installed
    complete = bool(apps) and not manifests.problems
    stale = []
    for root in roots:
        owner = root_owner(root.name, apps)
        if root.target in invalid:
            stale.append((root, "broken, the package is gone"))
        elif owner is None:
            if complete:
                stale.append((root, "the app is not installed"))
        elif owner.name not in manifests.rooted:
            stale.append((root, "gcRoot is off for this app"))
        elif not owner.gc_root:
            continue  # the launcher of the other module may have another version
        elif waiting_update(owner, nix):
            # The launcher still uses the older version
            continue
        else:
            paths = nix.evaluate(owner).paths
            if paths is not None and not root_keeps(root, owner, nix) & {
                *paths,
                version_until_update(owner, nix),
            }:
                stale.append((root, "not the installed version"))
    return stale


# =============================================================================
# Folders that download themselves
# =============================================================================

# Folders that download themselves, see modules/deferred-paths.nix
FOLDERS_FILE = "/run/current-system/etc/deferred-apps/paths.json"
FOLDERS_MOUNTED_DIR = "/run/deferred-apps-paths"
FOLDERS_ROOT_DIR = "/var/lib/deferred-apps-paths"


@dataclass
class Folder:
    name: str
    path: str
    store_path: str


def load_folders(manifests):
    """The folders of programs.deferredApps.paths."""
    try:
        raw = json.loads(read_small_file(FOLDERS_FILE))
        if raw["schema"] != MANIFEST_SCHEMA:
            raise ValueError("schema is not supported")
        if not FOLDER_PARENT_RE.fullmatch(raw["parent"]):
            raise ValueError("'parent' has an invalid value")
        folders = []
        for item in raw["folders"]:
            name, store_path = item["name"], item["storePath"]
            if not (
                FOLDER_NAME_RE.fullmatch(name) and STORE_PATH_RE.fullmatch(store_path)
            ):
                raise ValueError("a folder has an invalid value")
            folders.append(Folder(name, f"{raw['parent']}/{name}", store_path))
    except (FileNotFoundError, NotADirectoryError):
        return []
    except OSError as error:
        manifests.add_problem(FOLDERS_FILE, error.strerror)
    except (ValueError, KeyError, TypeError, RecursionError) as error:
        manifests.add_problem(FOLDERS_FILE, f"not usable ({error})")
    else:
        return folders
    return []


def folder_downloads(nix, folders):
    """What the service of each folder does: "downloading", "failed" or None."""
    states = {"activating": "downloading", "failed": "failed"}
    units = [f"deferred-path-{folder.name}.service" for folder in folders]
    try:
        result = nix.run(
            "systemctl", "show", "--property=ActiveState", "--", *units, timeout=30
        )
    except CliError:
        return [None] * len(folders)
    # One line per unit, with empty lines in between
    values = [line.partition("=")[2] for line in result.stdout.splitlines() if line]
    if len(values) != len(units):
        return [None] * len(folders)
    return [states.get(value) for value in values]


def folder_entries(nix, folders):
    """Never looks at the folders themselves: that could start a download, or hang
    until one is done."""

    def target(link):
        try:
            return os.readlink(link)
        except OSError:
            return None

    if not folders:
        return []
    invalid = nix.invalid([folder.store_path for folder in folders])
    entries = []
    for folder, download in zip(folders, folder_downloads(nix, folders)):
        # The version that the folder shows, if it is mounted
        shown = target(f"{FOLDERS_MOUNTED_DIR}/{folder.name}/root")
        kept = target(f"{FOLDERS_ROOT_DIR}/{folder.name}")
        downloaded = folder.store_path not in invalid
        entries.append(
            {
                "name": folder.name,
                "path": folder.path,
                "state": "downloaded" if downloaded else "not-downloaded",
                "download": None if downloaded else download,
                "update": "waiting" if shown not in (None, folder.store_path) else None,
                "protected": downloaded and folder.store_path in (shown, kept),
                "diskSize": None,
                "storePath": folder.store_path,
            }
        )
    return entries


# =============================================================================
# Commands
# =============================================================================


def describe_update(update):
    used = update["usedVersion"] or "older version"
    wanted = f"update to {update['version']}" if update["version"] else "update"
    if update["usedVersion"] == update["version"]:
        wanted = "update"
    if update["state"] == "downloading":
        return f"{used} in use, {wanted} is downloading"
    days = max(0, int(time.time() - update["missingSince"])) // (24 * 3600)
    text = f"{used} in use, {wanted} missing"
    if days:
        text += f" for {days} day{'s' if days > 1 else ''}"
    if update["failure"]:
        text += ", the last download failed"
    return text


def describe_app(entry):
    state = entry["state"].replace("-", " ")
    if entry["update"]:
        state = describe_update(entry["update"])
    if entry["protected"]:
        state += ", protected"
        if entry["protectedUntil"] is not None:
            days = int(entry["protectedUntil"] - time.time()) // (24 * 3600)
            state += (
                f" for {days} more day{'s' if days > 1 else ''}"
                if days > 0
                else " for less than a day"
            )
    if entry["compressedCopy"]:
        state += f", compressed copy {entry['compressedCopy']}"
    return state


def describe_folder(entry):
    if entry["download"] == "downloading":
        return "downloading"
    if entry["update"]:
        failed = ", the last download failed" if entry["download"] == "failed" else ""
        return f"update {entry['update']}{failed}"
    state = entry["state"].replace("-", " ")
    if entry["download"] == "failed":
        state += ", the last download failed"
    if entry["protected"]:
        state += ", protected"
    return state


def cmd_status(args):
    manifests = load_manifests()
    apps = select_apps(manifests, args.names)
    nix = Nix()
    folders = [] if args.names else folder_entries(nix, load_folders(manifests))
    roots, _ = scan_roots()
    evaluations = {app.name: nix.evaluate(app, args.online) for app in apps}
    invalid = nix.invalid([p for e in evaluations.values() for p in e.paths or []])

    entries = []
    closures = {}
    for app in apps:
        evaluation = evaluations[app.name]
        if evaluation.paths is None:
            state = "unknown"
        elif invalid.intersection(evaluation.paths):
            state = "not-downloaded"
        else:
            state = "downloaded"
            closures[app.name] = nix.closure(evaluation.paths)
        app_roots = roots_of(app, roots, manifests.apps)
        protected = state == "downloaded" and is_protected(
            app, evaluation.paths, app_roots, nix
        )
        entries.append(
            {
                "name": app.name,
                "displayName": app.display_name,
                "mode": app.mode,
                "state": state,
                "update": waiting_update(app, nix)
                if state == "not-downloaded"
                else None,
                "protected": protected,
                "protectedUntil": protected_until(app, evaluation.paths, app_roots, nix)
                if protected
                else None,
                "gcRoot": app.gc_root,
                "compressedCopy": app.copy_state,
                "diskSize": None,
                "storePaths": evaluation.paths or [],
                "installable": app.installable if app.mode == "pname" else None,
                "exe": app.exe,
                "desktopId": app.desktop_id,
                "cliOnly": app.cli_only,
                "manifest": app.manifest,
                "reason": evaluation.reason,
            }
        )
    folder_closures = {
        folder["name"]: nix.closure([folder["storePath"]])
        for folder in folders
        if folder["state"] == "downloaded"
    }
    sizes = nix.sizes(set().union(*closures.values(), *folder_closures.values()))
    for items, found in ((entries, closures), (folders, folder_closures)):
        for entry in items:
            if entry["name"] in found:
                entry["diskSize"] = sum(sizes[p] for p in found[entry["name"]])
    total = sum(sizes.values())

    if args.json:
        print_json(
            {
                "apps": entries,
                "folders": folders,
                "totalDiskSize": total,
                "problems": manifests.problems,
            }
        )
        return EXIT_OK
    if entries:
        # Few of many apps are downloaded. The JSON output keeps the order of names.
        entries.sort(key=lambda entry: entry["state"] != "downloaded")
        print_table(
            ["NAME", "STATE", "ON DISK"],
            [[e["name"], describe_app(e), human_size(e["diskSize"])] for e in entries],
        )
    if folders:
        if entries:
            say()
        print_table(
            ["FOLDER", "STATE", "ON DISK"],
            [
                [e["path"], describe_folder(e), human_size(e["diskSize"])]
                for e in folders
            ],
        )
    if closures or folder_closures:
        say()
        if len(entries) > 1:
            say(f"{len(closures)} of {len(entries)} apps are downloaded.")
        say(
            f"Together {human_size(total)}. Sizes include dependencies, which can be shared."
        )
    if entries:
        for entry in entries:
            if entry["reason"]:
                warn(f"{entry['name']}: {entry['reason']}")
        if any(entry["reason"] for entry in entries) and not args.online:
            warn("Nix may need the network to look up these apps, try: --online")
    report_problems(manifests, need_apps=not folders)
    return EXIT_OK


def cmd_size(args):
    manifests = load_manifests()
    apps = select_apps(manifests, args.names)
    nix = Nix()
    evaluations = {app.name: nix.evaluate(app, online=True) for app in apps}
    invalid = nix.invalid([p for e in evaluations.values() for p in e.paths or []])

    entries = []
    all_targets = []
    for app in apps:
        evaluation = evaluations[app.name]
        paths, reason = evaluation.paths, evaluation.reason
        download = unpacked = None
        if paths is None:
            state = "unknown"
        elif not invalid.intersection(paths):
            state, download, unpacked = "downloaded", 0, 0
        else:
            targets = paths
            download, unpacked, builds, reason = nix.dry_run(targets)
            drv_paths = evaluation.drv_paths
            if reason and drv_paths and all(map(os.path.isfile, drv_paths)):
                # Not in a cache, but it can be built like the launcher does
                targets = drv_paths
                download, unpacked, builds, reason = nix.dry_run(targets)
            state = "unavailable" if reason else "build" if builds else "download"
            if not reason:
                all_targets += targets
        entries.append(
            {
                "name": app.name,
                "state": state,
                "downloadSize": download,
                "unpackedSize": unpacked,
                "reason": reason,
            }
        )

    # Not the sum: apps share dependencies
    total_download, total_unpacked = 0, 0
    if all_targets:
        total_download, total_unpacked, _, _ = nix.dry_run(all_targets)

    failed = any(entry["state"] in ("unknown", "unavailable") for entry in entries)
    if args.json:
        print_json(
            {
                "apps": entries,
                "totalDownloadSize": total_download,
                "totalUnpackedSize": total_unpacked,
                "problems": manifests.problems,
            }
        )
        return EXIT_FAILED if failed else EXIT_OK
    labels = {
        "downloaded": "downloaded",
        "download": "in a cache",
        "build": "must be built",
        "unavailable": "unavailable",
        "unknown": "unknown",
    }
    if entries:
        print_table(
            ["NAME", "SOURCE", "DOWNLOAD", "UNPACKED"],
            [
                [
                    entry["name"],
                    labels[entry["state"]],
                    human_size(entry["downloadSize"]),
                    human_size(entry["unpackedSize"]),
                ]
                for entry in entries
            ],
        )
        if len(entries) > 1:
            say()
            say(
                f"Together {human_size(total_download)} to download, "
                f"{human_size(total_unpacked)} unpacked. Apps can share dependencies."
            )
        kept = [
            app.name
            for app, entry in zip(apps, entries)
            if app.copy_state == "ready" and entry["state"] != "downloaded"
        ]
        if kept:
            say(f"A compressed copy is on this computer already: {', '.join(kept)}")
        if any(entry["state"] == "build" for entry in entries):
            say("A build can download more, such as an installer of the vendor.")
        for entry in entries:
            if entry["reason"]:
                warn(f"{entry['name']}: {entry['reason']}")
    report_problems(manifests)
    return EXIT_FAILED if failed else EXIT_OK


def misses_update(nix, app, manifests):
    """Is another version of the app on this computer, but not the installed one?
    Known from its GC roots and, with updates in the background, from its launcher."""
    roots = roots_of(app, scan_roots()[0], manifests.apps)
    if app.keep_for_hours and not roots:
        # The timer has removed the root, and a new one would start the time again
        return False
    versions = {root.target for root in roots} | set(versions_that_ran(app))
    if not versions or nix.invalid(versions) == versions:
        return False
    evaluation = nix.evaluate(app, online=True)
    if evaluation.paths is None:
        raise CliError(evaluation.reason)
    if nix.invalid(evaluation.paths):
        return True
    # The update is there, but a garbage collection would remove it
    return app.gc_root and not is_protected(app, evaluation.paths, roots, nix)


def fetch_app(nix, app, manifests, counts_as_start=True):
    """Download one app like its launcher does. Raises CliError."""
    evaluation = nix.evaluate(app, online=True)
    if evaluation.paths is None:
        raise CliError(evaluation.reason)
    paths = evaluation.paths
    present = not nix.invalid(paths)

    if present:
        say(f"{app.name}: already downloaded")
    else:
        if app.copy_state == "ready":
            say(f"{app.name}: unpacking the copy on this computer")
            sys.stdout.flush()
            source = os.path.dirname(os.path.dirname(app.compressed_copy))
            nix.run(
                "nix-store",
                *["-r", *paths, "--option", "substituters", f"file://{source}"],
                show_errors=True,
            )
            present = not nix.invalid(paths)
            if not present:
                # A FIFO that lets the service look for damage
                with contextlib.suppress(OSError):
                    request = os.open(f"{source}-check", os.O_WRONLY | os.O_NONBLOCK)
                    try:
                        if stat.S_ISFIFO(os.fstat(request).st_mode):
                            os.write(request, b"\n")
                    finally:
                        os.close(request)
        if not present:
            say(f"{app.name}: downloading")
            sys.stdout.flush()
        if app.mode == "package":
            # Does nothing if the copy was unpacked
            result = nix.run("nix-store", "-r", *paths, show_errors=True)
            if result.returncode != 0 and app.drv_path and os.path.isfile(app.drv_path):
                result = nix.run(
                    "nix-store", "--realise", app.drv_path, show_errors=True
                )
        else:
            impure = ["--impure"] if evaluation.impure else []
            result = nix.run(
                "nix",
                *["build", "--no-link", *impure, app.installable],
                env={"NIXPKGS_ALLOW_UNFREE": "1"} if impure else None,
                show_errors=True,
            )
        if result.returncode != 0 or nix.invalid(paths):
            raise CliError("could not be downloaded")

    if app.gc_root:
        roots = roots_of(app, scan_roots()[0], manifests.apps)
        last_start = max((root.date for root in roots), default=None)
        if not is_protected(app, paths, roots, nix):
            try:
                os.makedirs(gc_root_dir(), exist_ok=True)
            except OSError as error:
                raise CliError(
                    f"cannot create {gc_root_dir()}: {error.strerror}"
                ) from None
            root = os.path.join(gc_root_dir(), app.name)
            result = nix.run(
                "nix-store",
                "--add-root",
                root,
                "--indirect",
                "-r",
                *paths,
                show_errors=True,
            )
            if result.returncode != 0:
                raise CliError("downloaded, but the GC root could not be created")
        if app.keep_for_hours:
            # Counts like a start, or the timer could remove the app during a trip. An
            # update does not, or an app that nobody uses would stay forever.
            if counts_as_start:
                times = None
            elif last_start is None:
                return
            else:
                times = (last_start, last_start)
            for root in roots_of(app, scan_roots()[0], manifests.apps):
                try:
                    os.utime(
                        os.path.join(gc_root_dir(), root.name),
                        times,
                        follow_symlinks=False,
                    )
                except OSError as error:
                    warn(f"{root.name}: {error.strerror}")


def cmd_fetch(args):
    if args.updates and args.all:
        raise CliError("use either --updates or --all", EXIT_USAGE)
    if bool(args.names) == args.all and not args.updates:
        raise CliError("give the names of apps, --all or --updates", EXIT_USAGE)
    manifests = load_manifests()
    selected = select_apps(manifests, args.names)
    nix = Nix()
    apps = []
    failed = []
    for app in selected:
        try:
            if args.updates and not misses_update(nix, app, manifests):
                continue
            apps.append(app)
            fetch_app(nix, app, manifests, counts_as_start=not args.updates)
        except CliError as error:
            if error.code == EXIT_NO_NIX:
                raise
            warn(f"{app.name}: {error}")
            failed.append(app.name)
    if args.updates and not apps and not failed:
        say("No app that you use misses an update.")
    unprotected = [
        app.name for app in apps if not app.gc_root and app.name not in failed
    ]
    if unprotected:
        warn(
            f"the next garbage collection can remove {', '.join(unprotected)}. "
            "Set keepFor or gcRoot to keep apps."
        )
    report_problems(manifests)
    if failed:
        warn(f"failed: {', '.join(failed)}")
    return EXIT_FAILED if failed else EXIT_OK


DOWNLOAD_RE = re.compile(r"([1-9][0-9]{0,9} [0-9]{1,20}) (open|ask|update|other)")
STOP_TIMEOUT = 20  # seconds


def process_start(pid):
    """The start time of a process of this user, or None."""
    try:
        if os.stat(f"/proc/{pid}").st_uid != os.geteuid():
            return None
        with open(f"/proc/{pid}/stat", errors="replace") as file:
            # The name of the program can contain anything
            return file.read().rpartition(") ")[2].split()[19]
    except (OSError, IndexError):
        return None


def lock_within(file, seconds):
    end = time.monotonic() + seconds
    while True:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if time.monotonic() > end:
                return False
            time.sleep(0.05)
        else:
            return True


def signal_download(name):
    """Tell the launcher that downloads this app to stop. Returns a handle for its
    process, or None if there is no such launcher. wrappers/running.sh describes the
    files, and why this has to lock one of them."""
    base = f"{lock_dir()}/{name}"
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    try:
        fd = os.open(f"{base}.download", flags)
    except OSError:
        return None
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid():
        os.close(fd)
        return None
    with open(fd, errors="replace") as file:
        if not lock_within(file, 5):
            raise CliError("another program is using the state of this download")
        match = DOWNLOAD_RE.fullmatch(file.readline(100).rstrip("\n"))
        try:
            is_current = os.path.samestat(os.lstat(f"{base}.download"), info)
        except OSError:
            is_current = False
        # After a launcher was killed, its file is still there
        if not match or not is_current or not is_locked(f"{base}.lock"):
            return None
        pid, start = match[1].split()
        try:
            process = os.pidfd_open(int(pid))
        except (OSError, OverflowError):
            return None
        # The handle cannot change to another process any more, so this check holds
        if process_start(pid) != start:
            os.close(process)
            return None
        # Launches that wait for this download must not start it again. On a full disk
        # they do, but this one can still be stopped.
        with contextlib.suppress(OSError):
            with open(f"{base}.stopped.new", "w") as stopped:
                stopped.write(f"{match[1]}\n")
            os.replace(f"{base}.stopped.new", f"{base}.stopped")
        try:
            signal.pidfd_send_signal(process, signal.SIGTERM)
            # A suspended launcher only ends once it goes on
            with contextlib.suppress(ProcessLookupError):
                signal.pidfd_send_signal(process, signal.SIGCONT)
        except OSError as error:
            os.close(process)
            raise CliError(f"could not be stopped: {error.strerror}") from None
        return process


def cmd_stop(args):
    if bool(args.names) == args.all:
        raise CliError("give the names of apps, or --all", EXIT_USAGE)
    manifests = load_manifests()
    # An app that was just removed from the configuration can still be downloading
    try:
        running = {
            name.removesuffix(".download")
            for name in os.listdir(lock_dir())
            if name.endswith(".download")
        }
    except OSError:
        running = set()
    running = {name for name in running if NAME_RE.fullmatch(name)}
    if args.all:
        names = sorted(running)
    else:
        names = list(dict.fromkeys(args.names))
        select_apps(manifests, [name for name in names if name not in running])

    failed = found = False
    for name in names:
        try:
            process = signal_download(name)
            if process is None:
                base = f"{lock_dir()}/{name}"
                if os.path.lexists(f"{base}.download") and is_locked(f"{base}.lock"):
                    # The launcher was killed, but not Nix
                    found = True
                    say(
                        f"{name}: no launcher is downloading it, but a download that was "
                        "left behind may still run. The next start waits until it ends"
                    )
                elif not args.all:
                    say(f"{name}: no launcher is downloading it")
                continue
            found = True
            # The launcher first stops Nix and cleans up
            poll = select.poll()
            poll.register(process, select.POLLIN)
            ended = poll.poll(STOP_TIMEOUT * 1000)
            os.close(process)
            if not ended:
                raise CliError(f"told to stop, but still there after {STOP_TIMEOUT} s")
            say(f"{name}: stopped")
        except CliError as error:
            warn(f"{name}: {error}")
            failed = True
    if args.all and not found and not failed:
        say("No launcher is downloading anything.")
    return EXIT_FAILED if failed else EXIT_OK


SANDBOX_ANSWERS = {"on": b"on\n", "off": b"off\n"}


def open_answer_dir(create):
    """The directory with the answers to flatnix.ask, see wrappers/ask-sandbox.sh.
    None if there is none that the launchers would use."""
    path = f"{state_dir()}/sandbox"
    if not os.path.isabs(path):
        if create:
            raise CliError("XDG_STATE_HOME is no absolute path")
        return None
    if create:
        os.umask(0o077)
        os.makedirs(path, exist_ok=True)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        if create:
            raise
        return None
    if os.fstat(fd).st_uid == os.geteuid():
        return fd
    os.close(fd)
    if create:
        raise CliError(f"{path} belongs to another user")
    return None


def sandbox_answer(app):
    """What the launcher would read: "on", "off" or None."""
    directory = open_answer_dir(create=False)
    if directory is None:
        return None
    try:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
        with open(os.open(app.name, flags, dir_fd=directory), "rb") as file:
            info = os.fstat(file.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid():
                return None
            text = file.read(16)
    except OSError:
        return None
    finally:
        os.close(directory)
    return next((word for word, data in SANDBOX_ANSWERS.items() if data == text), None)


def store_sandbox_answer(app, answer):
    """Replaces the file, so that no link is followed. `ask` removes it."""
    if answer == "ask":
        directory = open_answer_dir(create=False)
        if directory is not None:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(app.name, dir_fd=directory)
            os.close(directory)
        return
    directory = open_answer_dir(create=True)
    # The name of an app never starts with a dot
    temporary = f".{app.name}.{os.urandom(6).hex()}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        with open(os.open(temporary, flags, 0o600, dir_fd=directory), "wb") as file:
            file.write(SANDBOX_ANSWERS[answer])
        os.rename(temporary, app.name, src_dir_fd=directory, dst_dir_fd=directory)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(temporary, dir_fd=directory)
        raise
    finally:
        os.close(directory)


def cmd_sandbox(args):
    (app,) = select_apps(load_manifests(), [args.name])
    if not app.asks_for_sandbox:
        raise CliError(
            f"{app.name} does not ask about a sandbox, its configuration decides that "
            "(option flatnix.ask)"
        )
    if args.answer:
        try:
            store_sandbox_answer(app, args.answer)
        except OSError as error:
            raise CliError(f"cannot store the answer: {error.strerror}") from None
    texts = {
        "on": "runs in the sandbox",
        "off": "runs without a sandbox",
        None: "asks at the next launch",
    }
    say(f"{app.name}: {texts[sandbox_answer(app)]}")
    return EXIT_OK


def cmd_clean(args):
    if bool(args.names) + args.stale + args.all != 1:
        raise CliError("give the names of apps, or --stale, or --all", EXIT_USAGE)
    manifests = load_manifests()
    roots, others = scan_roots()
    if args.stale:
        if manifests.problems or not manifests.apps:
            warn(
                "some manifests are missing or unusable, so links of unknown apps are kept"
            )
        chosen = stale_roots(manifests, roots, Nix())
    elif args.all:
        chosen = [(root, None) for root in roots]
    else:
        chosen = []
        for name in dict.fromkeys(args.names):
            if name in manifests.apps:
                found = roots_of(manifests.apps[name], roots, manifests.apps)
            else:
                # An app that is not installed any more can still have links
                found = [
                    root
                    for root in roots
                    if root_belongs_to(root.name.removeprefix(UPDATE_ROOT), name)
                    and root_owner(root.name, manifests.apps) is None
                ]
                if not found:
                    raise CliError(f"no such app: {name}", EXIT_NO_SUCH_APP)
            chosen += [(root, None) for root in found if (root, None) not in chosen]

    if others:
        warn(f"left alone, not made by Deferred Apps: {', '.join(others)}")
    if not chosen:
        say("Nothing to remove: no links protect this from garbage collection.")
        say("nix-collect-garbage removes downloaded apps that are not in use.")
        return EXIT_OK
    say(f"Links in {gc_root_dir()}:")
    for root, reason in chosen:
        say(f"  {root.name} -> {root.target}" + (f"  ({reason})" if reason else ""))
    sys.stdout.flush()
    if not args.yes and not confirm(
        f"Remove {len(chosen)} link(s)?",
        "nothing was removed. Add --yes to remove these links.",
    ):
        say("Nothing was removed.")
        return EXIT_FAILED

    failed = False
    fd = open_gc_root_dir()
    if fd is None:
        raise CliError("the directory is gone")
    try:
        for root, _ in chosen:
            try:
                # Remove exactly what was shown
                if os.readlink(root.name, dir_fd=fd) != root.target:
                    warn(f"{root.name}: changed in the meantime, kept")
                    failed = True
                    continue
                os.unlink(root.name, dir_fd=fd)
            except OSError as error:
                warn(f"{root.name}: {error.strerror}")
                failed = True
    finally:
        os.close(fd)
    if failed:
        return EXIT_FAILED
    say(
        "Removed. The packages stay until the next garbage collection (nix-collect-garbage)."
    )
    return EXIT_OK


# =============================================================================
# Doctor
# =============================================================================

# Why the last start failed: the words that the launcher writes into the first line of
# its log, see record_result in wrappers/common.sh
START_FAILURES = {
    "no-executable": "the app has no program with the configured name, see the option exe",
    "missing-file": "a file that the app needs to start is missing",
    "not-startable": "this system could not start the program",
    "not-allowed": "the session may not run the program",
}
DOWNLOAD_FAILURES = {
    "offline": "it is not downloaded, and offline mode is on",
    "low-space": "there is less free disk space than minFreeSpaceMb asks for",
    "cannot-ask": "there was no way to ask for confirmation, install zenity or kdialog",
    "server-error": "the download was interrupted, or the server reported an error",
    "certificate": "the certificate of the server was not valid, check the clock",
    "intercepted": "something else, such as a login page, answered in place of the server",
    "proxy-login": "the proxy of the network wants a login",
    "login": "the server wants a login",
    "too-many-requests": "the server got too many requests from this network",
    "no-nix": "Nix was not found in PATH",
    "sandbox": "it was started in a sandbox that cannot reach Nix",
    "nix-refused": "the Nix daemon refused this user",
    "no-daemon": "the Nix daemon was not running",
    "disk-full": "the disk was full",
    "no-network": "there was no network connection to the server",
    "file-replaced": "a file that it needs is not the expected one",
    "file-gone": "a file that it needs is no longer on the server of its maker",
    "damaged": "the downloaded data was damaged",
    "signature": "its signature is not trusted",
    "build-failed": "it could not be built",
    "caches-unreachable": "no binary cache that could be reached has it",
    "nix-error": "Nix reported an error",
    "not-in-cache": "it is not in any binary cache",
    "stopped": "the download was stopped",
    "other": "the log has the reason",
}
RESULT_RE = re.compile(r"Result: ([a-z-]{1,40})(?: ([a-z-]{1,40}))? *")


@dataclass
class Session:
    """What the desktop looks at."""

    shares: list  # directories with applications/, most important first
    desktops: list | None  # XDG_CURRENT_DESKTOP, None if unknown
    path: str
    # False when this may not be the environment of the desktop
    certain: bool


def systemd_environment(nix):
    """The environment that the desktop has given to systemd. Only reads it."""
    try:
        result = nix.run("systemctl", "--user", "show-environment", timeout=10)
    except CliError:
        return {}
    if result.returncode != 0:
        return {}
    values = {}
    for line in result.stdout.splitlines():
        name, _, value = line.partition("=")
        # Values with special characters are quoted for a shell
        if value.startswith("$'") and value.endswith("'"):
            value = re.sub(r"\\(.)", r"\1", value[2:-1])
        values[name] = value
    return values


def desktop_session(nix):
    def is_desktop(values):
        return bool(values.get("WAYLAND_DISPLAY") or values.get("DISPLAY"))

    env = systemd_environment(nix)
    certain = True
    # Some desktops only pass on a part, without the search path
    if not (is_desktop(env) and env.get("XDG_DATA_DIRS")):
        env = dict(os.environ)
        # `nix develop` changes the search path
        certain = is_desktop(env) and not any(
            env.get(name) for name in ("SSH_CONNECTION", "SSH_TTY", "IN_NIX_SHELL")
        )
    shares = [env.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")]
    shares += (env.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":")
    desktops = env.get("XDG_CURRENT_DESKTOP")
    return Session(
        shares=[share for share in dict.fromkeys(shares) if share.startswith("/")],
        desktops=[name for name in desktops.split(":") if name] if desktops else None,
        path=env.get("PATH") or os.environ.get("PATH") or os.defpath,
        certain=certain,
    )


def entry_file(directory, desktop_id):
    """The file of a menu entry, or None. A dash can also stand for a subdirectory."""
    path = os.path.join(directory, desktop_id)
    if os.path.lexists(path):
        return path
    for match in re.finditer("-", desktop_id):
        name = desktop_id[: match.start()]
        subdirectory = os.path.join(directory, name)
        if name not in ("", ".", "..") and os.path.isdir(subdirectory):
            found = entry_file(subdirectory, desktop_id[match.end() :])
            if found:
                return found
    return None


def exec_words(entry):
    """The command of a menu entry, or None if its quotes are damaged."""
    try:
        return shlex.split(entry.get("Exec", ""))
    except ValueError:
        return None


def starts_launcher(entry, app, session):
    # flatnix adds "-desktop"
    launcher = re.escape(f"deferred-{app.name}") + "(-desktop)?"
    if re.search(f"/libexec/{launcher}" + r'(["\s]|$)', entry.get("Exec", "")):
        return True
    # The command for the terminal is a link to the launcher
    words = exec_words(entry)
    program = words and shutil.which(words[0], path=session.path)
    return bool(
        program and re.fullmatch(launcher, os.path.basename(os.path.realpath(program)))
    )


def why_not_shown(entry, session):
    """Why the desktop leaves out this menu entry, or None if it shows it."""

    def names(key):
        return [name for name in entry.get(key, "").split(";") if name]

    for key in ("Hidden", "NoDisplay"):
        if entry.get(key) in ("true", "1"):
            return f"it has {key}={entry[key]}"
    if entry.get("Type") != "Application":
        return "it is damaged or not the entry of an app"
    program = entry.get("TryExec")
    if program and not shutil.which(program, path=session.path):
        return f"its TryExec program does not exist: {program}"
    # GNOME also leaves out an entry whose program is gone, for example an old copy
    words = exec_words(entry)
    if words is None:
        return "the quotes in its Exec line are damaged"
    if words and not shutil.which(words[0], path=session.path):
        return f"its program does not exist: {words[0]}"
    ours = set(session.desktops or [])
    if "OnlyShowIn" in entry and not ours & set(names("OnlyShowIn")):
        return f"it is only for: {', '.join(names('OnlyShowIn'))}"
    if ours & set(names("NotShowIn")):
        return f"it is not for: {', '.join(names('NotShowIn'))}"
    return None


def check_menu(app, paths, session, add):
    """Does the desktop find the menu entry of this app, and show it?

    `paths` are the store paths of the app, as far as they are known."""

    def report(status, code, message):
        # Without the environment of the desktop, a problem may not be one
        if status == "error" and not session.certain:
            status = "warning"
        add("menu", status, f"{app.name}: {message}", app, code)

    if app.cli_only:
        report("ok", "cli-only", "has no menu entry, because it is only a command")
        return
    if (
        not app.desktop_id
        or not app.desktop_id.endswith(".desktop")
        or app.desktop_id.startswith(".")
        or "/" in app.desktop_id
        or "\0" in app.desktop_id
    ):
        report("error", "no-entry", "the launcher names no usable menu entry")
        return
    share = app.manifest.removesuffix(f"/{MANIFEST_DIR}/{app.name}.json")
    found = None
    for directory in session.shares:
        found = entry_file(f"{directory}/applications", app.desktop_id)
        if found:
            break
    if not found:
        own = f"{share}/applications/{app.desktop_id}"
        # The Home Manager module can put the manifest into the home directory and the
        # launcher into another profile
        places = [share] + [d.removesuffix(f"/{MANIFEST_DIR}") for d in manifest_dirs()]
        for place in places:
            if os.path.lexists(f"{place}/applications/{app.desktop_id}"):
                share = place
                break
        else:
            share = None
        if share:
            report(
                "error",
                "not-searched",
                f"not in the menu, because the desktop does not look in {share}. "
                "This directory must be in XDG_DATA_DIRS of the desktop session. If it "
                "was added a moment ago, log out and in again",
            )
        else:
            report("error", "no-entry", f"the menu entry is missing: {own}")
        return

    entry = read_menu_entry(found) or {}
    reason = why_not_shown(entry, session)
    is_launcher = starts_launcher(entry, app, session)
    if is_launcher and reason:
        report("error", "hidden", f"the desktop hides the menu entry {found}: {reason}")
    elif is_launcher:
        report("ok", "visible", f"the desktop should show the menu entry {found}")
    else:
        installed = store_root(os.path.realpath(found)) in paths
        what = "a normal install of the app" if installed else "another menu entry"
        text = f"{what} with the same name comes first: {found}. "
        if reason:
            text += f"The desktop hides it and the launcher, because {reason}"
        else:
            text += "The menu starts that one and not the launcher"
        code = "installed" if installed else "replaced"
        report("error" if reason else "warning", code, text)


def check_last_start(app, downloaded, add):
    """What the log says about the last start without a terminal."""
    path = f"{state_dir()}/log/{app.name}.log"

    def report(status, code, message):
        add("last-start", status, f"{app.name}: {message}", app, code)

    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
        with open(fd, "rb") as file:
            line = file.readline(100).decode("ascii", "replace").rstrip("\n")
            date = os.fstat(fd).st_mtime
    except FileNotFoundError:
        report("ok", None, "there is no log of a start from the menu")
        return
    except OSError as error:
        report("warning", None, f"cannot read {path}: {error.strerror}")
        return
    when = time.strftime("%Y-%m-%d %H:%M", time.localtime(date))
    if not line and not downloaded:
        report(
            "warning",
            "empty-log",
            f"the launcher could not write its log on {when}. The disk may be full",
        )
        return
    match = RESULT_RE.fullmatch(line)
    if not match:
        report("ok", None, f"this log does not say how the start ended: {path}")
        return
    result, reason = match.groups()
    if result in ("failed", "update-failed"):
        code = reason or "other"
        text = {**START_FAILURES, **DOWNLOAD_FAILURES}.get(code, code)
        what = "start from the menu"
        if result == "update-failed":
            what = "download of its update"
        message = f"the last {what} failed on {when}: {text}"
        if downloaded and code not in START_FAILURES:
            report("ok", code, f"{message}. By now, the app is downloaded")
        else:
            report("warning", code, f"{message}. Details: {path}")
    elif result in ("unfinished", "stopped") and not downloaded:
        if result == "stopped":
            report("warning", result, f"the last start was stopped on {when}")
        elif is_locked(lock_file(app)):
            report("ok", "downloading", "the launcher is downloading it now")
        else:
            report(
                "warning",
                result,
                f"the download that began on {when} was cut off. Details: {path}",
            )
    elif result == "asking" and not downloaded:
        if is_locked(lock_file(app)):
            report("ok", result, "the launcher waits for your answer: download it?")
        else:
            report(
                "warning",
                result,
                f"the launcher was stopped on {when}, while it asked whether to download it",
            )
    elif result == "update-stopped":
        report("ok", result, f"you stopped the download of its update on {when}")
    elif result == "declined":
        report("ok", result, f"you did not want to download it on {when}")
    else:
        report("ok", result, "the last start from the menu did not fail")


def explain_apps(apps, add):
    """`doctor` with names: why an app is not in the menu, or did not start."""
    nix = Nix()
    session = None
    if any(not app.cli_only for app in apps):
        session = desktop_session(nix)
        if not session.certain:
            add(
                "session",
                "warning",
                "found no desktop session, so the search path of this shell is used. "
                "The desktop can have another one: run this in a terminal on the desktop",
            )
    usable = True
    for app in apps:
        paths = app.out_paths
        downloaded = False
        if usable:
            try:
                paths = nix.evaluate(app).paths or []
                downloaded = bool(paths) and not nix.invalid(paths, timeout=30)
            except CliError as error:
                add("nix", "error", str(error))
                usable = False
        check_menu(app, paths, session, add)
        check_last_start(app, downloaded, add)


def finish_doctor(checks, as_json):
    ok = not any(check["status"] == "error" for check in checks)
    if as_json:
        print_json({"ok": ok, "checks": checks})
    else:
        for check in checks:
            say(f"{check['status']:<8} {check['id']}: {check['message']}")
    return EXIT_OK if ok else EXIT_FAILED


def cannot_start(nix, apps):
    """Apps that are not downloaded, in no cache, and cannot be built either."""
    invalid = nix.invalid([path for app in apps for path in app.out_paths or []])
    missing = [
        app
        for app in apps
        if app.mode == "package"
        and app.copy_state != "ready"
        and invalid.intersection(app.out_paths)
        and not (app.drv_path and os.path.isfile(app.drv_path))
    ]
    # Mostly all is well, and one question is faster than one for each app
    if not missing or not nix.dry_run([p for app in missing for p in app.out_paths])[3]:
        return []
    return [app for app in missing if nix.dry_run(app.out_paths)[3] == NO_CACHE]


def cmd_doctor(args):
    checks = []
    if args.names and args.online:
        raise CliError("--online cannot be used with names", EXIT_USAGE)

    def add(check, status, message, app=None, code=None):
        entry = {"id": check, "status": status, "message": message}
        if app:
            entry.update(app=app.name, code=code)
        checks.append(entry)

    manifests = load_manifests()
    if args.names:
        report_problems(manifests, need_apps=False)
        explain_apps(select_apps(manifests, args.names), add)
        return finish_doctor(checks, args.json)
    # Links of unknown apps depend on the manifests of the apps only
    folder_problems = Manifests()
    folders = load_folders(folder_problems)
    for problem in manifests.problems + folder_problems.problems:
        add("manifests", "error", f"{problem['file']}: {problem['message']}")
    if manifests.apps:
        add("manifests", "ok", f"{len(manifests.apps)} app(s) found")
    elif not folders:
        add("manifests", "warning", "no apps found in: " + ", ".join(manifest_dirs()))

    nix = Nix()
    usable = True
    for tool in ("nix-store", "nix"):
        try:
            result = nix.run(tool, "--version", timeout=30)
            if result.returncode != 0:
                raise CliError(f"{tool} does not work: {error_summary(result.stderr)}")
            version = (result.stdout.splitlines() or [""])[0]
            add("nix", "ok", f"{version} at {nix.find(tool)}")
        except CliError as error:
            add("nix", "error", str(error))
            usable = False

    if usable:
        # Works without any experimental feature, but has to open the store
        try:
            nix.invalid([f"{STORE_DIR}/{'0' * 32}-deferred-apps-doctor"], timeout=30)
            add("store", "ok", "the Nix store answers")
        except CliError as error:
            add("store", "error", str(error))
            usable = False

        settings = nix_settings(nix)
        caches = settings.get("substituters")
        if caches is None:
            add(
                "caches",
                "warning",
                "cannot read the settings of Nix",
            )
        elif not caches:
            add(
                "caches",
                "error",
                "no binary cache is configured, packages would be built",
            )
        elif settings.get("substitute") is False:
            # Nix also turns them off when the computer has no network connection
            add(
                "caches",
                "warning",
                "binary caches are off (no network, or substitute = false)",
            )
        else:
            add("caches", "ok", "configured: " + ", ".join(map(hide_secrets, caches)))
            online = args.online
            for cache in caches if args.online else []:
                result = nix.run("nix", "store", "info", "--store", cache, timeout=30)
                if result.returncode == 0:
                    add("caches", "ok", f"{hide_secrets(cache)} answers")
                else:
                    add("caches", "error", f"{hide_secrets(cache)} does not answer")
                    online = False
            if online:
                for app in cannot_start(nix, manifests.apps.values()):
                    add(
                        "apps",
                        "warning",
                        f"{app.name}: cannot start, it is in no cache, and what is "
                        "needed to build it is gone. Rebuild your system with "
                        f"extraApps.{app.name}.keepDrv = true",
                    )

    try:
        roots, others = scan_roots()
    except CliError as error:
        add("gc-roots", "error", str(error))
    else:
        found = len(checks)
        for name in others:
            add("gc-roots", "warning", f"{name}: not made by Deferred Apps")
        if usable:
            stale = stale_roots(manifests, roots, nix)
            for root, reason in stale:
                add("gc-roots", "warning", f"{root.name}: {reason}, see: clean --stale")
            stale_names = {root.name for root, _ in stale}
            for root in roots:
                owner = root_owner(root.name, manifests.apps)
                if root.registered is False and owner and root.name not in stale_names:
                    add(
                        "gc-roots",
                        "warning",
                        f"{root.name}: Nix does not know this link, so it protects nothing. "
                        f"Repair it with: fetch {owner.name}",
                    )
        if len(checks) == found:
            add("gc-roots", "ok", f"{len(roots)} link(s) in {gc_root_dir()}")

    kept = [app for app in manifests.apps.values() if app.copy_state]
    missing = [app.name for app in kept if app.copy_state == "missing"]
    if missing:
        add(
            "compressed",
            "warning",
            f"no compressed copy yet of {', '.join(missing)}, see: "
            "systemctl status deferred-apps-compressed.service",
        )
    elif kept:
        add("compressed", "ok", f"compressed copies of {len(kept)} app(s) are ready")

    if folders:
        failed = [
            folder
            for folder, download in zip(folders, folder_downloads(nix, folders))
            if download == "failed"
        ]
        for folder in failed:
            add(
                "folders",
                "warning",
                f"{folder.path}: the last download failed, see: "
                f"journalctl -u deferred-path-{folder.name}.service",
            )
        if not failed:
            add("folders", "ok", f"{len(folders)} folder(s) found")

    return finish_doctor(checks, args.json)


# =============================================================================
# Savings: what deferring the apps of this computer would free
# =============================================================================

# Packages that only collect others. An app is what such an environment links to,
# and an app that is deferred disappears from all of them.
ENVIRONMENT_NAMES = {
    "system-path",
    "user-environment",
    "profile",
    "home-manager-path",
}
# Lists that are generated from everything installed, so they keep nothing: the
# manual pages of NixOS, and those of flatnix and nixos-selinux
INDEX_NAMES = {"man-paths", "flatnix-apps-index.json", "selinux-labels"}
# A launcher does not provide these, so a package that has them should stay
INTEGRATION_DIRS = (
    "etc/udev/rules.d",
    "lib/udev/rules.d",
    "lib/systemd/system",
    "lib/systemd/user",
    "share/systemd/user",
    "share/dbus-1/system-services",
    "share/xdg-desktop-portal/portals",
)
# More than this from no cache, and the first launch would be a real build. Wrapper
# scripts are often made on the computer itself and are far smaller.
LOCAL_BUILD_LIMIT = 10 * 1024**2


@dataclass
class StoreInfo:
    size: int
    references: set
    deriver: str | None
    # "cache" when a cache signed it, "local" when it was built here, or "unknown"
    source: str


@dataclass
class InstalledApp:
    name: str
    path: str
    # The path and other outputs of the same package that are installed as well
    installed: set
    desktop_ids: list = field(default_factory=list)
    profiles: list = field(default_factory=list)
    # Everything that only this app needs
    freed: set = field(default_factory=set)
    needed_by: list = field(default_factory=list)
    attr: str | None = None
    unfree: bool = False


def package_name(path):
    """The name without the version, split like Nix does it."""
    name = re.split(r"-(?![a-zA-Z])", path_name(path), maxsplit=1)[0]
    return name.removesuffix("-wrapped") or name


def store_hops(path):
    """The store paths that a file is found through, one symlink after the other."""
    hops = []
    for _ in range(64):
        root = store_root(path)
        if root is None:
            break
        if root not in hops:
            hops.append(root)
        current = root
        parts = path[len(root) :].strip("/").split("/")
        for index, part in enumerate(parts):
            current = os.path.join(current, part)
            if os.path.islink(current):
                target = os.path.join(os.path.dirname(current), os.readlink(current))
                path = os.path.normpath(os.path.join(target, *parts[index + 1 :]))
                break
        else:
            break
    return hops


def is_menu_entry(path):
    values = read_menu_entry(path) or {}
    return values.get("Type") == "Application" and "true" not in (
        values.get("NoDisplay"),
        values.get("Hidden"),
    )


def installed_profiles():
    """Pairs of a label and the directory of a profile of the system or the user."""
    home = os.path.expanduser("~")
    user = user_name()
    profiles = [("system", "/run/current-system/sw")]
    if NAME_RE.fullmatch(user):
        profiles.append(("user", f"/etc/profiles/per-user/{user}"))
    profiles += [
        ("user", f"{home}/.nix-profile"),
        ("user", f"{state_home()}/nix/profile"),
        ("system", "/nix/var/nix/profiles/default"),
    ]
    return [(label, path) for label, path in profiles if os.path.exists(path)]


def installed_roots():
    """Store paths that are in use, apart from old generations."""
    roots = ["/run/current-system", f"{state_home()}/home-manager/gcroots/current-home"]
    roots += [path for _, path in installed_profiles()]
    # Nix refuses all paths if one is gone, for example after a home directory was copied
    # to another computer
    found = {store_root(os.path.realpath(p)) for p in roots if os.path.exists(p)}
    return sorted(found - {None})


def parse_path_info(text):
    """The output of `nix path-info --json`, which differs between versions."""
    data = json.loads(text)
    if isinstance(data, list):
        data = {item["path"]: item for item in data if item.get("valid", True)}
    data = data.get("info", data)
    result = {}
    for path, item in data.items():
        if item is None:
            continue
        signatures = item.get("signatures") or []
        source = "local" if item.get("ultimate") else "unknown"
        deriver = item.get("deriver")
        result[os.path.join(STORE_DIR, path)] = StoreInfo(
            size=int(item["narSize"]),
            references={os.path.join(STORE_DIR, r) for r in item["references"]},
            deriver=os.path.join(STORE_DIR, deriver) if deriver else None,
            source="cache" if signatures else source,
        )
    return result


def path_info(nix, paths, *args):
    """StoreInfo of paths, or None when Nix fails."""
    # Versions before the option was added refuse it, later ones demand it
    for formats in (["--json-format", "1"], []):
        result = nix.run("nix", "path-info", "--json", *formats, *args, *paths)
        if result.returncode == 0:
            try:
                return parse_path_info(result.stdout)
            except (ValueError, KeyError, TypeError, AttributeError):
                raise CliError("the output of Nix was not understood") from None
    nix.path_info_error = error_summary(result.stderr)
    return None


def find_installed_apps(info):
    """Apps with a menu entry, the environments, and the number of launchers."""
    apps, environments, launchers = {}, set(), set()
    for label, profile in installed_profiles():
        directory = os.path.join(os.path.realpath(profile), "share/applications")
        for parent, _, files in os.walk(directory, followlinks=True):
            for file in sorted(files):
                entry = os.path.join(parent, file)
                if not file.endswith(".desktop"):
                    continue
                hops = store_hops(entry)
                members = [p for p in hops if path_name(p) not in ENVIRONMENT_NAMES]
                environments.update(p for p in hops if p not in members)
                if not members or members[0] not in info:
                    continue
                path = members[0]
                if path_name(path).startswith("deferred-"):
                    launchers.add(path)
                    continue
                if not is_menu_entry(entry):
                    continue
                app = apps.setdefault(
                    path, InstalledApp(package_name(path), path, {path})
                )
                if file[: -len(".desktop")] not in app.desktop_ids:
                    app.desktop_ids.append(file[: -len(".desktop")])
                if label not in app.profiles:
                    app.profiles.append(label)
    return sorted(apps.values(), key=lambda app: app.path), environments, launchers


def reachable(info, start, skip=frozenset()):
    seen = set(start) - skip
    todo = list(seen)
    while todo:
        for path in info[todo.pop()].references:
            if path not in seen and path not in skip and path in info:
                seen.add(path)
                todo.append(path)
    return seen


def compute_savings(info, roots, apps, environments):
    """Fill in `freed` and `needed_by`. Returns the apps that need each path.

    Deferring an app removes the links to it from the environments. A path becomes
    free when nothing else leads to it: no other app, service or setting.
    """
    environments = environments & set(info)
    members = set().union(*(info[env].references for env in environments))
    for app in apps:
        deriver = info[app.path].deriver
        if deriver:
            app.installed |= {p for p in members if info[p].deriver == deriver}
    linked = set().union(*(app.installed for app in apps))
    graph = {}
    for path, item in info.items():
        references = item.references
        if path in environments:
            references = references - linked
        elif path_name(path) in INDEX_NAMES:
            references = set()
        graph[path] = StoreInfo(item.size, references, item.deriver, item.source)
    # What stays even without any of the apps
    kept = reachable(graph, roots)
    users = {}
    for index, app in enumerate(apps):
        for path in reachable(graph, app.installed - kept, frozenset(kept)):
            users.setdefault(path, set()).add(index)
    for index, app in enumerate(apps):
        app.freed = {path for path, needed in users.items() if needed == {index}}
        if app.path not in app.freed:
            others = {apps[i].name for i in users.get(app.path, set()) - {index}}
            others |= {
                path_name(path)
                for path in kept
                if app.path in graph[path].references and path != app.path
            }
            app.needed_by = sorted(others)
    return users


def freed_together(info, users, chosen):
    return sum(info[path].size for path, needed in users.items() if needed <= chosen)


def look_up_attributes(nix, apps):
    """Find the names in the nixpkgs of this computer, without a network."""
    names = sorted({app.name for app in apps if ATTR_RE.fullmatch(app.name)})
    if not names:
        return
    # JSON strings without "$" and control characters are Nix strings as well
    listed = " ".join(json.dumps(name) for name in names)
    expression = f"""pkgs: builtins.listToAttrs (map (name: {{
      inherit name;
      value = builtins.concatMap (path:
        let
          package = pkgs.lib.attrByPath path null pkgs;
          # The name can also be that of a function or of a set of packages
          known = builtins.tryEval (
            pkgs.lib.isDerivation package && pkgs.lib.getName package == name
          );
        in
        if known.value then [ {{
          attr = pkgs.lib.concatStringsSep "." path;
          unfree = package.meta.unfree or false;
        }} ] else [ ]
      ) [ [ name ] [ "kdePackages" name ] ];
    }}) [ {listed} ])"""
    system = f"{os.uname().machine}-linux"
    result = nix.run(
        "nix",
        *["eval", "--json", *OFFLINE_ARGS],
        f"nixpkgs#legacyPackages.{system}",
        *["--apply", expression],
        env=OFFLINE_ENV,
        timeout=30,
    )
    if result.returncode != 0:
        return
    try:
        found = json.loads(result.stdout)
        for app in apps:
            for match in found.get(app.name, [])[:1]:
                if ATTR_RE.fullmatch(match["attr"]):
                    app.attr = match["attr"]
                    app.unfree = match["unfree"] is True
    except (ValueError, KeyError, TypeError, AttributeError):
        return


def check_caches(nix, info, paths):
    """Ask the configured caches which paths they have, and update the sources."""
    caches = [
        cache
        for cache in nix_settings(nix).get("substituters") or []
        if isinstance(cache, str) and not cache.startswith("-")
    ]
    if not caches:
        raise CliError("no binary cache is configured, or Nix does not show them")
    missing = set(paths)
    answered = False
    for cache in caches:
        absent = set()
        for part in chunks(sorted(missing)):
            result = nix.run(
                "nix-store",
                *["--store", cache, "--check-validity", "--print-invalid", *part],
                timeout=60,
            )
            if result.returncode != 0:
                warn(f"{hide_secrets(cache)}: {error_summary(result.stderr)}")
                break
            absent.update(result.stdout.splitlines())
        else:
            answered = True
            for path in missing - absent:
                info[path].source = "cache"
            missing &= absent
    if not answered:
        raise CliError("no binary cache answered, try again without --check-cache")
    for path in missing:
        info[path].source = "local"


def judge(app, info, min_size):
    """Whether to defer an app: a word for programs and a reason for people."""
    size = sum(info[path].size for path in app.freed)
    local = sum(info[p].size for p in app.freed if info[p].source == "local")
    if app.needed_by:
        shown = ", ".join(app.needed_by[:2])
        more = len(app.needed_by) - 2
        shown += f" and {more} more" if more > 0 else ""
        return "needed", f"keep, stays on the disk because of {shown}"
    if size < min_size:
        return "small", "keep, too small to be worth it"
    if app.unfree or local > LOCAL_BUILD_LIMIT:
        reason = "unfree, " if app.unfree else ""
        return "not-cached", f"keep, {reason}no binary cache has it"
    if any(os.path.isdir(os.path.join(app.path, d)) for d in INTEGRATION_DIRS):
        return "integration", "keep, it also installs services or device rules"
    if info[app.path].source == "unknown":
        return "defer", "defer if you rarely open it, but see --check-cache"
    return "defer", "defer if you rarely open it"


def config_block(apps):
    lines = [
        "programs.deferredApps = {",
        "  enable = true;",
        "  packages = with pkgs; [",
    ]
    names = {}
    for app in apps:
        names.setdefault(app.attr or app.name, app.attr is not None)
    for name, known in sorted(names.items()):
        lines.append(f"    {name}" + ("" if known else " # check this name"))
    return "\n".join([*lines, "  ];", "};"])


def cmd_savings(args):
    nix = Nix()
    roots = installed_roots()
    if not roots:
        raise CliError("found neither a NixOS system nor a Nix profile")
    info = path_info(nix, roots, "-r")
    if info is None:
        raise CliError(f"nix failed: {nix.path_info_error}", EXIT_NO_NIX)
    apps, environments, launchers = find_installed_apps(info)
    users = compute_savings(info, roots, apps, environments)

    def size_of(app):
        return sum(info[path].size for path in app.freed)

    min_size = args.min_size * 1024**2
    if args.names:
        known = {name for app in apps for name in (app.name, *app.desktop_ids)}
        missing = [name for name in args.names if name not in known]
        if missing:
            raise CliError(
                f"no such app with a menu entry: {', '.join(missing)}", EXIT_NO_SUCH_APP
            )
        shown = [app for app in apps if {app.name, *app.desktop_ids} & set(args.names)]
    else:
        shown = apps
    shown = sorted(shown, key=lambda app: (-size_of(app), app.name))
    candidates = [app for app in shown if args.names or size_of(app) >= min_size]
    look_up_attributes(nix, candidates)
    if args.check_cache and candidates:
        check_caches(nix, info, set().union(*(app.freed for app in candidates)))

    verdicts = {app.path: judge(app, info, min_size) for app in shown}
    if args.names:
        chosen = [app for app in shown if verdicts[app.path][0] != "needed"]
    else:
        chosen = [app for app in shown if verdicts[app.path][0] == "defer"]
    together = freed_together(info, users, {apps.index(app) for app in chosen})
    everything = freed_together(info, users, set(range(len(apps))))
    worth_it = bool(chosen) and together >= min_size
    config = config_block(chosen) if chosen and (worth_it or args.names) else None

    if args.json:
        print_json(
            {
                "apps": [
                    {
                        "name": app.name,
                        "storePath": app.path,
                        "desktopIds": [f"{name}.desktop" for name in app.desktop_ids],
                        "profiles": app.profiles,
                        "freedSize": size_of(app),
                        "verdict": verdicts[app.path][0],
                        "reason": verdicts[app.path][1],
                        "neededBy": app.needed_by,
                        "source": info[app.path].source,
                        "attr": app.attr,
                        "unfree": app.unfree if app.attr else None,
                    }
                    for app in shown
                ],
                "chosen": [app.name for app in chosen],
                "chosenFreedSize": together,
                "allFreedSize": everything,
                "installedSize": sum(item.size for item in info.values()),
                "deferredApps": len(launchers),
                "worthIt": worth_it,
                "config": config,
            }
        )
        return EXIT_OK

    if not apps:
        say("Found no installed app with a menu entry, so there is nothing to defer.")
        return EXIT_OK
    listed = shown if args.names or args.all else candidates
    if listed:
        print_table(
            ["NAME", "WOULD FREE", "ADVICE"],
            [
                [app.name, human_size(size_of(app)), verdicts[app.path][1]]
                for app in listed
            ],
        )
        say()
    if len(listed) < len(shown):
        say(
            f"{len(shown) - len(listed)} other app(s) would free less than "
            f"{args.min_size} MiB each, see: --all"
        )
    if len(chosen) > 1:
        what = "of these apps" if args.names else "large apps"
        say(
            f"Deferring {len(chosen)} {what} frees {human_size(together)} together, "
            "which includes libraries that only they share."
        )
    elif chosen:
        say(f"Deferring {chosen[0].name} frees {human_size(together)}.")
    if not args.names:
        say(
            f"All {len(apps)} apps with a menu entry: {human_size(everything)}, of "
            f"{human_size(sum(item.size for item in info.values()))} installed."
        )
    if not worth_it:
        say()
        say("Deferred Apps is not worth it here: it would free too little.")
    if chosen:
        say()
        say(
            "This command does not know how often you open an app. Defer only what you "
            "rarely open: the first launch waits for the download and takes the space again."
        )
    if config:
        say()
        say(
            "To defer, set up the module (https://github.com/WitteShadovv/deferred-apps), "
            "remove the app where it is installed now, and add:"
        )
        print()
        for line in config.split("\n"):
            say(f"  {line}")
        say()
        say(
            "The space is free after a rebuild, once old generations are deleted and "
            "nix-collect-garbage has run."
        )
    return EXIT_OK


# =============================================================================
# Rescue: one build without a package that fails
# =============================================================================

# The build replaces this with the directory of rescue.nix and the source of the launchers
RESCUE_DIR = os.path.dirname(os.path.abspath(__file__))

CONFIGURATION_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._@+-]{0,200}")
REFUSED_RE = re.compile(
    r"is marked as (broken|insecure)|has an unfree license|is not available on"
)
KINDS = {"nixos": "nixosConfigurations", "home-manager": "homeConfigurations"}


@dataclass
class Failure:
    drv_path: str
    details: list

    @property
    def name(self):
        return path_name(self.drv_path).removesuffix(".drv")


class Configuration:
    """A NixOS or Home Manager configuration in a flake."""

    def __init__(self, nix, reference, impure):
        flake, _, name = reference.partition("#")
        name = name or os.uname().nodename
        if not FLAKE_REF_RE.fullmatch(flake) or not CONFIGURATION_RE.fullmatch(name):
            raise CliError("give a flake and a name, such as .#myhost", EXIT_USAGE)
        self.nix = nix
        self.flake = flake
        self.name = name
        self.kind = None
        # The flake stays as it is, also without a complete lock file
        self.args = ["--no-write-lock-file", *(["--impure"] if impure else [])]

    def evaluate(self, kind, arguments):
        """Apply rescue.nix to the configuration. Returns (value, error)."""
        with open(f"{RESCUE_DIR}/rescue.nix", encoding="utf-8") as file:
            function = file.read()
        result = self.nix.run(
            "nix",
            "eval",
            "--json",
            *self.args,
            f'{self.flake}#{KINDS[kind]}."{self.name}"',
            "--apply",
            f'machine: let result = ({function}) {{ kind = "{kind}"; {arguments} }} machine; '
            "in { inherit (result) build original; packages = result.packages or [ ]; }",
        )
        if result.returncode != 0:
            return None, result.stderr or ""
        try:
            value = json.loads(result.stdout)
            if DRV_RE.fullmatch(value["build"]):
                return value, None
        except (ValueError, KeyError, TypeError):
            pass
        return None, "error: the output of Nix was not understood"

    def describe(self):
        for kind in KINDS:
            value, error = self.evaluate(kind, "")
            if error is None:
                self.kind = kind
                return value
            if "does not provide attribute" not in error:
                refused = REFUSED_RE.search(error)
                raise CliError(
                    f"{error_summary(error)} -- "
                    + (
                        "Nix refuses this package, so there is nothing to build. Rescue "
                        "cannot help: change the configuration."
                        if refused
                        else "The configuration itself has an error. Rescue only helps when a "
                        "package cannot be built or downloaded."
                    )
                )
        raise CliError(
            f"{self.flake} has no NixOS or Home Manager configuration '{self.name}'"
        )

    def without(self, drv_path, build_drv):
        """The recipe of the same configuration with a launcher for a package."""
        source = f"{RESCUE_DIR}/source"
        result = self.nix.run("nix", "hash", "path", source)
        if result.returncode != 0:
            raise CliError(f"nix failed: {error_summary(result.stderr)}")
        value, error = self.evaluate(
            self.kind,
            f'drvPath = "{drv_path}"; source = builtins.fetchTree {{ type = "path"; '
            f'path = "{source}"; narHash = "{result.stdout.strip()}"; }};',
        )
        if error is not None:
            raise CliError(
                f"the configuration does not work with a launcher: {error_summary(error)}"
            )
        # The build before can have taken hours
        if value["original"] != build_drv:
            raise CliError(
                "the configuration has changed in the meantime. Start rescue again."
            )
        return value["build"]


def build(nix, drv_path):
    """Build everything that can be built. Returns the path or None, and messages."""
    command = ["build", "--no-link", "--print-out-paths", "--keep-going"]
    result = nix.run("nix", *command, f"{drv_path}^out", echo_errors=True)
    path = result.stdout.strip()
    if result.returncode == 0 and STORE_PATH_RE.fullmatch(path):
        return path, ""
    return None, result.stderr


def find_failures(nix, messages):
    """The recipes that failed themselves, not because of another one."""
    details = {}
    current = None
    for line in ANSI_RE.sub("", messages).splitlines():
        text = line.strip()
        if text.startswith("error"):
            found = DRV_RE.search(text)
            current = details.setdefault(found[0], []) if found else None
            if found:
                text = text.replace(found[0], "").replace("''", "").strip()
                current.append(text)
        elif current is not None and text.startswith(("Reason:", ">")):
            current.append(text)
    return [
        Failure(drv_path, lines)
        for drv_path, lines in details.items()
        if not nix.closure([drv_path]) & (set(details) - {drv_path})
    ]


def failure_reason(failure):
    """At most the reason and the last lines of the log."""
    reasons = [line for line in failure.details if line.startswith("Reason:")]
    log = [line for line in failure.details if line.startswith(">") and line != ">"]
    return [*(reasons or failure.details)[:1], *log[-3:]]


def needed_directly_by(nix, drv_path, pending):
    """Names of the recipes in `pending` that use this one."""
    users = set(nix.query("-q", "--referrers", drv_path)) - {drv_path}
    names = {path_name(path).removesuffix(".drv") for path in users & pending}
    return ", ".join(sorted(names)[:3]) or "the configuration itself"


def find_replaceable(nix, failures, value):
    """The one installed app that all failures belong to. Raises CliError."""
    # Not everything that refers to a recipe needs it: with keepDrv, a launcher is
    # built and only contains the recipe of its app
    pending = nix.pending_builds(value["build"])
    owners = {}
    for failure in failures:
        affected = set(nix.query("-q", "--referrers-closure", failure.drv_path))
        found = {
            item["drvPath"]: item
            for item in value["packages"]
            if item["drvPath"] in affected & pending
        }
        if not found:
            user = needed_directly_by(nix, failure.drv_path, pending)
            raise CliError(
                f"{failure.name} is not part of an installed app, it is needed by {user}. "
                "A launcher cannot replace that."
            )
        if len(found) > 1:
            names = ", ".join(sorted({item["name"] for item in found.values()})[:5])
            raise CliError(
                f"several installed packages need {failure.name}: {names}. "
                "Rescue replaces only one app."
            )
        owners.update(found)
    if len(owners) > 1:
        names = ", ".join(sorted(item["name"] for item in owners.values()))
        raise CliError(f"more than one app failed: {names}. Rescue replaces only one.")
    app = next(iter(owners.values()))
    if not app["program"]:
        raise CliError(
            f"{app['name']} does not say which program it starts, so it is a library or "
            "something else that a launcher cannot replace."
        )
    return app


def cmd_rescue(args):
    nix = Nix()
    configuration = Configuration(nix, args.flake, args.impure)
    say(f"Evaluating {configuration.name}")
    sys.stdout.flush()
    value = configuration.describe()
    say("Building it, to find what fails")
    sys.stdout.flush()
    path, messages = build(nix, value["build"])
    if path:
        say()
        say(f"Nothing fails, so there is nothing to rescue: {path}")
        return EXIT_OK

    failures = find_failures(nix, messages)
    if not failures:
        raise CliError("Nix failed, but did not say which package is the reason")
    say()
    for failure in failures:
        say(f"Failed: {failure.name}")
        for line in failure_reason(failure):
            say(f"  {line}")
    sys.stdout.flush()
    app = find_replaceable(nix, failures, value)
    rescued = configuration.without(app["drvPath"], value["build"])
    pending = nix.pending_builds(rescued)
    remaining = pending & {failure.drv_path for failure in failures}
    if remaining:
        needed = app["drvPath"]
        if needed not in pending:
            needed = min(remaining)
        raise CliError(
            f"{app['name']} is also needed by {needed_directly_by(nix, needed, pending)}, "
            "so the build would still fail with a launcher."
        )

    places = sorted(
        {p["place"] for p in value["packages"] if p["drvPath"] == app["drvPath"]}
    )
    say()
    say(f"Only the app {app['name']} needs it, installed for: {', '.join(places)}.")
    say(
        f"Rescue can build the same configuration with a launcher for {app['name']} instead. "
        "The launcher gets the app when you open it, which fails as long as the problem lasts."
    )
    say(
        "This is for one build. Your files stay as they are, and the next normal rebuild "
        "tries the real package again."
    )
    sys.stdout.flush()
    if not args.yes and not confirm(
        f"Build with a launcher instead of {app['name']}?",
        "nothing was built. Add --yes to build with the launcher.",
    ):
        say("Nothing was built.")
        return EXIT_FAILED

    path, messages = build(nix, rescued)
    if not path:
        names = [failure.name for failure in find_failures(nix, messages)]
        raise CliError(f"this build failed as well: {', '.join(names) or 'see above'}")
    say()
    say(f"Built, with a launcher instead of {app['name']}: {path}")
    say("Nothing is active yet. To switch to it, run:")
    print()
    if configuration.kind == "nixos":
        say(f"  sudo nix-env -p /nix/var/nix/profiles/system --set {path} \\")
        say(f"    && sudo {path}/bin/switch-to-configuration switch")
    else:
        say(f"  {path}/activate")
    print()
    say(
        "Do it before the next garbage collection, which can remove the result. "
        f"The next normal rebuild tries the real {app['name']} again."
    )
    return EXIT_OK


# =============================================================================
# Command line
# =============================================================================

# The app search with its own subcommands. default.nix puts it here if it is installed
SEARCH = ""
SEARCH_COMMANDS = {
    "search": "find an app in nixpkgs by name or purpose",
    "run": "download and start an app in the terminal",
    "open": "the same in a window",
}


def app_name(value):
    if not NAME_RE.fullmatch(value):
        raise argparse.ArgumentTypeError(f"not a valid app name: {clean(value)}")
    return value


def min_size(value):
    if not re.fullmatch(r"[0-9]{1,9}", value):
        raise argparse.ArgumentTypeError("not a whole number of MiB")
    return int(value)


def build_parser():
    parser = argparse.ArgumentParser(
        prog="deferred-apps",
        description="See and manage the apps installed by Deferred Apps.",
        epilog=EXIT_CODES_HELP,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    commands = parser.add_subparsers(dest="command", metavar="COMMAND", required=True)

    def command(name, run, text, details, aliases=()):
        sub = commands.add_parser(
            name, aliases=aliases, help=text, description=details, allow_abbrev=False
        )
        sub.set_defaults(run=run)
        sub.add_argument(
            "names", nargs="*", type=app_name, metavar="NAME", help="name of an app"
        )
        return sub

    def json_flag(sub):
        sub.add_argument("--json", action="store_true", help="print JSON")

    status = command(
        "status",
        cmd_status,
        "show which apps are downloaded, protected, and their size",
        "Show which apps are downloaded, whether a GC root protects them, and their size on "
        "disk. Does not use the network unless --online is given.",
        aliases=["list"],
    )
    status.add_argument(
        "--online",
        action="store_true",
        help="let Nix use the network to look up apps by name",
    )
    json_flag(status)

    size = command(
        "size",
        cmd_size,
        "ask the binary caches how much has to be downloaded",
        "Ask the configured binary caches how much has to be downloaded. Downloads no package. "
        "Without names, shows all apps.",
    )
    size.add_argument("--all", action="store_true", help="all apps (default)")
    json_flag(size)

    savings = command(
        "savings",
        cmd_savings,
        "show what deferring your installed apps would free",
        "Show how much space deferring the desktop apps of this computer would free, and "
        "which ones are worth it. Works without the module, changes nothing and uses no "
        "network unless --check-cache is given.",
    )
    savings.add_argument(
        "--min-size",
        type=min_size,
        default=100,
        metavar="MIB",
        help="call an app large from this size on (default: 100)",
    )
    savings.add_argument("--all", action="store_true", help="also list small apps")
    savings.add_argument(
        "--check-cache",
        action="store_true",
        help="ask your binary caches if they have the large apps",
    )
    json_flag(savings)

    fetch = command(
        "fetch",
        cmd_fetch,
        "download apps now, for example before going offline",
        "Download apps now. Apps with gcRoot = true or keepFor also get their GC root.",
    )
    fetch.add_argument("--all", action="store_true", help="all apps")
    fetch.add_argument(
        "--updates",
        action="store_true",
        help="only apps of which an older version is on this computer; finds those "
        'with gcRoot, keepFor or updates = "background"',
    )

    stop = command(
        "stop",
        cmd_stop,
        "stop downloads that were started by opening an app",
        "Stop the download of an app that you have opened, or of its update in the "
        "background. The app does not open. This does not stop `deferred-apps fetch`, "
        "the system fetch service, folders, or apps in the recipe mode of flatnix.",
    )
    stop.add_argument("--all", action="store_true", help="all of these downloads")

    sandbox = commands.add_parser(
        "sandbox",
        help="show or change whether an app runs in the sandbox",
        description="For apps that ask at the first launch whether to run in the sandbox "
        "of flatnix (option flatnix.ask). Shows the answer, or changes it from the next "
        "launch on.",
        allow_abbrev=False,
    )
    sandbox.add_argument("name", type=app_name, metavar="NAME", help="name of an app")
    sandbox.add_argument(
        "answer",
        nargs="?",
        choices=["on", "off", "ask"],
        help="run in the sandbox, run without one, or ask again",
    )
    sandbox.set_defaults(run=cmd_sandbox)

    clean_parser = command(
        "clean",
        cmd_clean,
        "remove GC roots, so that Nix can delete the packages",
        "Remove GC root links made by Deferred Apps, after showing them. This never deletes "
        "packages and never starts a garbage collection.",
    )
    clean_parser.add_argument(
        "--stale",
        action="store_true",
        help="links that are broken, outdated or of removed apps",
    )
    clean_parser.add_argument("--all", action="store_true", help="all links")
    clean_parser.add_argument("--yes", "-y", action="store_true", help="do not ask")

    rescue = commands.add_parser(
        "rescue",
        help="build a system without the one app that fails to build",
        description="For a rebuild that fails because one app cannot be built or downloaded. "
        "Finds that app and, after asking, builds the same NixOS or Home Manager "
        "configuration with a launcher in its place. Changes no file and does not switch.",
        allow_abbrev=False,
    )
    rescue.add_argument(
        "flake",
        metavar="FLAKE#NAME",
        help="the configuration, such as .#myhost (NAME defaults to the host name)",
    )
    rescue.add_argument(
        "--impure", action="store_true", help="if your rebuild needs --impure as well"
    )
    rescue.add_argument("--yes", "-y", action="store_true", help="do not ask")
    rescue.set_defaults(run=cmd_rescue)

    doctor = command(
        "doctor",
        cmd_doctor,
        "look for problems, or explain why an app does not show or start",
        "Without names, look for problems with Nix, the manifests and the GC roots. With "
        "names, say why an app is not in the menu, and why its last start from the menu "
        "failed.",
    )
    doctor.add_argument(
        "--online", action="store_true", help="also contact the binary caches"
    )
    json_flag(doctor)
    if SEARCH:
        for name, text in SEARCH_COMMANDS.items():
            commands.add_parser(name, help=text)  # see main
    return parser


def user_environment():
    """The environment as it was given to this command, for the apps that it starts.

    Python sets LC_CTYPE=C.UTF-8 if there is no language, or one that it does not find.
    """
    environment = dict(os.environ)
    try:
        with open("/proc/self/environ", "rb") as file:
            given = re.search(rb"\0LC_CTYPE=([^\0]*)", b"\0" + file.read())
    except OSError:
        return environment
    environment.pop("LC_CTYPE", None)
    if given:
        environment["LC_CTYPE"] = os.fsdecode(given[1])
    return environment


def main():
    # For the shell completions
    if sys.argv[1:] == ["__names"]:
        print("\n".join(load_manifests().apps))
        return EXIT_OK
    if sys.argv[1:] and sys.argv[1] in SEARCH_COMMANDS:
        if not SEARCH:
            raise CliError(
                "the app search is not installed. "
                "Set programs.deferredApps.search.enable = true.",
                EXIT_USAGE,
            )
        os.execve(SEARCH, [SEARCH, *sys.argv[1:]], user_environment())
    args = build_parser().parse_args()
    if args.command == "size" and args.all and args.names:
        raise CliError("give the names of apps, or --all", EXIT_USAGE)
    return args.run(args)


# These only show something. If nobody reads the rest, that is no failure.
READ_ONLY = ("status", "list", "size", "savings", "doctor", "__names")


if __name__ == "__main__":
    # Python has None in place of a stream that was closed before the start
    for stream, mode in (("stdin", "r"), ("stdout", "w"), ("stderr", "w")):
        if getattr(sys, stream) is None:
            setattr(sys, stream, open(os.devnull, mode))  # noqa: SIM115
    code = None
    try:
        try:
            code = main()
        except SystemExit as stop:
            # From argparse, for example after --help
            code = stop.code
        sys.stdout.flush()
    except CliError as error:
        warn(str(error))
        code = error.code
    except KeyboardInterrupt:
        code = 130
    except BrokenPipeError:
        # The reader, such as `head`, is done. Avoid a second error at exit.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        if code is None:
            # Others end here before they have done their work
            code = EXIT_OK if sys.argv[1] in READ_ONLY else EXIT_FAILED
    except OSError as error:
        if error.errno not in (errno.ENOSPC, errno.EDQUOT):
            raise
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        warn(error.strerror)
        code = EXIT_FAILED
    sys.exit(code)
