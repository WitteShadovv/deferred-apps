#!/usr/bin/env python3
"""Write lib/desktop-entries.json: the menu entries of the apps in nixpkgs.

update-desktop-entries.py [--max-mb N] [DIRECTORY]

A launcher shows the name, the file types and so on from the desktop entry of the app.
Evaluation only knows it if nixpkgs writes the entry itself. For other packages it is a
file in the package. This script reads these files from cache.nixos.org, without storing
the packages.

Packages larger than N MB, 20 if not given, are only read for the apps in
search/index.json. The others keep the entry that they have in the list already. This
downloads about 13 GB. DIRECTORY means the same as in update-app-ids.py. The script
needs Python 3.14 for zstd.
"""

from __future__ import annotations

import argparse
import collections
import concurrent.futures
import http.client
import importlib.machinery
import importlib.util
import json
import math
import pathlib
import re
import shlex
import sys
import threading
from collections.abc import Collection

from compression import zstd

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGET = ROOT / "lib/desktop-entries.json"
KNOWN_APPS = ROOT / "search/index.json"
CACHE = "cache.nixos.org"
FILES = r"/share/applications/[^/]+\.desktop$"
# attribute.output  size  type  /nix/store/<hash>-<name>/share/applications/<file>
LINE = re.compile(
    r"(?P<attr>[^\s()]+)\.[a-z0-9_]+ +[\d,]+ \w "
    r"(?P<path>/nix/store/[a-z0-9]{32}-(?P<name>[^/]+))/(?P<file>share/applications/[^/]+\.desktop)"
)
STORE_FILE = re.compile(r"(/nix/store/[a-z0-9]{32}-[^/]+)/(.+)")
# What a launcher uses, see package.nix
KEYS = (
    "Name",
    "GenericName",
    "Comment",
    "Icon",
    "Exec",
    "Terminal",
    "Categories",
    "Keywords",
    "MimeType",
    "Actions",
    "StartupWMClass",
)
# The entries of these only talk to one that runs already, for example to open its web page.
# A launcher has to start the program itself.
NOT_THE_APP = frozenset(["darkman", "syncthing", "xfce4-panel"])
# Other versions of the app have the same name in nixpkgs, and so does the next one
VERSION = re.compile(r" v?\d+(\.\d+)+(?= |$)")
# The registered categories of the menu specification. Others are an error in an entry,
# and so are TrayIcon, Applet and Shell without OnlyShowIn.
CATEGORIES = frozenset(
    [
        "AudioVideo",
        "Audio",
        "Video",
        "Development",
        "Education",
        "Game",
        "Graphics",
        "Network",
        "Office",
        "Science",
        "Settings",
        "System",
        "Utility",
        "2DGraphics",
        "3DGraphics",
        "Accessibility",
        "ActionGame",
        "AdventureGame",
        "Adult",
        "Amusement",
        "ArcadeGame",
        "Archiving",
        "Art",
        "ArtificialIntelligence",
        "Astronomy",
        "AudioVideoEditing",
        "Biology",
        "BlocksGame",
        "BoardGame",
        "Building",
        "COSMIC",
        "Calculator",
        "Calendar",
        "CardGame",
        "Chart",
        "Chat",
        "Chemistry",
        "Clock",
        "Compression",
        "ComputerScience",
        "ConsoleOnly",
        "Construction",
        "ContactManagement",
        "Core",
        "DataVisualization",
        "Database",
        "Debugger",
        "DesktopSettings",
        "Dialup",
        "Dictionary",
        "DiscBurning",
        "Documentation",
        "Economy",
        "Electricity",
        "Electronics",
        "Email",
        "Emulator",
        "Engineering",
        "Feed",
        "FileManager",
        "FileTools",
        "FileTransfer",
        "Filesystem",
        "Finance",
        "FlowChart",
        "GNOME",
        "GTK",
        "GUIDesigner",
        "Geography",
        "Geology",
        "Geoscience",
        "HamRadio",
        "HardwareSettings",
        "History",
        "Humanities",
        "IDE",
        "IRCClient",
        "ImageProcessing",
        "InstantMessaging",
        "Java",
        "KDE",
        "KidsGame",
        "LXQt",
        "Languages",
        "Literature",
        "LogicGame",
        "Maps",
        "Math",
        "MedicalSoftware",
        "Midi",
        "Mixer",
        "Monitor",
        "Motif",
        "Music",
        "News",
        "NumericalAnalysis",
        "OCR",
        "P2P",
        "PDA",
        "PackageManager",
        "ParallelComputing",
        "Photography",
        "Physics",
        "Player",
        "Presentation",
        "Printing",
        "Profiling",
        "ProjectManagement",
        "Publishing",
        "Qt",
        "RasterGraphics",
        "Recorder",
        "RemoteAccess",
        "RevisionControl",
        "Robotics",
        "RolePlaying",
        "Scanning",
        "Security",
        "Sequencer",
        "Shooter",
        "Simulation",
        "Spirituality",
        "Sports",
        "SportsGame",
        "Spreadsheet",
        "StrategyGame",
        "TV",
        "Telephony",
        "TelephonyTools",
        "TerminalEmulator",
        "TextEditor",
        "TextTools",
        "Translation",
        "Tuner",
        "VectorGraphics",
        "VideoConference",
        "Viewer",
        "WebBrowser",
        "WebDevelopment",
        "WordProcessor",
        "XFCE",
    ]
)
FIELD_CODE = re.compile(r"(?<!\S)%[fFuU](?!\S)")
ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"
FAILURES = (OSError, ValueError, LookupError, http.client.HTTPException, zstd.ZstdError)
LARGEST = 100_000  # bytes of a desktop entry
WORKERS = 12
# A much shorter list means that something went wrong
MINIMUM = 1000


