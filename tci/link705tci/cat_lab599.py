"""CAT driver for the Lab599 TX-500MP in its Kenwood TS-2000 protocol.

It does what qFT8's TX-500MP entry does, from the facts measured on the
bench (docs/bench-results.md):

- ID; answers ID019; in TS-2000 protocol and ID505; in LAB599 protocol.
- MD6; selects DIG, and a frequency set (FA) keeps it. In TS-2000 protocol
  MD; and the mode digit of IF; say 2 for USB and DIG alike, so the driver
  remembers that it set DIG and reports DIG while the radio says 2. Once the
  radio reports any other mode it has left DIG, and 2 means USB again.
- TX; keys and RX; unkeys.
- MD3; (CW) and MD7; (CW-R) are never written, whatever asks for them: the
  radio transmits continuously in those modes. This is checked at the port,
  as internal/cat does.

- FL; answers FLab;: a the receive filter (0 to 3), b the transmit filter
  (0 or 1); FLab; sets them (Lab599's CAT document, page 3; it works in
  TS-2000 protocol too). The filters are chosen by number only. What each
  passes was measured (docs/bench-results.md, 2026-12-28) and differs by
  mode: FILTERS has the modes that were measured, DIG and USB.

The port is anything with write(bytes) and read(n) that returns b"" when
nothing comes in its read timeout (pyserial's Serial). Opening it, with DTR
and RTS held low, is the caller's job.
"""
import time

from .catbase import CatError, ModeBlocked, Status  # noqa: F401 (part of this module's API)

TS2000_DIGITS = {"lsb": 1, "usb": 2, "nfm": 4, "am": 5, "digu": 6}
_NAMES = {1: "lsb", 2: "usb", 3: "cw", 4: "nfm", 5: "am", 6: "digu", 7: "cwr"}
# What each receive filter passes, in Hz of audio, 6 dB down, by filter number.
FILTERS = {
    "digu": ((220, 3200), (270, 2250), (350, 1500), (530, 980)),
    "usb": ((270, 3260), (320, 3010), (320, 2710), (350, 2400)),
}
_BLOCKED = {"MD3", "MD7"}
_MAX_REPLY = 256
_DRAIN_MAX = 1024


def choose_filter(bands, low, high):
    """The number of the narrowest filter that holds low to high; the widest
    when none does."""
    def width(i):
        return bands[i][1] - bands[i][0]
    holding = [i for i, (lo, hi) in enumerate(bands) if lo <= low and high <= hi]
    return min(holding, key=width) if holding else max(range(len(bands)), key=width)


class Lab599:
    modes = ("am", "lsb", "usb", "nfm", "digu")

    def __init__(self, port, timeout=0.5):
        self.port = port
        self.timeout = timeout
        self._dig = False  # the driver selected DIG and the radio has not left it since

    # The port.

    def send(self, cmd):
        if not cmd.endswith(";"):
            raise CatError(f"command {cmd!r} does not end in ';'")
        if any(part in _BLOCKED for part in cmd.split(";")):
            raise ModeBlocked(f"not sending {cmd!r}: CW and CW-R are never selected")
        self.port.write(cmd.encode("ascii"))

    def _drain(self):
        got = 0
        while got < _DRAIN_MAX:
            b = self.port.read(64)
            if not b:
                return
            got += len(b)

    def query(self, cmd):
        self._drain()
        self.send(cmd)
        reply = b""
        deadline = time.monotonic() + self.timeout
        while time.monotonic() < deadline:
            b = self.port.read(64)
            if b:
                reply = (reply + b)[:_MAX_REPLY]
                i = reply.find(b";")
                if i >= 0:
                    s = reply[:i + 1].decode("ascii", "replace")
                    if s == "?;":
                        raise CatError(f"the radio rejected {cmd!r}")
                    return s
        raise CatError(f"no reply to {cmd!r} in {self.timeout:g} s")

    # The radio.

    def identify(self):
        r = self.query("ID;")
        if r not in ("ID019;", "ID505;"):
            raise CatError(f"not a TX-500MP: ID; answered {r!r}")
        return r[2:5]

    def set_frequency(self, hz):
        if not 0 < hz <= 99_999_999_999:
            raise CatError(f"frequency {hz} Hz does not fit 11 digits")
        self.send(f"FA{hz:011d};")
        r = self.query("FA;")
        if r != f"FA{hz:011d};":
            raise CatError(f"set {hz} Hz but the radio answered {r!r}")

    def set_mode(self, name):
        digit = TS2000_DIGITS.get(name.lower())
        if digit is None:
            raise ModeBlocked(f"mode {name!r} is not selected on the TX-500MP")
        self.send(f"MD{digit};")
        self._dig = digit == 6

    def status(self):
        r = self.query("IF;")
        if len(r) != 38 or not r.startswith("IF") or not r[2:13].isdigit() \
                or r[28] not in "01" or not r[29].isdigit():
            raise CatError(f"malformed IF reply {r!r}")
        digit = int(r[29])
        if digit not in (2, 6):
            self._dig = False
        if digit == 6 or (digit == 2 and self._dig):
            mode = "digu"
        else:
            mode = _NAMES.get(digit, f"mode{digit}")
        return Status(freq=int(r[2:13]), tx=r[28] == "1", mode=mode)

    # The receive filter.

    def _filters(self):
        """The receive filter's number and the transmit filter's digit."""
        r = self.query("FL;")
        if len(r) != 5 or not r.startswith("FL") or r[2] not in "0123" or r[3] not in "01":
            raise CatError(f"FL; answered {r!r}")
        return int(r[2]), r[3]

    def filter_band(self, mode):
        """(low, high) in Hz that the receive filter in use passes in this
        mode; None for a mode whose filters were not measured."""
        bands = FILTERS.get(mode.lower())
        return None if bands is None else bands[self._filters()[0]]

    def set_filter_band(self, mode, low, high):
        """Selects the narrowest receive filter that holds low to high (the
        widest when none does) and returns what it passes; None, with nothing
        set, for a mode whose filters were not measured."""
        bands = FILTERS.get(mode.lower())
        if bands is None:
            return None
        want = choose_filter(bands, low, high)
        now, tx = self._filters()
        if now != want:
            self.send(f"FL{want}{tx};")
            now, _ = self._filters()
            if now != want:
                raise CatError(f"set receive filter {want} but the radio answered {now}")
        return bands[want]

    def key(self):
        self.send("TX;")

    def unkey(self):
        self.send("RX;")
