#!/usr/bin/env python3
"""Write lib/app-ids.json: the application IDs of the apps in nixpkgs.

update-app-ids.py [DIRECTORY]

Desktops find the entry that belongs to a window by this ID, for example
org.gnome.Calculator. It is the name of the desktop entry in the package, which
evaluation does not know. The names come from the file index that
https://github.com/nix-community/nix-index-database publishes every week. DIRECTORY
has such an index with the name `files`. Without it, the script downloads the newest
one (about 110 MB).
"""

from __future__ import annotations

import collections
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
TARGET = ROOT / "lib/app-ids.json"
INDEX = "https://github.com/nix-community/nix-index-database/releases/latest/download/index-x86_64-linux"
ENTRIES = r"/share/applications/[^/]+\.desktop$"
# attribute.output  size  type  /nix/store/<hash>-<name>/share/applications/<id>.desktop
LINE = re.compile(
    r"(?P<attr>[^\s()]+)\.[a-z0-9_]+ +[\d,]+ \w /nix/store/[a-z0-9]{32}-(?P<name>[^/]+)"
    r"/share/applications/(?P<entry>[^/]+)\.desktop"
)
# At least three parts, so not the name of a program
APP_ID = re.compile(r"[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z0-9_][A-Za-z0-9_-]*){2,}")
# A much shorter list means that something is wrong with the index
MINIMUM = 1000


def locate(directory: str, pattern: str = ENTRIES) -> str:
    command = ["nix-locate", "--db", directory, "--regex", pattern]
    shell = ["nix", "shell", "--inputs-from", str(ROOT), "nixpkgs#nix-index", "-c"]
    return subprocess.run(
        shell + command, check=True, stdout=subprocess.PIPE, text=True
    ).stdout


def plain(name: str) -> str:
    return re.sub(r"[^a-z0-9]", "", name.lower())


def choose(entries: set[str], names: set[str]) -> str | None:
    """The ID of the app itself, or None if that is not clear."""
    ids = {entry for entry in entries if APP_ID.fullmatch(entry)}
    if len(entries) == 1:
        return next(iter(ids), None)
    # Others are for settings, a second program or a URL scheme
    fitting = [i for i in ids if plain(i.rpartition(".")[2]) in map(plain, names)]
    return fitting[0] if len(fitting) == 1 else None


def app_ids(listing: str) -> dict[str, str]:
    entries = collections.defaultdict(set)
    pnames = {}
    for line in listing.splitlines():
        # Lines in parentheses are dependencies without an attribute of their own
        if found := LINE.fullmatch(line.strip()):
            attr = found["attr"]
            entries[attr].add(found["entry"])
            # As builtins.parseDrvName
            pnames[attr] = re.split(r"-(?=[^A-Za-z])", found["name"], maxsplit=1)[0]

    chosen = {}
    others = collections.defaultdict(set)
    for attr, found in entries.items():
        last = attr.rpartition(".")[2]
        app_id = choose(found, {last, pnames[attr]})
        if last == attr:
            chosen[attr] = app_id
        # The launcher of `kdePackages.kate` only knows the name `kate`. The app of
        # `lutris` is in `lutris-unwrapped`.
        for name in {last, pnames[attr], attr.removesuffix("-unwrapped")} - {attr}:
            others[name].add(app_id)
    for name, found in others.items():
        if name not in chosen and len(found) == 1:
            chosen[name] = found.pop()
    return {name: app_id for name, app_id in sorted(chosen.items()) if app_id}


def listing(pattern: str = ENTRIES) -> str:
    """The matching files of all packages."""
    if len(sys.argv) > 1:
        return locate(sys.argv[1], pattern)
    with tempfile.TemporaryDirectory() as directory:
        urllib.request.urlretrieve(INDEX, f"{directory}/files")
        return locate(directory, pattern)


def main() -> None:
    ids = app_ids(listing())
    if len(ids) < MINIMUM:
        raise SystemExit(f"only {len(ids)} IDs found, {TARGET} is unchanged")
    TARGET.write_text(json.dumps(ids, indent=0) + "\n", encoding="utf-8")
    print(f"{len(ids)} IDs in {TARGET.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
