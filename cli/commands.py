"""The commands status, size, fetch, stop, sandbox and clean."""

import contextlib
import fcntl
import os
import re
import select
import signal
import stat
import sys
import time

from common import (
    EXIT_FAILED,
    EXIT_NO_NIX,
    EXIT_NO_SUCH_APP,
    EXIT_OK,
    EXIT_USAGE,
    NAME_RE,
    UPDATE_ROOT,
    CliError,
    confirm,
    human_size,
    load_manifests,
    print_json,
    print_table,
    report_problems,
    say,
    select_apps,
    warn,
)
from folders import folder_entries, load_folders
from nix import Nix
from state import (
    gc_root_dir,
    is_locked,
    is_protected,
    lock_dir,
    open_gc_root_dir,
    protected_until,
    root_belongs_to,
    root_owner,
    roots_of,
    scan_roots,
    stale_roots,
    state_dir,
    versions_that_ran,
    waiting_update,
)


def describe_update(update):
    used = update["usedVersion"] or "older version"
    wanted = f"update to {update['version']}" if update["version"] else "update"
    if update["usedVersion"] == update["version"]:
        wanted = "update"
    if update["state"] == "downloading":
        return f"{used} in use, {wanted} is downloading"
    days = max(0, int(time.time() - update["missingSince"])) // (24 * 3600)
    text = f"{used} in use, {wanted} missing"
    if days:
        text += f" for {days} day{'s' if days > 1 else ''}"
    if update["failure"]:
        text += ", the last download failed"
    return text


def describe_app(entry):
    state = entry["state"].replace("-", " ")
    if entry["update"]:
        state = describe_update(entry["update"])
    if entry["protected"]:
        state += ", protected"
        if entry["protectedUntil"] is not None:
            days = int(entry["protectedUntil"] - time.time()) // (24 * 3600)
            state += (
                f" for {days} more day{'s' if days > 1 else ''}"
                if days > 0
                else " for less than a day"
            )
    if entry["compressedCopy"]:
        state += f", compressed copy {entry['compressedCopy']}"
    return state


def describe_folder(entry):
    if entry["download"] == "downloading":
        return "downloading"
    if entry["update"]:
        failed = ", the last download failed" if entry["download"] == "failed" else ""
        return f"update {entry['update']}{failed}"
    state = entry["state"].replace("-", " ")
    if entry["download"] == "failed":
        state += ", the last download failed"
    if entry["protected"]:
        state += ", protected"
    return state