def load(name: str):
    path = str(ROOT / f"scripts/{name}.py")
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), path)
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(loader.name, loader)
    )
    loader.exec_module(module)
    return module


# ----------------------------------------------------------------------------
# Desktop entries
# ----------------------------------------------------------------------------


def command(line: str) -> str | None:
    """An Exec line without what belongs to one build: the program and its arguments."""
    # The variables are for the installed app, and a launcher starts the app by itself
    line = re.sub(r"^(\S*/)?env\s+(\w+=\S*\s+)*", "", line)
    # The arguments in there are for the shell
    if inner := re.match(r"(?:\S*/)?(?:ba)?sh -c [\"']?([\w.+/-]+)", line):
        line = inner[1]
    if quoted := re.match(r'"([^"]*)"(.*)', line):
        program, arguments = quoted[1], quoted[2].strip()
    else:
        program, _, arguments = line.partition(" ")
    program = program.rpartition("/")[2]
    if not re.fullmatch(r"[\w.+-]+", program):
        return None
    if "/nix/store/" in arguments:
        arguments = " ".join(FIELD_CODE.findall(arguments)[:1])
    # Only one of them is allowed
    if len(FIELD_CODE.findall(arguments)) > 1:
        first = FIELD_CODE.search(arguments).end()
        rest = FIELD_CODE.sub("", arguments[first:]).split()
        arguments = " ".join([arguments[:first], *rest])
    return f"{program} {arguments}".strip()


def categories(value: str) -> str:
    """Only what desktop-file-validate accepts. A launcher with others does not build."""
    names = [n for n in value.split(";") if n in CATEGORIES or n.startswith("X-")]
    return "".join(f"{name};" for name in names)


def parse(text: str) -> dict[str, dict[str, str]] | None:
    """The sections that a launcher uses, or None for an entry that no menu shows."""
    sections: dict[str, dict[str, str]] = {}
    section = None
    for line in text.splitlines():
        if line.startswith("["):
            section = sections.setdefault(line.strip()[1:-1], {})
        elif "=" in line and not line.startswith("#") and section is not None:
            key, _, value = line.partition("=")
            if value.strip() and value.isprintable():
                section.setdefault(key.strip(), value.strip())
    main = sections.get("Desktop Entry", {})
    if (
        main.get("Type", "Application") != "Application"
        or "Name" not in main
        or "true" in (main.get("NoDisplay"), main.get("Hidden"))
        or not (start := command(main.get("Exec", "")))
    ):
        return None
    entry = {"Desktop Entry": {k: main[k] for k in KEYS if k in main} | {"Exec": start}}
    entry["Desktop Entry"]["Name"] = VERSION.sub("", main["Name"]) or main["Name"]
    # Some entries end it like a list
    if window := main.get("StartupWMClass", "").rstrip(";"):
        entry["Desktop Entry"]["StartupWMClass"] = window
    else:
        entry["Desktop Entry"].pop("StartupWMClass", None)
    # An icon in the store belongs to one build as well
    if "/" in main.get("Icon", ""):
        del entry["Desktop Entry"]["Icon"]
    if kept := categories(main.get("Categories", "")):
        entry["Desktop Entry"]["Categories"] = kept
    else:
        entry["Desktop Entry"].pop("Categories", None)
    if main.get("Terminal") != "true":
        entry["Desktop Entry"].pop("Terminal", None)
    for action in filter(None, main.get("Actions", "").split(";")):
        found = sections.get(name := f"Desktop Action {action}", {})
        if "Name" in found and (start := command(found.get("Exec", ""))):
            entry[name] = {"Name": found["Name"], "Exec": start}
    if len(entry) == 1:
        entry["Desktop Entry"].pop("Actions", None)
    return entry


