"""Builder: the arguments in the desktop entry of a launcher, as words of a bash array.

With flatnix.ask, a launcher can start the app without flatnix's desktop command. It
then passes on what the entry of the app says, in the form of flatnix-check.py.

Usage: flatnix-exec-words.py <flatnix-check.py> <desktop entry>
"""

import importlib.util
import shlex
import sys

spec = importlib.util.spec_from_file_location("check", sys.argv[1])
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

entry = check.desktop_entry(sys.argv[2])
arguments = check.split_exec(entry["Exec"])[1:]
print(shlex.join(check.tagged(arguments, entry, sys.argv[2])))