def cmd_status(args):
    manifests = load_manifests()
    apps = select_apps(manifests, args.names)
    nix = Nix()
    folders = [] if args.names else folder_entries(nix, load_folders(manifests))
    roots, _ = scan_roots()
    evaluations = {app.name: nix.evaluate(app, args.online) for app in apps}
    invalid = nix.invalid([p for e in evaluations.values() for p in e.paths or []])

    entries = []
    closures = {}
    for app in apps:
        evaluation = evaluations[app.name]
        if evaluation.paths is None:
            state = "unknown"
        elif invalid.intersection(evaluation.paths):
            state = "not-downloaded"
        else:
            state = "downloaded"
            closures[app.name] = nix.closure(evaluation.paths)
        app_roots = roots_of(app, roots, manifests.apps)
        protected = state == "downloaded" and is_protected(
            app, evaluation.paths, app_roots, nix
        )
        entries.append(
            {
                "name": app.name,
                "displayName": app.display_name,
                "mode": app.mode,
                "state": state,
                "update": waiting_update(app, nix)
                if state == "not-downloaded"
                else None,
                "protected": protected,
                "protectedUntil": protected_until(app, evaluation.paths, app_roots, nix)
                if protected
                else None,
                "gcRoot": app.gc_root,
                "compressedCopy": app.copy_state,
                "diskSize": None,
                "storePaths": evaluation.paths or [],
                "installable": app.installable if app.mode == "pname" else None,
                "exe": app.exe,
                "desktopId": app.desktop_id,
                "cliOnly": app.cli_only,
                "manifest": app.manifest,
                "reason": evaluation.reason,
            }
        )
    folder_closures = {
        folder["name"]: nix.closure([folder["storePath"]])
        for folder in folders
        if folder["state"] == "downloaded"
    }
    sizes = nix.sizes(set().union(*closures.values(), *folder_closures.values()))
    for items, found in ((entries, closures), (folders, folder_closures)):
        for entry in items:
            if entry["name"] in found:
                entry["diskSize"] = sum(sizes[p] for p in found[entry["name"]])
    total = sum(sizes.values())

    if args.json:
        print_json(
            {
                "apps": entries,
                "folders": folders,
                "totalDiskSize": total,
                "problems": manifests.problems,
            }
        )
        return EXIT_OK
    if entries:
        # Few of many apps are downloaded. The JSON output keeps the order of names.
        entries.sort(key=lambda entry: entry["state"] != "downloaded")
        print_table(
            ["NAME", "STATE", "ON DISK"],
            [[e["name"], describe_app(e), human_size(e["diskSize"])] for e in entries],
        )
    if folders:
        if entries:
            say()
        print_table(
            ["FOLDER", "STATE", "ON DISK"],
            [
                [e["path"], describe_folder(e), human_size(e["diskSize"])]
                for e in folders
            ],
        )
    if closures or folder_closures:
        say()
        if len(entries) > 1:
            say(f"{len(closures)} of {len(entries)} apps are downloaded.")
        say(
            f"Together {human_size(total)}. Sizes include dependencies, which can be shared."
        )
    if entries:
        for entry in entries:
            if entry["reason"]:
                warn(f"{entry['name']}: {entry['reason']}")
        if any(entry["reason"] for entry in entries) and not args.online:
            warn("Nix may need the network to look up these apps, try: --online")
    report_problems(manifests, need_apps=not folders)
    return EXIT_OK


def cmd_size(args):
    manifests = load_manifests()
    apps = select_apps(manifests, args.names)
    nix = Nix()
    evaluations = {app.name: nix.evaluate(app, online=True) for app in apps}
    invalid = nix.invalid([p for e in evaluations.values() for p in e.paths or []])

    entries = []
    all_targets = []
    for app in apps:
        evaluation = evaluations[app.name]
        paths, reason = evaluation.paths, evaluation.reason
        download = unpacked = None
        if paths is None:
            state = "unknown"
        elif not invalid.intersection(paths):
            state, download, unpacked = "downloaded", 0, 0
        else:
            targets = paths
            download, unpacked, builds, reason = nix.dry_run(targets)
            drv_paths = evaluation.drv_paths
            if reason and drv_paths and all(map(os.path.isfile, drv_paths)):
                # Not in a cache, but it can be built like the launcher does
                targets = drv_paths
                download, unpacked, builds, reason = nix.dry_run(targets)
            state = "unavailable" if reason else "build" if builds else "download"
            if not reason:
                all_targets += targets
        entries.append(
            {
                "name": app.name,
                "state": state,
                "downloadSize": download,
                "unpackedSize": unpacked,
                "reason": reason,
            }
        )

    # Not the sum: apps share dependencies
    total_download, total_unpacked = 0, 0
    if all_targets:
        total_download, total_unpacked, _, _ = nix.dry_run(all_targets)

    failed = any(entry["state"] in ("unknown", "unavailable") for entry in entries)
    if args.json:
        print_json(
            {
                "apps": entries,
                "totalDownloadSize": total_download,
                "totalUnpackedSize": total_unpacked,
                "problems": manifests.problems,
            }
        )
        return EXIT_FAILED if failed else EXIT_OK
    labels = {
        "downloaded": "downloaded",
        "download": "in a cache",
        "build": "must be built",
        "unavailable": "unavailable",
        "unknown": "unknown",
    }
    if entries:
        print_table(
            ["NAME", "SOURCE", "DOWNLOAD", "UNPACKED"],
            [
                [
                    entry["name"],
                    labels[entry["state"]],
                    human_size(entry["downloadSize"]),
                    human_size(entry["unpackedSize"]),
                ]
                for entry in entries
            ],
        )
        if len(entries) > 1:
            say()
            say(
                f"Together {human_size(total_download)} to download, "
                f"{human_size(total_unpacked)} unpacked. Apps can share dependencies."
            )
        kept = [
            app.name
            for app, entry in zip(apps, entries)
            if app.copy_state == "ready" and entry["state"] != "downloaded"
        ]
        if kept:
            say(f"A compressed copy is on this computer already: {', '.join(kept)}")
        if any(entry["state"] == "build" for entry in entries):
            say("A build can download more, such as an installer of the vendor.")
        for entry in entries:
            if entry["reason"]:
                warn(f"{entry['name']}: {entry['reason']}")
    report_problems(manifests)
    return EXIT_FAILED if failed else EXIT_OK