def words(entry: dict) -> list[str]:
    """The program of an entry and its arguments, without the places for files."""
    line = entry["Desktop Entry"]["Exec"]
    try:
        parts = shlex.split(line)
    except ValueError:
        parts = line.split()
    return [part for part in parts if not part.startswith("%")]


def sort_key(item: tuple[str, dict]) -> tuple:
    """The entry of the app itself comes first. Others start it for a special purpose."""
    file, entry = item
    return len(words(entry)), len(file), file


def without_variants(entries: list[dict]) -> list[dict]:
    """ZynAddSubFX has one entry for each sound system and none for the app itself. No
    script can know which of them is right, so leave all of them out."""
    programs = collections.defaultdict(list)
    for entry in entries:
        program, *arguments = words(entry)
        programs[program].append(arguments)
    unclear = {p for p, found in programs.items() if len(found) > 1 and all(found)}
    return [entry for entry in entries if words(entry)[0] not in unclear]


def visible(files: dict[str, str]) -> list[dict]:
    """The entries of one package, from the texts of its files."""
    found = [(file, entry) for file, text in files.items() if (entry := parse(text))]
    return without_variants([entry for _, entry in sorted(found, key=sort_key)])


# ----------------------------------------------------------------------------
# Names
# ----------------------------------------------------------------------------


def packages(listing: str) -> dict[str, dict]:
    """Attribute -> its store path, its pname and its files."""
    found: dict[str, dict] = {}
    for line in listing.splitlines():
        # Lines in parentheses are dependencies without an attribute of their own
        if match := LINE.fullmatch(line.strip()):
            pname = re.split(r"-(?=[^A-Za-z])", match["name"], maxsplit=1)[0]
            new = {"pname": pname, "files": set()}
            package = found.setdefault(match["attr"], new)
            package["files"].add((match["path"], match["file"]))
    return found


def by_name(
    found: dict[str, dict], entries: dict[str, list], taken: Collection[str] = ()
) -> dict[str, list]:
    """The entries under every name that a launcher may ask for, like in app_ids()."""
    chosen = {}
    others = collections.defaultdict(list)
    for attr, package in found.items():
        last = attr.rpartition(".")[2]
        entry = entries.get(attr, [])
        # With the whole name it is clear that kdePackages.ark is the archive manager
        if last == attr or last in taken:
            chosen[attr] = entry
        for name in {last, package["pname"], attr.removesuffix("-unwrapped")} - {attr}:
            if entry not in others[name]:
                others[name].append(entry)
    for name, candidates in others.items():
        if name not in chosen and name not in taken and len(candidates) == 1:
            chosen[name] = candidates[0]
    return {name: chosen[name] for name in sorted(chosen) if chosen[name]}


# ----------------------------------------------------------------------------
# The binary cache
# ----------------------------------------------------------------------------


class TooLarge(Exception):
    pass


class Cache:
    """One connection for each thread."""

    def __init__(self) -> None:
        self.local = threading.local()

    def get(self, path: str) -> http.client.HTTPResponse:
        for attempt in range(3):
            connection = getattr(self.local, "connection", None)
            if connection is None:
                connection = http.client.HTTPSConnection(CACHE, timeout=30)
                self.local.connection = connection
            try:
                connection.request("GET", f"/{path}")
                response = connection.getresponse()
            except (OSError, http.client.HTTPException):
                self.drop()
                if attempt == 2:
                    raise
                continue
            if response.status != 200:
                status = response.status
                self.drop()
                raise OSError(f"{path}: {status}")
            return response
        raise AssertionError

    def drop(self) -> None:
        if connection := getattr(self.local, "connection", None):
            connection.close()
        self.local.connection = None

    def read(
        self, path: str, files: set[str], limit: float, depth: int = 0
    ) -> dict[str, str]:
        """The texts of these files in a store path of at most `limit` bytes."""
        digest = path.removeprefix("/nix/store/")[:32]
        info = self.get(f"{digest}.narinfo").read().decode()
        info = dict(re.findall(r"^(\w+): (.*)$", info, re.MULTILINE))
        listing = self.get(f"{digest}.ls").read()
        # The header that should say so is not always there
        if listing.startswith(ZSTD_MAGIC):
            listing = zstd.decompress(listing)
        root = json.loads(listing)["root"]

        texts, places = {}, {}
        for file in files:
            node = root
            for part in file.split("/"):
                node = node.get("entries", {}).get(part, {})
            if node.get("type") == "regular" and node["size"] <= LARGEST:
                places[file] = node["narOffset"], node["size"]
                continue
            # A wrapper only has a link to the file in another package
            target = STORE_FILE.fullmatch(node.get("target", ""))
            if target and depth < 3:
                other = self.read(target[1], {target[2]}, limit, depth + 1)
                if target[2] in other:
                    texts[file] = other[target[2]]
        if places:
            if int(info["FileSize"]) > limit:
                raise TooLarge(path)
            if info["Compression"] != "zstd":
                raise ValueError(f"{path}: {info['Compression']}")
            texts |= self.cut(info["URL"], places)
        return texts

    def cut(self, url: str, places: dict[str, tuple[int, int]]) -> dict[str, str]:
        """Read an archive up to the end of the last file, and keep only the files."""
        end = max(offset + size for offset, size in places.values())
        found = {file: b"" for file in places}
        response = self.get(url)
        try:
            unpacker = zstd.ZstdDecompressor()
            position = 0
            while position < end:
                packed = response.read(65536)
                if not packed:
                    raise OSError(f"{url}: ends too early")
                while packed:
                    data = unpacker.decompress(packed)
                    packed = b""
                    if unpacker.eof:
                        packed = unpacker.unused_data
                        unpacker = zstd.ZstdDecompressor()
                    for file, (offset, size) in places.items():
                        first = max(offset - position, 0)
                        last = max(offset + size - position, 0)
                        found[file] += data[first:last]
                    position += len(data)
        finally:
            self.drop()  # The rest of the archive is still on its way
        return {file: text.decode(errors="replace") for file, text in found.items()}


