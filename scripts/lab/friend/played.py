# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What WebRTC inside the app hands to the loudspeaker, read from the app's log: every 10 s it writes the loudest sample of that time."""
import re
import threading
import time

PLAY = re.compile(rb"\[PLAY *: *(\d+)msec.*level: *(\d+)")
EVERY_S = 10


class Played:
    """Follows the log file, for its lines carry no time of day."""

    def __init__(self, path):
        self.path, self.at, self.rest, self.spans = path, path.stat().st_size if path.exists() else 0, b"", []
        threading.Thread(target=self._follow, daemon=True).start()

    def _follow(self):
        while True:
            self.read()
            time.sleep(0.5)

    def read(self, now=None):
        size = self.path.stat().st_size if self.path.exists() else 0
        if size < self.at:  # The app was started anew.
            self.at, self.rest = 0, b""
        if size == self.at:
            return
        with self.path.open("rb") as log:
            log.seek(self.at)
            data = log.read(size - self.at)
        self.at = size
        *lines, self.rest = (self.rest + data).split(b"\n")
        now = now or time.time()
        self.spans += [(now - int(found[1]) / 1000, now, int(found[2])) for found in map(PLAY.search, lines) if found]

    def since(self, until):
        """Begin, end and level of each stretch, after waiting for the one that covers `until`."""
        end = time.time() + EVERY_S + 3
        while not any(span[1] >= until for span in self.spans) and time.time() < end:
            time.sleep(0.5)
        return list(self.spans)