def misses_update(nix, app, manifests):
    """Is another version of the app on this computer, but not the installed one?
    Known from its GC roots and, with updates in the background, from its launcher."""
    roots = roots_of(app, scan_roots()[0], manifests.apps)
    if app.keep_for_hours and not roots:
        # The timer has removed the root, and a new one would start the time again
        return False
    versions = {root.target for root in roots} | set(versions_that_ran(app))
    if not versions or nix.invalid(versions) == versions:
        return False
    evaluation = nix.evaluate(app, online=True)
    if evaluation.paths is None:
        raise CliError(evaluation.reason)
    if nix.invalid(evaluation.paths):
        return True
    # The update is there, but a garbage collection would remove it
    return app.gc_root and not is_protected(app, evaluation.paths, roots, nix)


def fetch_app(nix, app, manifests, counts_as_start=True):
    """Download one app like its launcher does. Raises CliError."""
    evaluation = nix.evaluate(app, online=True)
    if evaluation.paths is None:
        raise CliError(evaluation.reason)
    paths = evaluation.paths
    present = not nix.invalid(paths)

    if present:
        say(f"{app.name}: already downloaded")
    else:
        if app.copy_state == "ready":
            say(f"{app.name}: unpacking the copy on this computer")
            sys.stdout.flush()
            source = os.path.dirname(os.path.dirname(app.compressed_copy))
            nix.run(
                "nix-store",
                *["-r", *paths, "--option", "substituters", f"file://{source}"],
                show_errors=True,
            )
            present = not nix.invalid(paths)
            if not present:
                # A FIFO that lets the service look for damage
                with contextlib.suppress(OSError):
                    request = os.open(f"{source}-check", os.O_WRONLY | os.O_NONBLOCK)
                    try:
                        if stat.S_ISFIFO(os.fstat(request).st_mode):
                            os.write(request, b"\n")
                    finally:
                        os.close(request)
        if not present:
            say(f"{app.name}: downloading")
            sys.stdout.flush()
        if app.mode == "package":
            # Does nothing if the copy was unpacked
            result = nix.run("nix-store", "-r", *paths, show_errors=True)
            if result.returncode != 0 and app.drv_path and os.path.isfile(app.drv_path):
                result = nix.run(
                    "nix-store", "--realise", app.drv_path, show_errors=True
                )
        else:
            impure = ["--impure"] if evaluation.impure else []
            result = nix.run(
                "nix",
                *["build", "--no-link", *impure, app.installable],
                env={"NIXPKGS_ALLOW_UNFREE": "1"} if impure else None,
                show_errors=True,
            )
        if result.returncode != 0 or nix.invalid(paths):
            raise CliError("could not be downloaded")

    if app.gc_root:
        roots = roots_of(app, scan_roots()[0], manifests.apps)
        last_start = max((root.date for root in roots), default=None)
        if not is_protected(app, paths, roots, nix):
            try:
                os.makedirs(gc_root_dir(), exist_ok=True)
            except OSError as error:
                raise CliError(
                    f"cannot create {gc_root_dir()}: {error.strerror}"
                ) from None
            root = os.path.join(gc_root_dir(), app.name)
            result = nix.run(
                "nix-store",
                "--add-root",
                root,
                "--indirect",
                "-r",
                *paths,
                show_errors=True,
            )
            if result.returncode != 0:
                raise CliError("downloaded, but the GC root could not be created")
        if app.keep_for_hours:
            # Counts like a start, or the timer could remove the app during a trip. An
            # update does not, or an app that nobody uses would stay forever.
            if counts_as_start:
                times = None
            elif last_start is None:
                return
            else:
                times = (last_start, last_start)
            for root in roots_of(app, scan_roots()[0], manifests.apps):
                try:
                    os.utime(
                        os.path.join(gc_root_dir(), root.name),
                        times,
                        follow_symlinks=False,
                    )
                except OSError as error:
                    warn(f"{root.name}: {error.strerror}")


