"""A binary cache that sends packages as slowly as a file says.

Usage: slow-cache.py <directory> <port> <file with bytes per second>
"""

import http.server
import pathlib
import sys
import time

DIRECTORY, PORT, RATE = sys.argv[1], int(sys.argv[2]), pathlib.Path(sys.argv[3])


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args):
        super().__init__(*args, directory=DIRECTORY)

    def copyfile(self, source, outputfile):
        if "/nar/" not in self.path:
            return super().copyfile(source, outputfile)
        # The rate can change during a download
        while data := source.read(max(1, int(RATE.read_text()) // 10)):
            outputfile.write(data)
            time.sleep(0.1)


http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
