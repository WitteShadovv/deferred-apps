#!/usr/bin/env python3
"""deferred-apps: see and manage the apps installed by Deferred Apps.

Every launcher ships a manifest, share/deferred-apps/apps.d/<name>.json. This
command reads the manifests of all profiles and asks Nix about the packages.

This file has the command line. The commands are in the files next to it.

These rules hold in all of these files:
  - Text from a manifest is untrusted. `parse_manifest` checks everything that
    becomes a file name or an argument, and `clean` everything that is printed.
  - Only `clean` and `sandbox` remove something: links in our own GC root directory,
    and the stored answer of one app.
  - Only `stop` sends a signal: to a launcher of the same user, while it downloads.
And one for `rescue`: it changes no file and switches to nothing.
"""

import argparse
import errno
import importlib
import os
import re
import sys

# With `python -I` the directory of this file is not in the search path
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

from common import (
    EXIT_CODES_HELP,
    EXIT_FAILED,
    EXIT_OK,
    EXIT_USAGE,
    NAME_RE,
    CliError,
    clean,
    load_manifests,
    warn,
)

# The app search with its own subcommands. default.nix puts it here if it is installed
SEARCH = ""
SEARCH_COMMANDS = {
    "search": "find an app in nixpkgs by name or purpose",
    "run": "download and start an app in the terminal",
    "open": "the same in a window",
}


def app_name(value):
    if not NAME_RE.fullmatch(value):
        raise argparse.ArgumentTypeError(f"not a valid app name: {clean(value)}")
    return value


def min_size(value):
    if not re.fullmatch(r"[0-9]{1,9}", value):
        raise argparse.ArgumentTypeError("not a whole number of MiB")
    return int(value)


def load(module, function):
    """A command of another file, which is only loaded when the command runs."""
    return lambda args: getattr(importlib.import_module(module), function)(args)


def build_parser():
    parser = argparse.ArgumentParser(
        prog="deferred-apps",
        description="See and manage the apps installed by Deferred Apps.",
        epilog=EXIT_CODES_HELP,
        formatter_class=argparse.RawDescriptionHelpFormatter,
        allow_abbrev=False,
    )
    commands = parser.add_subparsers(dest="command", metavar="COMMAND", required=True)

    def command(name, run, text, details, aliases=()):
        sub = commands.add_parser(
            name, aliases=aliases, help=text, description=details, allow_abbrev=False
        )
        sub.set_defaults(run=run)
        sub.add_argument(
            "names", nargs="*", type=app_name, metavar="NAME", help="name of an app"
        )
        return sub

    def json_flag(sub):
        sub.add_argument("--json", action="store_true", help="print JSON")

    status = command(
        "status",
        load("commands", "cmd_status"),
        "show which apps are downloaded, protected, and their size",
        "Show which apps are downloaded, whether a GC root protects them, and their size on "
        "disk. Does not use the network unless --online is given.",
        aliases=["list"],
    )
    status.add_argument(
        "--online",
        action="store_true",
        help="let Nix use the network to look up apps by name",
    )
    json_flag(status)

    size = command(
        "size",
        load("commands", "cmd_size"),
        "ask the binary caches how much has to be downloaded",
        "Ask the configured binary caches how much has to be downloaded. Downloads no package. "
        "Without names, shows all apps.",
    )
    size.add_argument("--all", action="store_true", help="all apps (default)")
    json_flag(size)

    savings = command(
        "savings",
        load("savings", "cmd_savings"),
        "show what deferring your installed apps would free",
        "Show how much space deferring the desktop apps of this computer would free, and "
        "which ones are worth it. Works without the module, changes nothing and uses no "
        "network unless --check-cache is given.",
    )
    savings.add_argument(
        "--min-size",
        type=min_size,
        default=100,
        metavar="MIB",
        help="call an app large from this size on (default: 100)",
    )
    savings.add_argument("--all", action="store_true", help="also list small apps")
    savings.add_argument(
        "--check-cache",
        action="store_true",
        help="ask your binary caches if they have the large apps",
    )
    json_flag(savings)

    fetch = command(
        "fetch",
        load("commands", "cmd_fetch"),
        "download apps now, for example before going offline",
        "Download apps now. Apps with gcRoot = true or keepFor also get their GC root.",
    )
    fetch.add_argument("--all", action="store_true", help="all apps")
    fetch.add_argument(
        "--updates",
        action="store_true",
        help="only apps of which an older version is on this computer; finds those "
        'with gcRoot, keepFor or updates = "background"',
    )

    stop = command(
        "stop",
        load("commands", "cmd_stop"),
        "stop downloads that were started by opening an app",
        "Stop the download of an app that you have opened, or of its update in the "
        "background. The app does not open. This does not stop `deferred-apps fetch`, "
        "the system fetch service, folders, or apps in the recipe mode of flatnix.",
    )
    stop.add_argument("--all", action="store_true", help="all of these downloads")

    sandbox = commands.add_parser(
        "sandbox",
        help="show or change whether an app runs in the sandbox",
        description="For apps that ask at the first launch whether to run in the sandbox "
        "of flatnix (option flatnix.ask). Shows the answer, or changes it from the next "
        "launch on.",
        allow_abbrev=False,
    )
    sandbox.add_argument("name", type=app_name, metavar="NAME", help="name of an app")
    sandbox.add_argument(
        "answer",
        nargs="?",
        choices=["on", "off", "ask"],
        help="run in the sandbox, run without one, or ask again",
    )
    sandbox.set_defaults(run=load("commands", "cmd_sandbox"))

    clean_parser = command(
        "clean",
        load("commands", "cmd_clean"),
        "remove GC roots, so that Nix can delete the packages",
        "Remove GC root links made by Deferred Apps, after showing them. This never deletes "
        "packages and never starts a garbage collection.",
    )
    clean_parser.add_argument(
        "--stale",
        action="store_true",
        help="links that are broken, outdated or of removed apps",
    )
    clean_parser.add_argument("--all", action="store_true", help="all links")
    clean_parser.add_argument("--yes", "-y", action="store_true", help="do not ask")

    rescue = commands.add_parser(
        "rescue",
        help="build a system without the one app that fails to build",
        description="For a rebuild that fails because one app cannot be built or downloaded. "
        "Finds that app and, after asking, builds the same NixOS or Home Manager "
        "configuration with a launcher in its place. Changes no file and does not switch.",
        allow_abbrev=False,
    )
    rescue.add_argument(
        "flake",
        metavar="FLAKE#NAME",
        help="the configuration, such as .#myhost (NAME defaults to the host name)",
    )
    rescue.add_argument(
        "--impure", action="store_true", help="if your rebuild needs --impure as well"
    )
    rescue.add_argument("--yes", "-y", action="store_true", help="do not ask")
    rescue.set_defaults(run=load("rescue", "cmd_rescue"))

    doctor = command(
        "doctor",
        load("doctor", "cmd_doctor"),
        "look for problems, or explain why an app does not show or start",
        "Without names, look for problems with Nix, the manifests and the GC roots. With "
        "names, say why an app is not in the menu, and why its last start from the menu "
        "failed.",
    )
    doctor.add_argument(
        "--online", action="store_true", help="also contact the binary caches"
    )
    json_flag(doctor)
    if SEARCH:
        for name, text in SEARCH_COMMANDS.items():
            commands.add_parser(name, help=text)  # see main
    return parser


