"""Doctor: look for problems, or explain why an app does not show or start."""

import os
import re
import shlex
import shutil
import time
from dataclasses import dataclass

from common import (
    EXIT_FAILED,
    EXIT_OK,
    EXIT_USAGE,
    MANIFEST_DIR,
    STORE_DIR,
    CliError,
    Manifests,
    load_manifests,
    manifest_dirs,
    print_json,
    read_menu_entry,
    report_problems,
    say,
    select_apps,
)
from folders import folder_downloads, load_folders
from nix import NO_CACHE, Nix, error_summary, hide_secrets, nix_settings, store_root
from state import (
    gc_root_dir,
    is_locked,
    lock_file,
    root_owner,
    scan_roots,
    stale_roots,
    state_dir,
)

# Why the last start failed: the words that the launcher writes into the first line of
# its log, see record_result in wrappers/common.sh
START_FAILURES = {
    "no-executable": "the app has no program with the configured name, see the option exe",
    "missing-file": "a file that the app needs to start is missing",
    "not-startable": "this system could not start the program",
    "not-allowed": "the session may not run the program",
}
DOWNLOAD_FAILURES = {
    "offline": "it is not downloaded, and offline mode is on",
    "low-space": "there is less free disk space than minFreeSpaceMb asks for",
    "cannot-ask": "there was no way to ask for confirmation, install zenity or kdialog",
    "server-error": "the download was interrupted, or the server reported an error",
    "certificate": "the certificate of the server was not valid, check the clock",
    "intercepted": "something else, such as a login page, answered in place of the server",
    "proxy-login": "the proxy of the network wants a login",
    "login": "the server wants a login",
    "too-many-requests": "the server got too many requests from this network",
    "no-nix": "Nix was not found in PATH",
    "sandbox": "it was started in a sandbox that cannot reach Nix",
    "nix-refused": "the Nix daemon refused this user",
    "no-daemon": "the Nix daemon was not running",
    "disk-full": "the disk was full",
    "no-network": "there was no network connection to the server",
    "file-replaced": "a file that it needs is not the expected one",
    "file-gone": "a file that it needs is no longer on the server of its maker",
    "damaged": "the downloaded data was damaged",
    "signature": "its signature is not trusted",
    "build-failed": "it could not be built",
    "caches-unreachable": "no binary cache that could be reached has it",
    "nix-error": "Nix reported an error",
    "not-in-cache": "it is not in any binary cache",
    "stopped": "the download was stopped",
    "other": "the log has the reason",
}
RESULT_RE = re.compile(r"Result: ([a-z-]{1,40})(?: ([a-z-]{1,40}))? *")


@dataclass
class Session:
    """What the desktop looks at."""

    shares: list  # directories with applications/, most important first
    desktops: list | None  # XDG_CURRENT_DESKTOP, None if unknown
    path: str
    # False when this may not be the environment of the desktop
    certain: bool


def systemd_environment(nix):
    """The environment that the desktop has given to systemd. Only reads it."""
    try:
        result = nix.run("systemctl", "--user", "show-environment", timeout=10)
    except CliError:
        return {}
    if result.returncode != 0:
        return {}
    values = {}
    for line in result.stdout.splitlines():
        name, _, value = line.partition("=")
        # Values with special characters are quoted for a shell
        if value.startswith("$'") and value.endswith("'"):
            value = re.sub(r"\\(.)", r"\1", value[2:-1])
        values[name] = value
    return values


