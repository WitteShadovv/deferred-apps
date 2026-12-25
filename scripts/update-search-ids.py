#!/usr/bin/env python3
"""Write "app_id" and "installs" in search/index.json: which app on Flathub an app of the
search is, and how often people installed it there in the last month.

update-search-ids.py [DIRECTORY]

flatnix gives an app from the search the permissions of this app on Flathub. Without an
ID the app has no network, no sound and no files.

An ID must be right, because it decides about permissions. So several facts about the
package have to point to the same app, see `signals` and `choose`. The files of the
packages come from the same index as in update-app-ids.py, and DIRECTORY means the same.
The list of apps on Flathub and the rules to compare them come from the flatnix in
tests/flatnix/flake.lock. Look at the changes before you commit them.

The installs only decide the order of the apps for a file.
"""

from __future__ import annotations

import collections
import importlib.machinery
import importlib.util
import json
import pathlib
import re
import subprocess
import sys
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
INDEX = ROOT / "search/index.json"
FILES = r"/(bin/[^/]+|share/applications/[^/]+\.desktop|share/(metainfo|appdata)/[^/]+\.xml)$"
# attribute.output  size  type  /nix/store/<hash>-<name>/<directory>/<file>
LINE = re.compile(
    r"\(?(?P<attr>[^\s()]+)\.[a-z0-9_]+\)? +[\d,]+ \w /nix/store/[a-z0-9]{32}-(?P<name>[^/]+)/"
    r"(?P<directory>bin|share/applications|share/metainfo|share/appdata)/(?P<file>.+)"
)
FACTS = """
let
  index = lib.importJSON (/. + "ROOT/search/index.json");
  # The revision that the index was made for
  nixpkgs = (builtins.fromJSON (builtins.readFile (/. + "ROOT/search/index.json"))).nixpkgs;
  pkgs = import (builtins.getFlake "github:NixOS/nixpkgs/${nixpkgs}") {
    system = "x86_64-linux";
    config.allowUnfree = true;
    overlays = [ ];
  };
  inherit (pkgs) lib;
  first = value: if builtins.isList value && value != [ ] then builtins.head value else value;
  facts = attribute: _:
    let package = lib.attrByPath (lib.splitString "." attribute) null pkgs; in {
      pname = lib.getName package;
      version = lib.getVersion package;
      program = package.meta.mainProgram or null;
      homepage = first (package.meta.homepage or null);
    };
in {
  flatnix = (builtins.getFlake "git+file://ROOT?dir=tests/flatnix").inputs.flatnix.outPath;
  packages = lib.mapAttrs facts index.apps;
}
"""


def load(name: str, path: pathlib.Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    module = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(name, loader)
    )
    loader.exec_module(module)
    return module


def plain(text: str | None) -> str:
    return re.sub(r"[^a-z0-9]", "", (text or "").lower())


def bare(name: str | None) -> str:
    """session-desktop and Session Desktop are both Session."""
    return re.sub(r"[-_ ]desktop$", "", name or "", flags=re.IGNORECASE)


def files_by_package(listing: str) -> dict[str, dict[str, set[str]]]:
    """The files of a package, by its attribute and by its name with the version."""
    found = collections.defaultdict(lambda: collections.defaultdict(set))
    for line in listing.splitlines():
        if match := LINE.fullmatch(line.strip()):
            for key in (match["attr"], "/" + match["name"]):
                found[key][match["directory"]].add(match["file"])
    return found


def describe(entry: dict, package: dict, files: dict[str, set[str]]) -> dict:
    """What is known about an app of the index, in the terms of flatnix."""
    programs = [f for f in sorted(files.get("bin", ())) if not f.startswith(".")]
    metainfo = files.get("share/metainfo", set()) | files.get("share/appdata", set())
    return {
        **package,
        "name": entry["name"],
        "programs": list(filter(None, [package["program"], *programs])),
        "desktop_ids": sorted(files.get("share/applications", ())),
        # Named like the ID inside
        "metainfo": sorted(re.sub(r"(\.\w+)?\.xml$", "", f) for f in metainfo),
    }


def alias(rules, database, app: dict) -> str | None:
    """What the table of flatnix says, which people have checked."""
    keys = rules.alias_keys(
        app["pname"], app["version"], app["desktop_ids"], app["programs"]
    )
    for table, key in keys:
        if found := database.aliases.get(table, {}).get(key):
            return found
    return None


def candidates(database, app: dict) -> set[str]:
    names = [app["pname"], *app["programs"], *app["desktop_ids"], *app["metainfo"]]
    found = set(database.heuristic(names, app["homepage"]))
    title = plain(bare(app["name"]))
    for app_id, known in database.index["apps"].items():
        if database.has(app_id) and plain(bare(known.get("name"))) == title:
            found.add(app_id)
    # Many old apps with a similar name are not updated on Flathub any more
    old = {i for i in found if database.entry(i).get("eol")}
    old |= {i for i in found if database.entry(i).get("eolRebase")}
    return (found - old) | own_ids(database, app)