def cmd_fetch(args):
    if args.updates and args.all:
        raise CliError("use either --updates or --all", EXIT_USAGE)
    if bool(args.names) == args.all and not args.updates:
        raise CliError("give the names of apps, --all or --updates", EXIT_USAGE)
    manifests = load_manifests()
    selected = select_apps(manifests, args.names)
    nix = Nix()
    apps = []
    failed = []
    for app in selected:
        try:
            if args.updates and not misses_update(nix, app, manifests):
                continue
            apps.append(app)
            fetch_app(nix, app, manifests, counts_as_start=not args.updates)
        except CliError as error:
            if error.code == EXIT_NO_NIX:
                raise
            warn(f"{app.name}: {error}")
            failed.append(app.name)
    if args.updates and not apps and not failed:
        say("No app that you use misses an update.")
    unprotected = [
        app.name for app in apps if not app.gc_root and app.name not in failed
    ]
    if unprotected:
        warn(
            f"the next garbage collection can remove {', '.join(unprotected)}. "
            "Set keepFor or gcRoot to keep apps."
        )
    report_problems(manifests)
    if failed:
        warn(f"failed: {', '.join(failed)}")
    return EXIT_FAILED if failed else EXIT_OK


DOWNLOAD_RE = re.compile(r"([1-9][0-9]{0,9} [0-9]{1,20}) (open|ask|update|other)")
STOP_TIMEOUT = 20  # seconds


def process_start(pid):
    """The start time of a process of this user, or None."""
    try:
        if os.stat(f"/proc/{pid}").st_uid != os.geteuid():
            return None
        with open(f"/proc/{pid}/stat", errors="replace") as file:
            # The name of the program can contain anything
            return file.read().rpartition(") ")[2].split()[19]
    except (OSError, IndexError):
        return None


def lock_within(file, seconds):
    end = time.monotonic() + seconds
    while True:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            if time.monotonic() > end:
                return False
            time.sleep(0.05)
        else:
            return True