def desktop_session(nix):
    def is_desktop(values):
        return bool(values.get("WAYLAND_DISPLAY") or values.get("DISPLAY"))

    env = systemd_environment(nix)
    certain = True
    # Some desktops only pass on a part, without the search path
    if not (is_desktop(env) and env.get("XDG_DATA_DIRS")):
        env = dict(os.environ)
        # `nix develop` changes the search path
        certain = is_desktop(env) and not any(
            env.get(name) for name in ("SSH_CONNECTION", "SSH_TTY", "IN_NIX_SHELL")
        )
    shares = [env.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")]
    shares += (env.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":")
    desktops = env.get("XDG_CURRENT_DESKTOP")
    return Session(
        shares=[share for share in dict.fromkeys(shares) if share.startswith("/")],
        desktops=[name for name in desktops.split(":") if name] if desktops else None,
        path=env.get("PATH") or os.environ.get("PATH") or os.defpath,
        certain=certain,
    )


def entry_file(directory, desktop_id):
    """The file of a menu entry, or None. A dash can also stand for a subdirectory."""
    path = os.path.join(directory, desktop_id)
    if os.path.lexists(path):
        return path
    for match in re.finditer("-", desktop_id):
        name = desktop_id[: match.start()]
        subdirectory = os.path.join(directory, name)
        if name not in ("", ".", "..") and os.path.isdir(subdirectory):
            found = entry_file(subdirectory, desktop_id[match.end() :])
            if found:
                return found
    return None


def exec_words(entry):
    """The command of a menu entry, or None if its quotes are damaged."""
    try:
        return shlex.split(entry.get("Exec", ""))
    except ValueError:
        return None


def starts_launcher(entry, app, session):
    # flatnix adds "-desktop"
    launcher = re.escape(f"deferred-{app.name}") + "(-desktop)?"
    if re.search(f"/libexec/{launcher}" + r'(["\s]|$)', entry.get("Exec", "")):
        return True
    # The command for the terminal is a link to the launcher
    words = exec_words(entry)
    program = words and shutil.which(words[0], path=session.path)
    return bool(
        program and re.fullmatch(launcher, os.path.basename(os.path.realpath(program)))
    )


def why_not_shown(entry, session):
    """Why the desktop leaves out this menu entry, or None if it shows it."""

    def names(key):
        return [name for name in entry.get(key, "").split(";") if name]

    for key in ("Hidden", "NoDisplay"):
        if entry.get(key) in ("true", "1"):
            return f"it has {key}={entry[key]}"
    if entry.get("Type") != "Application":
        return "it is damaged or not the entry of an app"
    program = entry.get("TryExec")
    if program and not shutil.which(program, path=session.path):
        return f"its TryExec program does not exist: {program}"
    # GNOME also leaves out an entry whose program is gone, for example an old copy
    words = exec_words(entry)
    if words is None:
        return "the quotes in its Exec line are damaged"
    if words and not shutil.which(words[0], path=session.path):
        return f"its program does not exist: {words[0]}"
    ours = set(session.desktops or [])
    if "OnlyShowIn" in entry and not ours & set(names("OnlyShowIn")):
        return f"it is only for: {', '.join(names('OnlyShowIn'))}"
    if ours & set(names("NotShowIn")):
        return f"it is not for: {', '.join(names('NotShowIn'))}"
    return None


def check_menu(app, paths, session, add):
    """Does the desktop find the menu entry of this app, and show it?

    `paths` are the store paths of the app, as far as they are known."""

    def report(status, code, message):
        # Without the environment of the desktop, a problem may not be one
        if status == "error" and not session.certain:
            status = "warning"
        add("menu", status, f"{app.name}: {message}", app, code)

    if app.cli_only:
        report("ok", "cli-only", "has no menu entry, because it is only a command")
        return
    if (
        not app.desktop_id
        or not app.desktop_id.endswith(".desktop")
        or app.desktop_id.startswith(".")
        or "/" in app.desktop_id
        or "\0" in app.desktop_id
    ):
        report("error", "no-entry", "the launcher names no usable menu entry")
        return
    share = app.manifest.removesuffix(f"/{MANIFEST_DIR}/{app.name}.json")
    found = None
    for directory in session.shares:
        found = entry_file(f"{directory}/applications", app.desktop_id)
        if found:
            break
    if not found:
        own = f"{share}/applications/{app.desktop_id}"
        # The Home Manager module can put the manifest into the home directory and the
        # launcher into another profile
        places = [share] + [d.removesuffix(f"/{MANIFEST_DIR}") for d in manifest_dirs()]
        for place in places:
            if os.path.lexists(f"{place}/applications/{app.desktop_id}"):
                share = place
                break
        else:
            share = None
        if share:
            report(
                "error",
                "not-searched",
                f"not in the menu, because the desktop does not look in {share}. "
                "This directory must be in XDG_DATA_DIRS of the desktop session. If it "
                "was added a moment ago, log out and in again",
            )
        else:
            report("error", "no-entry", f"the menu entry is missing: {own}")
        return

    entry = read_menu_entry(found) or {}
    reason = why_not_shown(entry, session)
    is_launcher = starts_launcher(entry, app, session)
    if is_launcher and reason:
        report("error", "hidden", f"the desktop hides the menu entry {found}: {reason}")
    elif is_launcher:
        report("ok", "visible", f"the desktop should show the menu entry {found}")
    else:
        installed = store_root(os.path.realpath(found)) in paths
        what = "a normal install of the app" if installed else "another menu entry"
        text = f"{what} with the same name comes first: {found}. "
        if reason:
            text += f"The desktop hides it and the launcher, because {reason}"
        else:
            text += "The menu starts that one and not the launcher"
        code = "installed" if installed else "replaced"
        report("error" if reason else "warning", code, text)


def check_last_start(app, downloaded, add):
    """What the log says about the last start without a terminal."""
    path = f"{state_dir()}/log/{app.name}.log"

    def report(status, code, message):
        add("last-start", status, f"{app.name}: {message}", app, code)

    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
        with open(fd, "rb") as file:
            line = file.readline(100).decode("ascii", "replace").rstrip("\n")
            date = os.fstat(fd).st_mtime
    except FileNotFoundError:
        report("ok", None, "there is no log of a start from the menu")
        return
    except OSError as error:
        report("warning", None, f"cannot read {path}: {error.strerror}")
        return
    when = time.strftime("%Y-%m-%d %H:%M", time.localtime(date))
    if not line and not downloaded:
        report(
            "warning",
            "empty-log",
            f"the launcher could not write its log on {when}. The disk may be full",
        )
        return
    match = RESULT_RE.fullmatch(line)
    if not match:
        report("ok", None, f"this log does not say how the start ended: {path}")
        return
    result, reason = match.groups()
    if result in ("failed", "update-failed"):
        code = reason or "other"
        text = {**START_FAILURES, **DOWNLOAD_FAILURES}.get(code, code)
        what = "start from the menu"
        if result == "update-failed":
            what = "download of its update"
        message = f"the last {what} failed on {when}: {text}"
        if downloaded and code not in START_FAILURES:
            report("ok", code, f"{message}. By now, the app is downloaded")
        else:
            report("warning", code, f"{message}. Details: {path}")
    elif result in ("unfinished", "stopped") and not downloaded:
        if result == "stopped":
            report("warning", result, f"the last start was stopped on {when}")
        elif is_locked(lock_file(app)):
            report("ok", "downloading", "the launcher is downloading it now")
        else:
            report(
                "warning",
                result,
                f"the download that began on {when} was cut off. Details: {path}",
            )
    elif result == "asking" and not downloaded:
        if is_locked(lock_file(app)):
            report("ok", result, "the launcher waits for your answer: download it?")
        else:
            report(
                "warning",
                result,
                f"the launcher was stopped on {when}, while it asked whether to download it",
            )
    elif result == "update-stopped":
        report("ok", result, f"you stopped the download of its update on {when}")
    elif result == "declined":
        report("ok", result, f"you did not want to download it on {when}")
    else:
        report("ok", result, "the last start from the menu did not fail")


def explain_apps(apps, add):
    """`doctor` with names: why an app is not in the menu, or did not start."""
    nix = Nix()
    session = None
    if any(not app.cli_only for app in apps):
        session = desktop_session(nix)
        if not session.certain:
            add(
                "session",
                "warning",
                "found no desktop session, so the search path of this shell is used. "
                "The desktop can have another one: run this in a terminal on the desktop",
            )
    usable = True
    for app in apps:
        paths = app.out_paths
        downloaded = False
        if usable:
            try:
                paths = nix.evaluate(app).paths or []
                downloaded = bool(paths) and not nix.invalid(paths, timeout=30)
            except CliError as error:
                add("nix", "error", str(error))
                usable = False
        check_menu(app, paths, session, add)
        check_last_start(app, downloaded, add)


def finish_doctor(checks, as_json):
    ok = not any(check["status"] == "error" for check in checks)
    if as_json:
        print_json({"ok": ok, "checks": checks})
    else:
        for check in checks:
            say(f"{check['status']:<8} {check['id']}: {check['message']}")
    return EXIT_OK if ok else EXIT_FAILED


def cannot_start(nix, apps):
    """Apps that are not downloaded, in no cache, and cannot be built either."""
    invalid = nix.invalid([path for app in apps for path in app.out_paths or []])
    missing = [
        app
        for app in apps
        if app.mode == "package"
        and app.copy_state != "ready"
        and invalid.intersection(app.out_paths)
        and not (app.drv_path and os.path.isfile(app.drv_path))
    ]
    # Mostly all is well, and one question is faster than one for each app
    if not missing or not nix.dry_run([p for app in missing for p in app.out_paths])[3]:
        return []
    return [app for app in missing if nix.dry_run(app.out_paths)[3] == NO_CACHE]


def cmd_doctor(args):
    checks = []
    if args.names and args.online:
        raise CliError("--online cannot be used with names", EXIT_USAGE)

    def add(check, status, message, app=None, code=None):
        entry = {"id": check, "status": status, "message": message}
        if app:
            entry.update(app=app.name, code=code)
        checks.append(entry)

    manifests = load_manifests()
    if args.names:
        report_problems(manifests, need_apps=False)
        explain_apps(select_apps(manifests, args.names), add)
        return finish_doctor(checks, args.json)
    # Links of unknown apps depend on the manifests of the apps only
    folder_problems = Manifests()
    folders = load_folders(folder_problems)
    for problem in manifests.problems + folder_problems.problems:
        add("manifests", "error", f"{problem['file']}: {problem['message']}")
    if manifests.apps:
        add("manifests", "ok", f"{len(manifests.apps)} app(s) found")
    elif not folders:
        add("manifests", "warning", "no apps found in: " + ", ".join(manifest_dirs()))

    nix = Nix()
    usable = True
    for tool in ("nix-store", "nix"):
        try:
            result = nix.run(tool, "--version", timeout=30)
            if result.returncode != 0:
                raise CliError(f"{tool} does not work: {error_summary(result.stderr)}")
            version = (result.stdout.splitlines() or [""])[0]
            add("nix", "ok", f"{version} at {nix.find(tool)}")
        except CliError as error:
            add("nix", "error", str(error))
            usable = False

    if usable:
        # Works without any experimental feature, but has to open the store
        try:
            nix.invalid([f"{STORE_DIR}/{'0' * 32}-deferred-apps-doctor"], timeout=30)
            add("store", "ok", "the Nix store answers")
        except CliError as error:
            add("store", "error", str(error))
            usable = False

        settings = nix_settings(nix)
        caches = settings.get("substituters")
        if caches is None:
            add(
                "caches",
                "warning",
                "cannot read the settings of Nix",
            )
        elif not caches:
            add(
                "caches",
                "error",
                "no binary cache is configured, packages would be built",
            )
        elif settings.get("substitute") is False:
            # Nix also turns them off when the computer has no network connection
            add(
                "caches",
                "warning",
                "binary caches are off (no network, or substitute = false)",
            )
        else:
            add("caches", "ok", "configured: " + ", ".join(map(hide_secrets, caches)))
            online = args.online
            for cache in caches if args.online else []:
                result = nix.run("nix", "store", "info", "--store", cache, timeout=30)
                if result.returncode == 0:
                    add("caches", "ok", f"{hide_secrets(cache)} answers")
                else:
                    add("caches", "error", f"{hide_secrets(cache)} does not answer")
                    online = False
            if online:
                for app in cannot_start(nix, manifests.apps.values()):
                    add(
                        "apps",
                        "warning",
                        f"{app.name}: cannot start, it is in no cache, and what is "
                        "needed to build it is gone. Rebuild your system with "
                        f"extraApps.{app.name}.keepDrv = true",
                    )

    try:
        roots, others = scan_roots()
    except CliError as error:
        add("gc-roots", "error", str(error))
    else:
        found = len(checks)
        for name in others:
            add("gc-roots", "warning", f"{name}: not made by Deferred Apps")
        if usable:
            stale = stale_roots(manifests, roots, nix)
            for root, reason in stale:
                add("gc-roots", "warning", f"{root.name}: {reason}, see: clean --stale")
            stale_names = {root.name for root, _ in stale}
            for root in roots:
                owner = root_owner(root.name, manifests.apps)
                if root.registered is False and owner and root.name not in stale_names:
                    add(
                        "gc-roots",
                        "warning",
                        f"{root.name}: Nix does not know this link, so it protects nothing. "
                        f"Repair it with: fetch {owner.name}",
                    )
        if len(checks) == found:
            add("gc-roots", "ok", f"{len(roots)} link(s) in {gc_root_dir()}")

    kept = [app for app in manifests.apps.values() if app.copy_state]
    missing = [app.name for app in kept if app.copy_state == "missing"]
    if missing:
        add(
            "compressed",
            "warning",
            f"no compressed copy yet of {', '.join(missing)}, see: "
            "systemctl status deferred-apps-compressed.service",
        )
    elif kept:
        add("compressed", "ok", f"compressed copies of {len(kept)} app(s) are ready")

    if folders:
        failed = [
            folder
            for folder, download in zip(folders, folder_downloads(nix, folders))
            if download == "failed"
        ]
        for folder in failed:
            add(
                "folders",
                "warning",
                f"{folder.path}: the last download failed, see: "
                f"journalctl -u deferred-path-{folder.name}.service",
            )
        if not failed:
            add("folders", "ok", f"{len(folders)} folder(s) found")

    return finish_doctor(checks, args.json)
