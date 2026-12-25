#!/usr/bin/env python3
"""Changelog fragments (changelog.d/README.md).

changelog.py check               validate changelog.d/
changelog.py release <version>   move every fragment into the section of
                                 <version> in CHANGELOG.md, and delete it. A
                                 final version also takes over the sections
                                 of its candidates (<version>-*).
changelog.py released <version>  fail unless <version> has a section and no
                                 fragment is left
changelog.py notes <version>     print the section of <version>
"""

from __future__ import annotations

import datetime
import pathlib
import re
import sys

# In the order of the notes
TYPES = ["upgrading", "added", "changed", "deprecated", "removed", "fixed", "security"]
NAME = re.compile(rf"[a-z0-9]+(?:-[a-z0-9]+)*\.({'|'.join(TYPES)})\.md")
ROOT = pathlib.Path(__file__).resolve().parent.parent
FRAGMENTS = ROOT / "changelog.d"
CHANGELOG = ROOT / "CHANGELOG.md"


def fragments() -> list[pathlib.Path]:
    return sorted(p for p in FRAGMENTS.iterdir() if p.name != "README.md")


def check() -> None:
    errors = []
    for path in fragments():
        if not NAME.fullmatch(path.name):
            errors.append(f"{path.name}: not named <name>.<{'|'.join(TYPES)}>.md")
            continue
        lines = path.read_text(encoding="utf-8").splitlines()
        if not lines or not all(re.match(r"- \S|  \S", line) for line in lines):
            errors.append(
                f"{path.name}: must hold only list items (`- `), continued by two spaces"
            )
        elif not lines[0].startswith("- "):
            errors.append(f"{path.name}: does not start with a list item (`- `)")
    if errors:
        raise SystemExit("\n".join(f"changelog.d/{error}" for error in errors))


def split(version: str) -> tuple[str, str, str]:
    """CHANGELOG.md before, in and after the section of version."""
    text = CHANGELOG.read_text(encoding="utf-8")
    found = re.search(
        rf"^## {re.escape(version)} .*?(?=^## |\Z)", text, re.MULTILINE | re.DOTALL
    )
    if found:
        return text[: found.start()], found.group(), text[found.end() :]
    first = re.search(r"^## ", text, re.MULTILINE)
    at = first.start() if first else len(text)
    return text[:at], "", text[at:]


def candidates(version: str) -> list[str]:
    """The candidates of a final version in CHANGELOG.md, oldest first."""
    if "-" in version:
        return []
    text = CHANGELOG.read_text(encoding="utf-8")
    return re.findall(rf"^## ({re.escape(version)}-\S+) ", text, re.MULTILINE)[::-1]


def release(version: str) -> None:
    check()
    before, section, after = split(version)
    today = datetime.datetime.now(datetime.UTC).date()
    heading = f"## {version} - {today}"

    # The section exists already when a release is prepared a second time.
    sections = [split(candidate)[1] for candidate in candidates(version)] + [section]
    # Somebody may have edited it by hand, so keep everything that is in it.
    introductions: list[str] = []
    items: dict[str, str] = {}
    for old in filter(None, sections):
        text, *groups = re.split(r"^### ", old.partition("\n")[2], flags=re.MULTILINE)
        if text.strip():
            introductions.append(text.strip("\n") + "\n")
        for group in groups:
            title, _, body = group.partition("\n")
            kind = title.lower() if title.lower() in TYPES else title
            items[kind] = items.get(kind, "") + body.strip("\n") + "\n"
    paths = fragments()
    for path in paths:
        kind = path.name.split(".")[1]
        body = path.read_text(encoding="utf-8").strip("\n") + "\n"
        items[kind] = items.get(kind, "") + body
    if not items:
        raise SystemExit(f"changelog.d/ has no fragments for {version}")

    parts = [
        f"### {kind.capitalize()}\n\n{items.pop(kind)}"
        for kind in TYPES
        if kind in items
    ]
    parts += [f"### {title}\n\n{body}" for title, body in items.items()]
    new = "\n".join([heading + "\n", *introductions, *parts])
    CHANGELOG.write_text(
        before + new + ("\n" if after else "") + after, encoding="utf-8"
    )
    for candidate in candidates(version):
        before, _, after = split(candidate)
        CHANGELOG.write_text(before + after, encoding="utf-8")
    for path in paths:
        path.unlink()


def notes(version: str) -> str:
    section = split(version)[1]
    if not section:
        raise SystemExit(f"CHANGELOG.md has no section for {version}")
    return section.partition("\n")[2].strip("\n") + "\n"


def released(version: str) -> None:
    notes(version)
    left = [path.name for path in fragments()]
    if left:
        raise SystemExit(
            f"Not in the notes of {version}: changelog.d/{', '.join(left)}"
        )


def main(args: list[str]) -> None:
    match args:
        case ["check"]:
            check()
        case ["release", version]:
            release(version)
        case ["released", version]:
            released(version)
        case ["notes", version]:
            sys.stdout.write(notes(version))
        case _:
            raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