def signal_download(name):
    """Tell the launcher that downloads this app to stop. Returns a handle for its
    process, or None if there is no such launcher. wrappers/running.sh describes the
    files, and why this has to lock one of them."""
    base = f"{lock_dir()}/{name}"
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    try:
        fd = os.open(f"{base}.download", flags)
    except OSError:
        return None
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid():
        os.close(fd)
        return None
    with open(fd, errors="replace") as file:
        if not lock_within(file, 5):
            raise CliError("another program is using the state of this download")
        match = DOWNLOAD_RE.fullmatch(file.readline(100).rstrip("\n"))
        try:
            is_current = os.path.samestat(os.lstat(f"{base}.download"), info)
        except OSError:
            is_current = False
        # After a launcher was killed, its file is still there
        if not match or not is_current or not is_locked(f"{base}.lock"):
            return None
        pid, start = match[1].split()
        try:
            process = os.pidfd_open(int(pid))
        except (OSError, OverflowError):
            return None
        # The handle cannot change to another process any more, so this check holds
        if process_start(pid) != start:
            os.close(process)
            return None
        # Launches that wait for this download must not start it again. On a full disk
        # they do, but this one can still be stopped.
        with contextlib.suppress(OSError):
            with open(f"{base}.stopped.new", "w") as stopped:
                stopped.write(f"{match[1]}\n")
            os.replace(f"{base}.stopped.new", f"{base}.stopped")
        try:
            signal.pidfd_send_signal(process, signal.SIGTERM)
            # A suspended launcher only ends once it goes on
            with contextlib.suppress(ProcessLookupError):
                signal.pidfd_send_signal(process, signal.SIGCONT)
        except OSError as error:
            os.close(process)
            raise CliError(f"could not be stopped: {error.strerror}") from None
        return process


def cmd_stop(args):
    if bool(args.names) == args.all:
        raise CliError("give the names of apps, or --all", EXIT_USAGE)
    manifests = load_manifests()
    # An app that was just removed from the configuration can still be downloading
    try:
        running = {
            name.removesuffix(".download")
            for name in os.listdir(lock_dir())
            if name.endswith(".download")
        }
    except OSError:
        running = set()
    running = {name for name in running if NAME_RE.fullmatch(name)}
    if args.all:
        names = sorted(running)
    else:
        names = list(dict.fromkeys(args.names))
        select_apps(manifests, [name for name in names if name not in running])

    failed = found = False
    for name in names:
        try:
            process = signal_download(name)
            if process is None:
                base = f"{lock_dir()}/{name}"
                if os.path.lexists(f"{base}.download") and is_locked(f"{base}.lock"):
                    # The launcher was killed, but not Nix
                    found = True
                    say(
                        f"{name}: no launcher is downloading it, but a download that was "
                        "left behind may still run. The next start waits until it ends"
                    )
                elif not args.all:
                    say(f"{name}: no launcher is downloading it")
                continue
            found = True
            # The launcher first stops Nix and cleans up
            poll = select.poll()
            poll.register(process, select.POLLIN)
            ended = poll.poll(STOP_TIMEOUT * 1000)
            os.close(process)
            if not ended:
                raise CliError(f"told to stop, but still there after {STOP_TIMEOUT} s")
            say(f"{name}: stopped")
        except CliError as error:
            warn(f"{name}: {error}")
            failed = True
    if args.all and not found and not failed:
        say("No launcher is downloading anything.")
    return EXIT_FAILED if failed else EXIT_OK


SANDBOX_ANSWERS = {"on": b"on\n", "off": b"off\n"}


def open_answer_dir(create):
    """The directory with the answers to flatnix.ask, see wrappers/ask-sandbox.sh.
    None if there is none that the launchers would use."""
    path = f"{state_dir()}/sandbox"
    if not os.path.isabs(path):
        if create:
            raise CliError("XDG_STATE_HOME is no absolute path")
        return None
    if create:
        os.umask(0o077)
        os.makedirs(path, exist_ok=True)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError:
        if create:
            raise
        return None
    if os.fstat(fd).st_uid == os.geteuid():
        return fd
    os.close(fd)
    if create:
        raise CliError(f"{path} belongs to another user")
    return None