def is_known(attr: str, apps: set[str]) -> bool:
    """Whether people are likely to look for it. game-unwrapped has the files of game."""
    return bool({attr, attr.removesuffix("-unwrapped")} & apps)


def read_all(
    found: dict[str, dict], cache: Cache, limit: float, apps: set[str]
) -> tuple[dict, set, dict]:
    """The entries by attribute, what was left out, and what failed.

    `limit` is the largest package in bytes, except for those in `apps`.
    """
    wanted = collections.defaultdict(set)
    limits = collections.defaultdict(float)
    for attr, package in found.items():
        for path, file in package["files"]:
            wanted[path].add(file)
            own = math.inf if is_known(attr, apps) else limit
            limits[path] = max(limits[path], own)
    texts, large, failed = {}, set(), {}
    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        jobs = {
            pool.submit(cache.read, path, files, limits[path]): path
            for path, files in sorted(wanted.items())
        }
        for number, job in enumerate(concurrent.futures.as_completed(jobs), 1):
            path = jobs[job]
            try:
                texts[path] = job.result()
            except TooLarge:
                large.add(path)
            # One package must not stop the others
            except FAILURES as error:
                failed[path] = repr(error)[:200]
            if number % 250 == 0:
                print(f"{number} of {len(jobs)} packages", file=sys.stderr)
    entries, skipped = {}, set()
    for attr, package in found.items():
        if any(path in large or path in failed for path, _ in package["files"]):
            skipped.add(attr)
            continue
        files = {file: texts[path].get(file, "") for path, file in package["files"]}
        entries[attr] = visible(files)
    return entries, skipped, failed


def main() -> None:
    parser = argparse.ArgumentParser(usage="%(prog)s [--max-mb N] [DIRECTORY]")
    parser.add_argument("--max-mb", type=float, default=20)
    parser.add_argument("directory", nargs="?")
    options = parser.parse_args()
    sys.argv[1:] = [options.directory] if options.directory else []

    app_ids = load("update-app-ids")
    found = packages(app_ids.listing(FILES))
    taken = app_ids.strangers({attr: p["pname"] for attr, p in found.items()})
    found = {attr: p for attr, p in found.items() if attr not in NOT_THE_APP}
    apps = set(json.loads(KNOWN_APPS.read_text(encoding="utf-8"))["apps"])
    entries, skipped, failed = read_all(found, Cache(), options.max_mb * 1e6, apps)
    for path, error in sorted(failed.items()):
        print(f"not read: {path}: {error}", file=sys.stderr)
    if len(failed) > len(found) / 50:
        raise SystemExit(f"{len(failed)} packages failed, {TARGET} is unchanged")

    read = {a: p for a, p in found.items() if a in entries}
    result = by_name(read, entries, taken)
    # What was not read this time stays as it was
    known = json.loads(TARGET.read_text(encoding="utf-8")) if TARGET.exists() else {}
    for name in by_name(found, {attr: [{}] for attr in skipped}, taken):
        if name in known:
            result.setdefault(name, known[name])
    if len(result) < MINIMUM:
        raise SystemExit(f"only {len(result)} names found, {TARGET} is unchanged")
    lines = [
        f"{json.dumps(name)}: {json.dumps(result[name], ensure_ascii=False)}"
        for name in sorted(result)
    ]
    TARGET.write_text("{\n" + ",\n".join(lines) + "\n}\n", encoding="utf-8")
    print(f"{len(result)} names in {TARGET.relative_to(ROOT)}")
    print(f"{len(skipped)} packages were too large or failed")


if __name__ == "__main__":
    main()
