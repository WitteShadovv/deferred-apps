#!/usr/bin/env python3
"""The app search: find an app from nixpkgs, download it and start it.

`deferred-apps` hands its subcommands search, run and open to this program. The
desktop files, the D-Bus service and the plugins call it directly.
"""

import errno
import os
import sys

# With `python -I` the directory of the script is not in the search path
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

ICONS = ""  # default.nix puts the directory with the icons here

USAGE = """\
usage: deferred-apps COMMAND

  search [--json] [--limit N] WORDS...   find apps by name or purpose, offline
  run APP [--yes] [--file FILE]...       download and start in the terminal
  open APP                               ask in a window, download, start
  open [--search WORDS...]               search in a window
  open --file FILE...                    find an app for a file in a window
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
        os.environ.setdefault("DEFERRED_APPS_SEARCH_ICONS", ICONS)
    if command == "search":
        import search

        return search.main(arguments)
    if command == "service":
        import service

        return service.main(arguments)
    if command == "open" and arguments in (["-h"], ["--help"]):
        print(USAGE, end="")
        return 0
    if command == "open" and (not arguments or arguments[0] == "--search"):
        import open as opener

        words = arguments[1:]
        return opener.pick(" ".join(words[1:] if words[:1] == ["--"] else words))
    if command == "open" and arguments[0] == "--file":
        import open as opener

        return opener.open_files(arguments[1:])
    if command == "open" and len(arguments) == 1:
        import open as opener

        return opener.open_app(arguments[0])

    print(USAGE, end="", file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        status = main(sys.argv[1:])
        if sys.stdout:  # None if it was closed, as with >&-
            sys.stdout.flush()
    except KeyboardInterrupt:
        status = 130
    except BrokenPipeError:
        # The reader has gone, for example `| head`
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        status = 0
    except OSError as error:
        if error.errno not in (errno.ENOSPC, errno.EDQUOT):
            raise
        if sys.stdout:
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        print(f"deferred-apps: {error.strerror}", file=sys.stderr)
        status = 1
    sys.exit(status)
