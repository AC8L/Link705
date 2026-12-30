"""The Hamlib back end: rigctld, started by the unit on localhost, drives the radio.

rigctld is spoken to in its extended protocol: each command starts with
"+\\", and each answer is the command's name, "Key: value" lines, and a last
line "RPRT n" where 0 is success (as rigctld 4.6.2 answered on the bench,
docs/bench-results.md). TCI's mode names map to Hamlib's, with the radio's
default passband (0). CW in any form is never sent.

The two data modes are the radio profile's to name (HAMLIB_DIGU and
HAMLIB_DIGL): Hamlib's PKTUSB and PKTLSB by default, but on the QMX+
(model 2057, Hamlib 4.6.2) PKTLSB is the radio's FT8 mode (it sends MD6;)
and PKTUSB sends MD9;, where the radio gave no decodable signal (bench,
2026-12-17). A data mode named None is not offered.

With ptt=False (the PTT method NONE: VOX, or keyed by hand) rigctld is never
asked for PTT nor told it; `tx` is what key() and unkey() last set.

The connection is anything with sendall(bytes) and recv(n) (a socket with a
timeout); recv returning b"" means rigctld closed it.
"""
from .catbase import CatError, ModeBlocked, Status  # noqa: F401 (part of this module's API)

VOICE = {"am": "AM", "lsb": "LSB", "usb": "USB", "nfm": "FM"}
DATA_CHOICES = ("PKTUSB", "PKTLSB", "USB", "LSB")
_MAX_ANSWER = 4096


def mode_maps(digu="PKTUSB", digl="PKTLSB"):
    """TCI to Hamlib and back, and the TCI modes offered, in that order.

    A data mode wins the read back over a voice mode of the same Hamlib name:
    a radio whose digital mode is USB reads back as digu.
    """
    to = dict(VOICE)
    if digl:
        to["digl"] = digl
    if digu:
        to["digu"] = digu
    back = {v: k for k, v in VOICE.items()}
    back.update({v: k for k, v in to.items() if k in ("digl", "digu")})
    return to, back, tuple(to)


class Rigctl:
    def __init__(self, conn, digu="PKTUSB", digl="PKTLSB", ptt=True):
        self.conn = conn
        self.ptt = ptt
        self._keyed = False          # used only without PTT
        self._buf = b""
        self._to, self._from, self.modes = mode_maps(digu, digl)

    def _command(self, text):
        self.conn.sendall(f"+\\{text}\n".encode("ascii"))
        fields = {}
        while True:
            line = self._line(text)
            if line.startswith("RPRT "):
                code = line[5:].strip()
                if code != "0":
                    raise CatError(f"rigctld answered {text!r} with RPRT {code}")
                return fields
            key, sep, value = line.partition(":")
            if sep and value.strip():
                fields[key.strip()] = value.strip()

    def _line(self, text):
        while b"\n" not in self._buf:
            more = self.conn.recv(1024)
            if not more:
                raise CatError(f"rigctld closed the connection during {text!r}")
            self._buf += more
            if len(self._buf) > _MAX_ANSWER:
                raise CatError(f"rigctld's answer to {text!r} is too long")
        line, _, self._buf = self._buf.partition(b"\n")
        return line.decode("ascii", "replace")

    def status(self):
        try:
            freq = int(float(self._command("get_freq")["Frequency"]))
            hamlib = self._command("get_mode")["Mode"]
            tx = self._command("get_ptt")["PTT"] != "0" if self.ptt else self._keyed
        except (KeyError, ValueError) as e:
            raise CatError(f"rigctld's answer is not understood: {e}") from e
        return Status(freq=freq, tx=tx, mode=self._from.get(hamlib, hamlib.lower()))

    def set_frequency(self, hz):
        self._command(f"set_freq {int(hz)}")

    def set_mode(self, name):
        hamlib = self._to.get(name.lower())
        if hamlib is None:
            raise ModeBlocked(f"mode {name!r} is not selected through Hamlib")
        self._command(f"set_mode {hamlib} 0")

    def key(self):
        if self.ptt:
            self._command("set_ptt 1")
        self._keyed = True

    def unkey(self):
        if self.ptt:
            self._command("set_ptt 0")
        self._keyed = False


class RigctlLink:
    """A Rigctl over a connection made on first use, and made again after rigctld went away.

    connect() returns a new connection (a socket). A call that fails because
    of the connection raises CatError and drops it; the next call connects
    again, so a rigctld that the unit restarted is found again.
    """

    def __init__(self, connect, digu="PKTUSB", digl="PKTLSB", ptt=True):
        self.connect = connect
        self._rig = None
        self._data = (digu, digl, ptt)
        self.modes = mode_maps(digu, digl)[2]

    def _call(self, name, *args):
        if self._rig is None:
            try:
                self._rig = Rigctl(self.connect(), *self._data)
            except OSError as e:
                raise CatError(f"cannot reach rigctld: {e}") from e
        try:
            return getattr(self._rig, name)(*args)
        except ModeBlocked:
            raise
        except (CatError, OSError) as e:
            if isinstance(e, OSError) or "closed" in str(e):
                self._drop()
            raise e if isinstance(e, CatError) else CatError(f"rigctld: {e}") from e

    def _drop(self):
        conn = self._rig.conn if self._rig else None
        self._rig = None
        if conn is not None and hasattr(conn, "close"):
            try:
                conn.close()
            except OSError:
                pass

    def status(self):
        return self._call("status")

    def set_frequency(self, hz):
        return self._call("set_frequency", hz)

    def set_mode(self, name):
        return self._call("set_mode", name)

    def key(self):
        return self._call("key")

    def unkey(self):
        return self._call("unkey")