def sandbox_answer(app):
    """What the launcher would read: "on", "off" or None."""
    directory = open_answer_dir(create=False)
    if directory is None:
        return None
    try:
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
        with open(os.open(app.name, flags, dir_fd=directory), "rb") as file:
            info = os.fstat(file.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid():
                return None
            text = file.read(16)
    except OSError:
        return None
    finally:
        os.close(directory)
    return next((word for word, data in SANDBOX_ANSWERS.items() if data == text), None)


def store_sandbox_answer(app, answer):
    """Replaces the file, so that no link is followed. `ask` removes it."""
    if answer == "ask":
        directory = open_answer_dir(create=False)
        if directory is not None:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(app.name, dir_fd=directory)
            os.close(directory)
        return
    directory = open_answer_dir(create=True)
    # The name of an app never starts with a dot
    temporary = f".{app.name}.{os.urandom(6).hex()}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC
    try:
        with open(os.open(temporary, flags, 0o600, dir_fd=directory), "wb") as file:
            file.write(SANDBOX_ANSWERS[answer])
        os.rename(temporary, app.name, src_dir_fd=directory, dst_dir_fd=directory)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(temporary, dir_fd=directory)
        raise
    finally:
        os.close(directory)


def cmd_sandbox(args):
    (app,) = select_apps(load_manifests(), [args.name])
    if not app.asks_for_sandbox:
        raise CliError(
            f"{app.name} does not ask about a sandbox, its configuration decides that "
            "(option flatnix.ask)"
        )
    if args.answer:
        try:
            store_sandbox_answer(app, args.answer)
        except OSError as error:
            raise CliError(f"cannot store the answer: {error.strerror}") from None
    texts = {
        "on": "runs in the sandbox",
        "off": "runs without a sandbox",
        None: "asks at the next launch",
    }
    say(f"{app.name}: {texts[sandbox_answer(app)]}")
    return EXIT_OK


def cmd_clean(args):
    if bool(args.names) + args.stale + args.all != 1:
        raise CliError("give the names of apps, or --stale, or --all", EXIT_USAGE)
    manifests = load_manifests()
    roots, others = scan_roots()
    if args.stale:
        if manifests.problems or not manifests.apps:
            warn(
                "some manifests are missing or unusable, so links of unknown apps are kept"
            )
        chosen = stale_roots(manifests, roots, Nix())
    elif args.all:
        chosen = [(root, None) for root in roots]
    else:
        chosen = []
        for name in dict.fromkeys(args.names):
            if name in manifests.apps:
                found = roots_of(manifests.apps[name], roots, manifests.apps)
            else:
                # An app that is not installed any more can still have links
                found = [
                    root
                    for root in roots
                    if root_belongs_to(root.name.removeprefix(UPDATE_ROOT), name)
                    and root_owner(root.name, manifests.apps) is None
                ]
                if not found:
                    raise CliError(f"no such app: {name}", EXIT_NO_SUCH_APP)
            chosen += [(root, None) for root in found if (root, None) not in chosen]

    if others:
        warn(f"left alone, not made by Deferred Apps: {', '.join(others)}")
    if not chosen:
        say("Nothing to remove: no links protect this from garbage collection.")
        say("nix-collect-garbage removes downloaded apps that are not in use.")
        return EXIT_OK
    say(f"Links in {gc_root_dir()}:")
    for root, reason in chosen:
        say(f"  {root.name} -> {root.target}" + (f"  ({reason})" if reason else ""))
    sys.stdout.flush()
    if not args.yes and not confirm(
        f"Remove {len(chosen)} link(s)?",
        "nothing was removed. Add --yes to remove these links.",
    ):
        say("Nothing was removed.")
        return EXIT_FAILED

    failed = False
    fd = open_gc_root_dir()
    if fd is None:
        raise CliError("the directory is gone")
    try:
        for root, _ in chosen:
            try:
                # Remove exactly what was shown
                if os.readlink(root.name, dir_fd=fd) != root.target:
                    warn(f"{root.name}: changed in the meantime, kept")
                    failed = True
                    continue
                os.unlink(root.name, dir_fd=fd)
            except OSError as error:
                warn(f"{root.name}: {error.strerror}")
                failed = True
    finally:
        os.close(fd)
    if failed:
        return EXIT_FAILED
    say(
        "Removed. The packages stay until the next garbage collection (nix-collect-garbage)."
    )
    return EXIT_OK
