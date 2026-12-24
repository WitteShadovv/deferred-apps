#!/usr/bin/env python3
"""get-apps: find an app from nixpkgs, download it and start it."""

import os
import sys

# With `python -I` the directory of the script is not in the search path
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

ICONS = ""  # default.nix puts the directory with the icons here

USAGE = """\
usage: get-apps COMMAND

  search [--json] [--limit N] WORDS...   find apps by name or purpose, offline
  pick [WORDS...]                        search in a window
  open ATTRIBUTE                         ask in a window, download, start
  run ATTRIBUTE [--yes] [--events]       download and start without a window
  service                                results for GNOME and KRunner, on D-Bus
"""


def main(arguments):
    if not arguments or arguments[0] in ("-h", "--help"):
        print(USAGE, end="", file=sys.stdout if arguments else sys.stderr)
        return 0 if arguments else 2
    command, *arguments = arguments

    if command == "run":
        import run

        return run.main(arguments)

    if ICONS:
        os.environ.setdefault("GET_APPS_ICONS", ICONS)
    if command == "search":
        import search

        return search.main(arguments)
    if command == "service":
        import service

        return service.main(arguments)
    if command == "pick":
        import open as window

        words = arguments[1:] if arguments[:1] == ["--"] else arguments
        return window.pick(" ".join(words))
    if command == "open" and len(arguments) == 1:
        import open as window

        return window.open_app(arguments[0])

    print(USAGE, end="", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        status = main(sys.argv[1:])
        sys.stdout.flush()
    except KeyboardInterrupt:
        status = 130
    except BrokenPipeError:
        # The reader has gone, for example `| head`
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        status = 0
    sys.exit(status)
