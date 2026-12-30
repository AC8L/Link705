"""Asks the station, its pages and the TCI server, for the tests in a container.

  probe.py station               the JSON of GET /station; tries for up to 30 s
  probe.py page PATH             the status, then the body
  probe.py post PATH KEY=VALUE...
                                 a form as a browser sends it from the pages: the
                                 status, then the body, of the page it leads to
  probe.py listens PORT [DIR]    the addresses that listen on PORT, one a line, from
                                 DIR/tcp and DIR/tcp6 (/proc/net); nothing when none
  probe.py greeting PORT         TCI's lines up to "ready;"

The pages are on 127.0.0.1, port PROBE_PORT, else 8705. Run it with python3 -I;
it needs the standard library only. Exit 0, or 1 with what it met.
"""
import base64
import hashlib
import http.client
import os
import socket
import struct
import sys
import time
import urllib.parse

PORT = int(os.environ.get("PROBE_PORT", "8705"))
HOST = "localhost:%d" % PORT
STATION_LIMIT = 30              # seconds
PAGE_LIMIT = 30
GREETING_LIMIT = 10
REDIRECTS = (302, 303)
LISTEN = "0A"
WEBSOCKET = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


class Met(Exception):
    """What was found in place of what was asked for."""


def ask(method, path, limit, form=None):
    """The status, the body and where it leads to."""
    headers = {"Host": HOST}
    body = None
    if form is not None:
        body = urllib.parse.urlencode(form)
        headers.update({"Origin": "http://" + HOST,
                        "Content-Type": "application/x-www-form-urlencoded"})
    conn = http.client.HTTPConnection("127.0.0.1", PORT, timeout=limit)
    try:
        conn.request(method, path, body, headers)
        answer = conn.getresponse()
        text = answer.read().decode("utf-8", "replace")
        return answer.status, text, answer.getheader("Location", "")
    finally:
        conn.close()


def station():
    until = time.monotonic() + STATION_LIMIT
    while True:
        try:
            # The port is held while the station starts, and answers later.
            status, text, _ = ask("GET", "/station", max(1, until - time.monotonic()))
            if status == 200:
                print(text.strip())
                return
            met = "GET /station: status %d" % status
        except (OSError, http.client.HTTPException) as e:
            met = "GET /station: %s" % (e or type(e).__name__)
        if time.monotonic() >= until:
            raise Met(met)
        time.sleep(0.5)


def show(status, text):
    print(status)
    print(text)


def page(path):
    show(*ask("GET", path, PAGE_LIMIT)[:2])


def post(path, *fields):
    status, text, to = ask("POST", path, PAGE_LIMIT, [tuple(f.split("=", 1)) for f in fields])
    if status in REDIRECTS:
        where = urllib.parse.urlsplit(to)
        if where.netloc not in ("", HOST):
            raise Met("the form leads to %s" % to)
        status, text, _ = ask("GET", where.path, PAGE_LIMIT)
    show(status, text)


def address(digits):
    """An address of /proc/net: words of 32 bits in the machine's own order."""
    raw = b"".join(struct.pack("=I", int(digits[i:i + 8], 16)) for i in range(0, len(digits), 8))
    return socket.inet_ntop(socket.AF_INET if len(raw) == 4 else socket.AF_INET6, raw)


def listens(port, folder="/proc/net"):
    found = []
    for name in ("tcp", "tcp6"):
        path = os.path.join(folder, name)
        if name == "tcp6" and not os.path.exists(path):
            continue            # a computer without IPv6
        with open(path) as f:
            rows = [line.split() for line in f.readlines()[1:]]
        for row in rows:
            digits, _, number = row[1].partition(":")
            if row[3] == LISTEN and int(number, 16) == int(port):
                found.append(address(digits))
    for a in sorted(set(found)):
        print(a)


class Socket:
    """One WebSocket of a server on this computer, for reading."""

    def __init__(self, port):
        self.until = time.monotonic() + GREETING_LIMIT
        self.conn = socket.create_connection(("127.0.0.1", port), GREETING_LIMIT)
        self.kept = b""
        key = base64.b64encode(os.urandom(16))
        self.conn.sendall(b"GET / HTTP/1.1\r\nHost: localhost:%d\r\nUpgrade: websocket\r\n"
                          b"Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\n"
                          b"Sec-WebSocket-Version: 13\r\n\r\n" % (port, key))
        while b"\r\n\r\n" not in self.kept:
            self._more()
        head, self.kept = self.kept.split(b"\r\n\r\n", 1)
        lines = head.split(b"\r\n")
        fields = {k.strip().lower(): v.strip() for k, _, v in (l.partition(b":") for l in lines[1:])}
        proof = base64.b64encode(hashlib.sha1(key + WEBSOCKET).digest())
        if lines[0].split()[1:2] != [b"101"] or fields.get(b"sec-websocket-accept") != proof:
            raise Met("no WebSocket: %s" % lines[0].decode("latin-1"))

    def _more(self):
        self.conn.settimeout(max(0.1, self.until - time.monotonic()))
        data = self.conn.recv(65536)
        if not data or time.monotonic() > self.until:
            raise Met("the server ended, or said too little in %d s" % GREETING_LIMIT)
        self.kept += data

    def _take(self, n):
        while len(self.kept) < n:
            self._more()
        data, self.kept = self.kept[:n], self.kept[n:]
        return data

    def frame(self):
        """Its kind and its data. A server's frames are not masked."""
        first, second = self._take(2)
        n = second & 0x7F
        if n == 126:
            n, = struct.unpack(">H", self._take(2))
        elif n == 127:
            n, = struct.unpack(">Q", self._take(8))
        return first & 0x0F, self._take(n)


def greeting(port):
    ws = Socket(int(port))
    text, kind = "", 0
    while True:
        opcode, data = ws.frame()
        if opcode == 8:
            raise Met("the server closed before ready;")
        if opcode > 8:
            continue
        kind = opcode or kind   # 0 goes on with the frame before
        if kind != 1:
            continue
        text += data.decode("utf-8", "replace")
        while ";" in text:
            line, text = text.split(";", 1)
            print(line.strip() + ";")
            if line.strip() == "ready":
                return


COMMANDS = {"station": station, "page": page, "post": post, "listens": listens,
            "greeting": greeting}


def main(args):
    if not args or args[0] not in COMMANDS:
        print("probe: there are %s" % ", ".join(COMMANDS), file=sys.stderr)
        return 1
    try:
        COMMANDS[args[0]](*args[1:])
    except (Met, OSError, http.client.HTTPException, ValueError, TypeError) as e:
        print("probe %s: %s" % (" ".join(args), e or type(e).__name__), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
