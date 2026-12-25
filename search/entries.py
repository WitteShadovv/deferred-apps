"""Commands in desktop entries, and how to start them with files.

A desktop entry says how its app takes files: `vlc --started-from-file %U`. The words
of a command stay a list from here to the start of the app, so a file name can never
become more than one argument.
"""

import os
import re
import shlex
from urllib.parse import quote

FILE_CODE = re.compile(r"%([fFuU])")
CODE = re.compile(r"%(.)", re.DOTALL)


def read(directory):
    """Name, keys and command of each entry. Those that cannot be read are left out."""
    try:
        names = sorted(n for n in os.listdir(directory) if n.endswith(".desktop"))
    except OSError:
        return
    for name in names:
        keys, group = {}, None
        try:
            with open(os.path.join(directory, name), encoding="utf-8") as file:
                for line in file:
                    if line.startswith("["):
                        group = line.strip()
                    elif group == "[Desktop Entry]" and "=" in line:
                        key, value = line.split("=", 1)
                        keys.setdefault(key.strip(), value.strip())
            words = shlex.split(keys.get("Exec", ""))
        except (OSError, ValueError):
            continue
        if words:
            title = keys.get("Name", "").replace("%", "%%")
            yield name, keys, [word.replace("%c", title) for word in words]


def takes_files(words):
    return any(map(FILE_CODE.search, words))


def best(entries):
    """The command for files among [(name, keys, words)], or None."""
    entries = [entry for entry in entries if takes_files(entry[2])]

    def rank(entry):
        name, keys, words = entry
        kinds = [kind for kind in keys.get("MimeType", "").split(";") if kind]
        return (
            # An entry for links opens no files
            all(kind.startswith("x-scheme-handler/") for kind in kinds),
            keys.get("NoDisplay") == "true",
            # "office %U" before "office --writer %U"
            len(words),
            name,
        )

    return min(entries, key=rank)[2] if entries else None


def with_files(words, files):
    """The commands that open these files. More than one if the app takes one file."""
    code = next((m[1] for m in map(FILE_CODE.search, words) if m), None)
    if code is None:
        words, code = [*words, "%F"], "F"
    if code in "uU":
        files = ["file://" + quote(os.fsencode(file)) for file in files]
    return [
        expand(words, group)
        for group in ([files] if code in "FU" else [[file] for file in files])
    ]


def expand(words, files):
    command = []
    for word in words:
        if FILE_CODE.fullmatch(word):
            command += files
            continue

        def value(match):
            if match[1] == "%":
                return "%"
            # %i and %k are for the icon and the entry, which apps can do without
            return files[0] if match[1] in "fFuU" else ""

        text = CODE.sub(value, word)
        if text or not word:
            command.append(text)
    return command
