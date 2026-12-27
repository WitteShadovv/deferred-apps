"""GC roots, locks and the other files that launchers keep."""

import fcntl
import os
import re
import stat
from dataclasses import dataclass

from common import (
    NAME_RE,
    STORE_PATH_RE,
    UPDATE_ROOT,
    CliError,
    data_home,
    state_home,
)

# A directory of a launcher while it downloads, see make_temp_roots in wrappers/common.sh
DOWNLOAD_ROOTS_RE = re.compile(r"\.download-.+-[A-Za-z0-9]{6}")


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
