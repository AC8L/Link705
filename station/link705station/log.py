"""The station's log: standard output always, and a file of its own for the
AppImage and the Mac. The deb's standard output goes to the journal."""
import collections
import fcntl
import os
import sys
import time
from pathlib import Path

LIMIT = 5 * 1024 * 1024         # bytes; then the one old copy is written over


def _file(paths):
    if paths.kind == "appimage":
        return paths.settings / "link705.log"
    if paths.kind == "mac":
        return Path.home() / "Library" / "Logs" / "Link705" / "link705.log"
    return None


def _write(fd, data):
    while data:
        data = data[os.write(fd, data):]


class Log:
    def __init__(self, paths):
        self.path = _file(paths)
        self._last = collections.deque(maxlen=200)

    def line(self, text):
        """One line, or several. Never raises: a log that cannot be written
        stops nothing."""
        for line in str(text).rstrip("\n").split("\n"):
            self._last.append(line)
            data = (line + "\n").encode("utf-8", "replace")
            try:
                # Not through sys.stdout: what it cannot write it keeps, and
                # complains of when the program ends.
                sys.stdout.flush()
                _write(sys.stdout.fileno(), data)
            except (OSError, ValueError, AttributeError):
                pass
            if self.path:
                try:
                    self._keep(time.strftime("%Y-%m-%d %H:%M:%S ").encode() + data)
                except OSError:
                    pass

    def tail(self, n=5):
        """The last n lines logged here."""
        return list(self._last)[-n:] if n > 0 else []

    def _keep(self, data):
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        while True:
            fd = os.open(self.path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
            try:
                # The station and the runner write one file: one at a time,
                # and only into the file that has the name now.
                fcntl.flock(fd, fcntl.LOCK_EX)
                mine = os.fstat(fd)
                try:
                    named = os.stat(self.path).st_ino
                except FileNotFoundError:
                    named = None
                if mine.st_ino != named:
                    continue
                if mine.st_size and mine.st_size + len(data) > LIMIT:
                    os.replace(self.path, f"{self.path}.1")
                    continue
                _write(fd, data)
                return
            finally:
                os.close(fd)