def own_ids(database, app: dict) -> set[str]:
    """The apps on Flathub that have the IDs in the files of the package."""
    found = {database.lookup(i, "desktop") for i in app["desktop_ids"]}
    found |= {database.lookup(i, "metainfo") for i in app["metainfo"]}
    return found - {None}


def signals(database, app_id: str, app: dict) -> set[str]:
    """Which facts about the package point to this app on Flathub."""
    known = database.index["apps"].get(app_id, {})
    *owner, last = app_id.split(".")[1:]
    found = set()
    if app_id in own_ids(database, app):
        found.add("id")
    if database.names_match(app_id, [*app["programs"], *map(bare, app["programs"])]):
        found.add("program")
    # com.mattermost.Desktop is mattermost-desktop
    if database.names_match(app_id, [app["pname"], bare(app["pname"])]) or plain(
        app["pname"]
    ) == plain("".join(owner) + last):
        found.add("pname")
    # github.com/VSCodium/vscodium belongs to com.vscodium
    places = {plain(part) for part in re.split(r"[/.]", app["homepage"] or "")}
    if database.homepage_matches(app_id, app["homepage"]) or places & set(
        map(plain, owner)
    ):
        found.add("homepage")
    if plain(bare(known.get("name"))) == plain(bare(app["name"])):
        found.add("title")
    return found


def choose(found: dict[str, set[str]], known: str | None) -> str | None:
    """The app that enough facts point to. `known` is the one in the table of flatnix."""
    if known in found:
        return known if found[known] else None
    enough = {i: len(facts) for i, facts in found.items() if len(facts) >= 3}
    best = [i for i, count in enough.items() if count == max(enough.values())]
    return best[0] if len(best) == 1 else None


def installs(app_id: str | None, before: int) -> int:
    """Two digits are enough. More would change the index every time."""
    if app_id is None:
        return 0
    url = f"https://flathub.org/api/v2/stats/{app_id}"
    try:
        with urllib.request.urlopen(url, timeout=30) as answer:
            count = json.load(answer).get("installs_last_month") or 0
    except (OSError, ValueError) as error:
        print(f"no installs: {app_id}: {error}")
        return before
    return int(float(f"{count:.1e}"))


def write(index: dict) -> str:
    """The index as it is in the repository: lists stay on one line."""
    apps = []
    for attribute, entry in index["apps"].items():
        lines = [
            f"      {json.dumps(key)}: {json.dumps(value, ensure_ascii=False)}"
            for key, value in entry.items()
        ]
        apps.append(
            f"    {json.dumps(attribute)}: {{\n" + ",\n".join(lines) + "\n    }"
        )
    lines = [
        f"  {json.dumps(key)}: {json.dumps(value)}"
        for key, value in index.items()
        if key != "apps"
    ]
    lines.append('  "apps": {\n' + ",\n".join(apps) + "\n  }")
    return "{\n" + ",\n".join(lines) + "\n}\n"


def main() -> None:
    index = json.loads(INDEX.read_text(encoding="utf-8"))
    files = files_by_package(
        load("update_app_ids", ROOT / "scripts/update-app-ids.py").listing(FILES)
    )
    command = ["nix", "eval", "--impure", "--json", "--expr"]
    facts = json.loads(
        subprocess.run(
            [*command, FACTS.replace("ROOT", str(ROOT))],
            check=True,
            stdout=subprocess.PIPE,
        ).stdout
    )

    flatnix = pathlib.Path(facts["flatnix"])
    sys.path.insert(0, str(flatnix / "lib/mkprofile"))
    from flatnix_mkprofile import appid as rules

    database = rules.Database(
        permissions=flatnix / "db/flathub-permissions.json",
        desktop_index=flatnix / "db/desktop-id-index.json",
        aliases=flatnix / "lib/data/aliases.json",
    )
    for attribute, entry in index["apps"].items():
        package = facts["packages"][attribute]
        name = f"/{package['pname']}-{package['version']}"
        app = describe(entry, package, files.get(attribute) or files.get(name) or {})
        known = alias(rules, database, app)
        found = {
            i: signals(database, i, app)
            for i in candidates(database, app) | {known}
            if i and database.has(i)
        }
        entry["app_id"] = choose(found, known)
        if entry["app_id"] is None:
            print(f"no ID: {attribute}", {i: sorted(s) for i, s in found.items() if s})
        entry["installs"] = installs(entry["app_id"], entry.get("installs", 0))
    INDEX.write_text(write(index), encoding="utf-8")
    count = sum(entry["app_id"] is not None for entry in index["apps"].values())
    print(f"{count} of {len(index['apps'])} apps have an ID")


if __name__ == "__main__":
    main()
