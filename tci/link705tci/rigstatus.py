"""Whether the radio answers, on record in a small file for the pages.

The programs that hold the radio's CAT port (the TCI server and Varanny's rig
control) note every outcome here. The file is the one TCI_RIG_STATUS names;
its content is one line, `connected` or `disconnected`. The launchers name it,
beside their serving file, and remove it whenever the program does not run.
"""
import os
import threading


class RigStatus:
    """Writes the word to the file at path; with no path it does nothing.

    The file is written whole (a temporary file beside it, then a rename), and
    only when the word changes or the file is not there. note() may be called
    from any thread. A file that cannot be written is logged once and tried
    again at the next note.
    """

    def __init__(self, path, log):
        self.path = path
        self.log = log
        self._lock = threading.Lock()
        self._word = None           # the word in the file, as far as this program wrote it
        self._said = False

    def note(self, answers):
        """answers: whether the radio answered just now."""
        if not self.path:
            return
        word = "connected" if answers else "disconnected"
        with self._lock:
            if word == self._word and os.path.exists(self.path):
                return
            try:
                self._write(word)
                self._word = word
            except OSError as e:
                self._word = None
                if not self._said:
                    self.log.warning("whether the radio answers is not on record: "
                                     "%s cannot be written: %s", self.path, e)
                self._said = True

    def _write(self, word):
        tmp = self.path + ".tmp"
        try:
            with open(tmp, "w") as f:
                f.write(word + "\n")
            os.replace(tmp, self.path)
        except OSError:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