def user_environment():
    """The environment as it was given to this command, for the apps that it starts.

    Python sets LC_CTYPE=C.UTF-8 if there is no language, or one that it does not find.
    """
    environment = dict(os.environ)
    try:
        with open("/proc/self/environ", "rb") as file:
            given = re.search(rb"\0LC_CTYPE=([^\0]*)", b"\0" + file.read())
    except OSError:
        return environment
    environment.pop("LC_CTYPE", None)
    if given:
        environment["LC_CTYPE"] = os.fsdecode(given[1])
    return environment


def main():
    # For the shell completions
    if sys.argv[1:] == ["__names"]:
        print("\n".join(load_manifests().apps))
        return EXIT_OK
    if sys.argv[1:] and sys.argv[1] in SEARCH_COMMANDS:
        if not SEARCH:
            raise CliError(
                "the app search is not installed. "
                "Set programs.deferredApps.search.enable = true.",
                EXIT_USAGE,
            )
        os.execve(SEARCH, [SEARCH, *sys.argv[1:]], user_environment())
    args = build_parser().parse_args()
    if args.command == "size" and args.all and args.names:
        raise CliError("give the names of apps, or --all", EXIT_USAGE)
    return args.run(args)


# These only show something. If nobody reads the rest, that is no failure.
READ_ONLY = ("status", "list", "size", "savings", "doctor", "__names")


if __name__ == "__main__":
    # Python has None in place of a stream that was closed before the start
    for stream, mode in (("stdin", "r"), ("stdout", "w"), ("stderr", "w")):
        if getattr(sys, stream) is None:
            setattr(sys, stream, open(os.devnull, mode))  # noqa: SIM115
    code = None
    try:
        try:
            code = main()
        except SystemExit as stop:
            # From argparse, for example after --help
            code = stop.code
        sys.stdout.flush()
    except CliError as error:
        warn(str(error))
        code = error.code
    except KeyboardInterrupt:
        code = 130
    except BrokenPipeError:
        # The reader, such as `head`, is done. Avoid a second error at exit.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        if code is None:
            # Others end here before they have done their work
            code = EXIT_OK if sys.argv[1] in READ_ONLY else EXIT_FAILED
    except OSError as error:
        if error.errno not in (errno.ENOSPC, errno.EDQUOT):
            raise
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        warn(error.strerror)
        code = EXIT_FAILED
    sys.exit(code)
