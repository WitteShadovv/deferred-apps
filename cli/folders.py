"""Folders that download themselves, see modules/deferred-paths.nix."""

import json
import os
import re
from dataclasses import dataclass

from common import (
    MANIFEST_SCHEMA,
    STORE_PATH_RE,
    CliError,
    read_small_file,
)

FOLDERS_FILE = "/run/current-system/etc/deferred-apps/paths.json"
FOLDERS_MOUNTED_DIR = "/run/deferred-apps-paths"
FOLDERS_ROOT_DIR = "/var/lib/deferred-apps-paths"

# Always use these with fullmatch, like those in common.py
FOLDER_NAME_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]{0,99}")
FOLDER_PARENT_RE = re.compile(r"(/[A-Za-z0-9_][A-Za-z0-9._-]*)+")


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
