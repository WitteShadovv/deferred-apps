"""Output, exit codes, patterns and manifests, for all files of the command."""

import json
import os
import pwd
import re
import stat
import sys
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
