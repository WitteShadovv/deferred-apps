# Run a command whose error output is a terminal that is not its controlling terminal.
# Prints what the command wrote to the terminal, on the error output. With
# TERMINAL_INPUT=1, the command also reads from it, and gets stopped after 20 seconds.

import os
import subprocess
import sys

ours, theirs = os.openpty()
# Not in the command: Bash takes its input as controlling terminal if it leads a session
os.setsid()
reads = os.environ.get("TERMINAL_INPUT")
process = subprocess.Popen(
    sys.argv[1:],
    stdin=theirs if reads else subprocess.DEVNULL,
    stderr=theirs,
)
try:
    status = process.wait(20 if reads else None)
except subprocess.TimeoutExpired:
    process.terminate()
    status = process.wait()
os.set_blocking(ours, False)
try:
    sys.stderr.write(os.read(ours, 65536).decode(errors="replace"))
except BlockingIOError:
    pass
sys.exit(status)
