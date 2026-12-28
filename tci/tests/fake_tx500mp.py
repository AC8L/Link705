"""A stand-in for the TX-500MP's CAT port, as measured on the bench.

It has the two methods the driver uses (write and read, as pyserial's Serial
has them: read returns b"" when nothing comes). It answers the TS-2000
commands the bench saw: ID; FA; MD; IF; PT; FL; and the sets FAn; MDn; FLnn; TX; RX;.
In TS-2000 protocol (ID019) the radio answers MD2 in DIG, as it did on
2026-12-17; with lab599=True it says ID505 and reads DIG back as 6 (not
measured: the radio stays in TS-2000 mode). Every write is kept in writes.
"""


class FakeTX500MP:
    def __init__(self, *, freq=7074000, mode=2, lab599=False, silent=False, rejects=()):
        self.freq = freq
        self.mode = mode
        self.tx = False
        self.fl = "00"          # receive filter 0 to 3, transmit filter 0 or 1
        self.lab599 = lab599
        self.silent = silent
        self.rejects = set(rejects)
        self.writes = []
        self._out = b""
        self.noise = b""

    def write(self, data):
        self.writes.append(data.decode())
        for cmd in data.decode().split(";"):
            if cmd:
                self._do(cmd)
        return len(data)

    def read(self, n=1):
        if self.noise:
            out, self.noise = self.noise[:n], self.noise[n:]
            return out
        out, self._out = self._out[:n], self._out[n:]
        return out

    def _say(self, s):
        if not self.silent:
            self._out += s.encode()

    def _do(self, cmd):
        if cmd[:2] in self.rejects:
            self._say("?;")
            return
        shown = 2 if self.mode == 6 and not self.lab599 else self.mode
        if cmd == "ID":
            self._say("ID505;" if self.lab599 else "ID019;")
        elif cmd == "FA":
            self._say(f"FA{self.freq:011d};")
        elif cmd.startswith("FA"):
            self.freq = int(cmd[2:])
        elif cmd == "MD":
            self._say(f"MD{shown};")
        elif cmd.startswith("MD"):
            self.mode = int(cmd[2:])
        elif cmd == "IF":
            self._say(f"IF{self.freq:011d}     +000000000{int(self.tx)}{shown}0000000;")
        elif cmd == "FL":
            self._say(f"FL{self.fl};")
        elif cmd.startswith("FL"):
            self.fl = cmd[2:]
        elif cmd == "PT":
            self._say(f"PT{int(self.tx)};")
        elif cmd == "TX":
            self.tx = True
        elif cmd == "RX":
            self.tx = False
