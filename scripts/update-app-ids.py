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
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.request
from collections.abc import Collection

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
# $NAMES is a file with names -> attributes. Returns the names of packages that are none
# of these attributes.
STRANGERS = """
  let
    pkgs = import (builtins.getFlake (builtins.getEnv "FLAKE")).inputs.nixpkgs {
      system = "x86_64-linux";
      config = {
        allowAliases = true;
        allowBroken = true;
        allowUnfree = true;
        allowInsecurePredicate = _: true;
      };
    };
    inherit (pkgs) lib;
    try = value: (builtins.tryEval value).value;
    about =
      attr:
      let
        package = try (lib.attrByPath (lib.splitString "." attr) null pkgs);
        homepage = try (toString (package.meta.homepage or ""));
      in
      lib.optionals (lib.isDerivation package) (
        lib.filter (value: value != false && value != "") [
          (try (builtins.unsafeDiscardStringContext package.drvPath))
          (if homepage == false then "" else lib.toLower (lib.removeSuffix "/" homepage))
        ]
      );
    isStranger =
      name: attrs:
      let
        own = about name;
      in
      own != [ ] && lib.intersectLists own (lib.concatMap about attrs) == [ ];
  in
  lib.attrNames (lib.filterAttrs isStranger (lib.importJSON (builtins.getEnv "NAMES")))
"""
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


def strangers(pnames: dict[str, str]) -> set[str]:
    """Names that another app has in nixpkgs. `rage` encrypts files, and
    `enlightenment.rage` plays videos. These names must not get the data of the second."""
    names = collections.defaultdict(list)
    for attr, pname in pnames.items():
        last = attr.rpartition(".")[2]
        for name in {last, pname, attr.removesuffix("-unwrapped")} - pnames.keys():
            names[name].append(attr)
    with tempfile.NamedTemporaryFile("w", suffix=".json") as file:
        json.dump(names, file)
        file.flush()
        command = ["nix", "eval", "--impure", "--json", "--expr", STRANGERS]
        found = subprocess.run(
            command,
            env=os.environ | {"FLAKE": str(ROOT), "NAMES": file.name},
            check=True,
            stdout=subprocess.PIPE,
            text=True,
        )
    return set(json.loads(found.stdout))


def attributes(listing: str) -> dict[str, str]:
    """Attribute -> pname."""
    lines = (LINE.fullmatch(line.strip()) for line in listing.splitlines())
    # As builtins.parseDrvName
    return {
        found["attr"]: re.split(r"-(?=[^A-Za-z])", found["name"], maxsplit=1)[0]
        for found in lines
        if found
    }


def app_ids(listing: str, taken: Collection[str] = ()) -> dict[str, str]:
    """The IDs by name, without the names in `taken`, see strangers()."""
    entries = collections.defaultdict(set)
    pnames = attributes(listing)
    for line in listing.splitlines():
        # Lines in parentheses are dependencies without an attribute of their own
        if found := LINE.fullmatch(line.strip()):
            entries[found["attr"]].add(found["entry"])

    chosen = {}
    others = collections.defaultdict(set)
    for attr, found in entries.items():
        last = attr.rpartition(".")[2]
        app_id = choose(found, {last, pnames[attr]})
        # With the whole name it is clear that kdePackages.ark is the archive manager
        if last == attr or last in taken:
            chosen[attr] = app_id
        # The launcher of `kdePackages.kate` only knows the name `kate`. The app of
        # `lutris` is in `lutris-unwrapped`.
        for name in {last, pnames[attr], attr.removesuffix("-unwrapped")} - {attr}:
            others[name].add(app_id)
    for name, found in others.items():
        if name not in chosen and name not in taken and len(found) == 1:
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
    found = listing()
    ids = app_ids(found, strangers(attributes(found)))
    if len(ids) < MINIMUM:
        raise SystemExit(f"only {len(ids)} IDs found, {TARGET} is unchanged")
    TARGET.write_text(json.dumps(ids, indent=0) + "\n", encoding="utf-8")
    print(f"{len(ids)} IDs in {TARGET.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
