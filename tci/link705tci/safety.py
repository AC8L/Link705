"""The transmit watchdog: the radio is never left keyed by the TCI server.

The server tells it when it keys and unkeys the radio and when TX audio
arrives, and asks check() several times a second. check() returns why the
radio must be unkeyed now, or None:

- no TX audio from the client for `silence` seconds while keyed (a client
  that crashed, a Wi-Fi link that dropped without closing the socket); the
  clock starts at the key, so a client that keys and never sends audio is
  unkeyed too;
- keyed for `limit` seconds, audio or not.

A closed WebSocket and the server's own exit unkey the radio in the server
itself; they need no clock.
"""


class Watchdog:
    def __init__(self, *, silence, limit):
        self.silence = silence
        self.limit = limit
        self._keyed_at = None
        self._heard_at = None

    def keyed(self, now):
        self._keyed_at = now
        self._heard_at = now

    def unkeyed(self):
        self._keyed_at = None
        self._heard_at = None

    def audio(self, now):
        if self._keyed_at is not None:
            self._heard_at = now

    def check(self, now):
        if self._keyed_at is None:
            return None
        if now - self._keyed_at >= self.limit:
            return f"keyed for the limit of {self.limit:g} s"
        if now - self._heard_at > self.silence:
            return f"no TX audio for {now - self._heard_at:.1f} s"
        return None
