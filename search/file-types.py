"""Which apps of the index open which files. Runs when the search is built.

file-types.py INDEX DESKTOP_ENTRIES MIME TEMPLATE OUTPUT

MIME is the directory of the MIME database. OUTPUT gets types.json, which has the apps of each file type for search.py, and
open-file.desktop, the entry that opens files without an app.

The entry must not take files from an installed app. Its directory is the last one, see
../lib/open-with.nix, but desktops look for the exact type of a file first, then for the
more general ones. So the entry only has types after which nothing else follows. A raw
photo of Nikon is also a TIFF image, and the entry only names TIFF. Then every app for one
of the two wins.

Archives do not count. A document can be a ZIP file, and that does not make an archive
manager the right app for it.
"""

import collections
import json
import os
import sys

# Nothing is known about such a file
UNKNOWN = ("application/octet-stream", "application/x-zerosize")
# Links and directories are not files. Text nearly always has an app.
NOT_FILES = ("x-scheme-handler/", "inode/", "x-content/")
# What many formats are packed in
CONTAINERS = {
    f"application/{name}"
    for name in (
        "gzip",
        "vnd.bzip3",
        "vnd.rar",
        "x-7z-compressed",
        "x-bzip1",
        "x-bzip2",
        "x-compress",
        "x-executable",
        "x-iff",
        "x-lrzip",
        "x-lz4",
        "x-lzip",
        "x-lzma",
        "x-lzop",
        "x-ole-storage",
        "x-riff",
        "x-rzip",
        "x-tar",
        "x-xz",
        "zip",
        "zstd",
    )
}


def parents_of(lines):
    parents = collections.defaultdict(list)
    for line in lines:
        child, parent = line.split()
        parents[child].append(parent)
    return parents


def ancestors(kind, parents):
    found, waiting = [], list(parents.get(kind, ()))
    while waiting:
        parent = waiting.pop(0)
        if parent not in found:
            found.append(parent)
            waiting += parents.get(parent, ())
    return found


def types_of(entries, program):
    """The file types in the entries that start this program."""
    entries = [entry["Desktop Entry"] for entry in entries]
    same = [
        entry
        for entry in entries
        if os.path.basename(entry["Exec"].split()[0]).lower() == program.lower()
    ]
    # The first one is the entry of the app itself, see update-desktop-entries.py
    found = [entry.get("MimeType", "").split(";") for entry in same or entries[:1]]
    return {kind for kinds in found for kind in kinds if kind}


def names_of(types, aliases):
    """The name in the database for every way to write a type."""
    names = {line.strip().lower(): line.strip() for line in types}
    for line in aliases:
        old, new = line.split()
        names.setdefault(old.lower(), names.get(new.lower(), new))
    return names


def apps_by_type(index, known, names):
    found = collections.defaultdict(list)
    for attribute, app in index.items():
        entries = known.get(attribute) or known.get(attribute.split(".")[-1]) or []
        # No file ever has a type that is not in the database
        kinds = types_of(entries, app["program"])
        for kind in {names.get(kind.lower()) for kind in kinds} - {None}:
            if kind not in UNKNOWN and not kind.startswith(NOT_FILES):
                found[kind].append(attribute)
    return {kind: sorted(found[kind]) for kind in sorted(found)}


def entry_types(kinds, parents):
    """The types for the desktop entry."""
    lookups = {k: [k, *ancestors(k, parents)] for k in {*parents, *kinds}}
    found, taken = set(), set()
    for kind, lookup in lookups.items():
        is_text = any(k.startswith("text/") for k in lookup)
        # The container itself is a format, too
        formats = [k for k in lookup if k == kind or k not in CONTAINERS]
        if kind in kinds and not is_text:
            found.update(formats)
        # A desktop would not get to those after them any more
        taken.update(lookup if is_text else formats[:-1])
    return sorted(found - taken - set(UNKNOWN))


def main(index, known, mime, template, output):
    with open(index, encoding="utf-8") as file:
        index = json.load(file)["apps"]
    with open(known, encoding="utf-8") as file:
        known = json.load(file)
    with open(os.path.join(mime, "subclasses"), encoding="utf-8") as file:
        parents = parents_of(file)
    with (
        open(os.path.join(mime, "types"), encoding="utf-8") as types,
        open(os.path.join(mime, "aliases"), encoding="utf-8") as aliases,
    ):
        names = names_of(types, aliases)
    with open(template, encoding="utf-8") as file:
        entry = file.read()
    kinds = apps_by_type(index, known, names)
    os.makedirs(output, exist_ok=True)
    with open(os.path.join(output, "types.json"), "w", encoding="utf-8") as file:
        json.dump(kinds, file, indent=0)
    text = "".join(f"{kind};" for kind in entry_types(kinds, parents))
    with open(os.path.join(output, "open-file.desktop"), "w", encoding="utf-8") as file:
        file.write(entry.replace("@types@", text))


if __name__ == "__main__":
    main(*sys.argv[1:])
