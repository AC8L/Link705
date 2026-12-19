"""A stand-in for rigctld's TCP socket, speaking its extended protocol.

It has the two socket methods the client uses (sendall and recv). Its
answers are laid out as rigctld 4.6.2 laid them out for the QMX+ on
2026-12-17 (docs/bench-results.md), for example:

    +\\get_freq    ->  get_freq:\\nFrequency: 14078000\\nRPRT 0\\n
    +\\get_mode    ->  get_mode:\\nMode: PKTLSB\\nPassband: 3200\\nRPRT 0\\n
"""


class FakeRigctld:
    def __init__(self, *, freq=14078000, mode="PKTLSB", ptt=0, fail=()):
        self.freq = freq
        self.mode = mode
        self.ptt = ptt
        self.fail = set(fail)      # commands answered RPRT -1
        self.sent = []
        self._out = b""
        self.split_replies = False

    def sendall(self, data):
        for line in data.decode().splitlines():
            if line:
                self.sent.append(line)
                self._do(line)

    def recv(self, n):
        if self.split_replies and len(self._out) > 3:
            n = 3
        out, self._out = self._out[:n], self._out[n:]
        return out

    def _say(self, s):
        self._out += s.encode()

    def _do(self, line):
        assert line.startswith("+\\"), line
        cmd, *args = line[2:].split()
        if cmd in self.fail:
            self._say(f"{cmd}:\nRPRT -1\n")
            return
        if cmd == "get_freq":
            self._say(f"get_freq:\nFrequency: {self.freq}\nRPRT 0\n")
        elif cmd == "get_mode":
            self._say(f"get_mode:\nMode: {self.mode}\nPassband: 3200\nRPRT 0\n")
        elif cmd == "get_ptt":
            self._say(f"get_ptt:\nPTT: {self.ptt}\nRPRT 0\n")
        elif cmd == "set_freq":
            self.freq = int(float(args[0]))
            self._say(f"set_freq: {args[0]}\nRPRT 0\n")
        elif cmd == "set_mode":
            self.mode = args[0]
            self._say(f"set_mode: {' '.join(args)}\nRPRT 0\n")
        elif cmd == "set_ptt":
            self.ptt = int(args[0])
            self._say(f"set_ptt: {args[0]}\nRPRT 0\n")
        else:
            self._say(f"{cmd}:\nRPRT -11\n")
