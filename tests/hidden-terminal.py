# Run a command whose error output is a terminal that is not its controlling terminal.
# Prints what the command wrote to the terminal, on the error output.

import os
import subprocess
import sys

ours, theirs = os.openpty()
process = subprocess.Popen(
    sys.argv[1:], stdin=subprocess.DEVNULL, stderr=theirs, start_new_session=True
)
status = process.wait()
os.set_blocking(ours, False)
try:
    sys.stderr.write(os.read(ours, 65536).decode(errors="replace"))
except BlockingIOError:
    pass
sys.exit(status)
