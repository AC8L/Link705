"""The part of WebSocket (RFC 6455) a TCI server needs, with the standard library.

- read_key() checks a client's opening request (GET, Upgrade: websocket,
  version 13, a key) and returns its key; handshake_response() is the 101
  answer; refusal() a plain HTTP answer for a client that is not let in.
- frame() makes the server's frames: never masked, never fragmented.
- Reader takes the bytes read from a client and returns whole messages as
  (opcode, payload): client frames must be masked; fragments are joined;
  control frames (close, ping, pong) are returned as they come, also
  between the fragments of a message.

No extension (compression) is offered, so none is accepted.
"""
import base64
import hashlib
import struct

CONTINUATION, TEXT, BINARY, CLOSE, PING, PONG = 0x0, 0x1, 0x2, 0x8, 0x9, 0xA
_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MAX_REQUEST = 8192


class HandshakeError(ValueError):
    """A request that is not a WebSocket upgrade this server accepts."""


class ProtocolError(ValueError):
    """Bytes from a client that break the WebSocket rules this server keeps."""


def accept_key(key):
    return base64.b64encode(hashlib.sha1((key + _GUID).encode()).digest()).decode()


def read_key(raw):
    """The client's Sec-WebSocket-Key, from its whole request (up to the blank line)."""
    try:
        text = raw.decode("latin-1")
    except UnicodeDecodeError as e:
        raise HandshakeError("request is not text") from e
    lines = text.split("\r\n")
    parts = lines[0].split(" ")
    if len(parts) != 3 or parts[0] != "GET" or not parts[2].startswith("HTTP/1.1"):
        raise HandshakeError(f"not a GET request: {lines[0]!r}")
    headers = {}
    for line in lines[1:]:
        name, sep, value = line.partition(":")
        if sep:
            headers[name.strip().lower()] = value.strip()
    if headers.get("upgrade", "").lower() != "websocket":
        raise HandshakeError("no Upgrade: websocket")
    if "upgrade" not in [t.strip().lower() for t in headers.get("connection", "").split(",")]:
        raise HandshakeError("no Connection: Upgrade")
    if headers.get("sec-websocket-version") != "13":
        raise HandshakeError("WebSocket version is not 13")
    key = headers.get("sec-websocket-key", "")
    if not key:
        raise HandshakeError("no Sec-WebSocket-Key")
    return key


def handshake_response(key):
    return ("HTTP/1.1 101 Switching Protocols\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Accept: {accept_key(key)}\r\n\r\n").encode()


def refusal(status, text):
    reason = {400: "Bad Request", 403: "Forbidden", 503: "Service Unavailable"}.get(status, "Error")
    body = text.encode()
    return (f"HTTP/1.1 {status} {reason}\r\nContent-Type: text/plain\r\n"
            f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n").encode() + body


def frame(opcode, payload):
    n = len(payload)
    if n < 126:
        head = struct.pack(">BB", 0x80 | opcode, n)
    elif n < 65536:
        head = struct.pack(">BBH", 0x80 | opcode, 126, n)
    else:
        head = struct.pack(">BBQ", 0x80 | opcode, 127, n)
    return head + payload


def _unmask(payload, mask):
    # XOR four bytes at a time through int arithmetic: fast enough for audio.
    n = len(payload)
    m = int.from_bytes((mask * (n // 4 + 1))[:n], "big")
    return (int.from_bytes(payload, "big") ^ m).to_bytes(n, "big") if n else b""


class Reader:
    def __init__(self, limit=1 << 20):
        self.limit = limit
        self._buf = b""
        self._parts = None      # (opcode, [payloads]) of a fragmented message
        self._size = 0

    def feed(self, data):
        self._buf += data
        out = []
        while True:
            got = self._one()
            if got is None:
                return out
            out += got

    def _one(self):
        b = self._buf
        if len(b) < 2:
            return None
        fin, opcode = b[0] & 0x80, b[0] & 0x0F
        if b[0] & 0x70:
            raise ProtocolError("reserved bits set (no extension was agreed)")
        if not b[1] & 0x80:
            raise ProtocolError("a client frame is not masked")
        n, pos = b[1] & 0x7F, 2
        if n == 126:
            if len(b) < 4:
                return None
            n, pos = struct.unpack_from(">H", b, 2)[0], 4
        elif n == 127:
            if len(b) < 10:
                return None
            n, pos = struct.unpack_from(">Q", b, 2)[0], 10
        if n > self.limit:
            raise ProtocolError(f"frame of {n} bytes is over the limit of {self.limit}")
        if len(b) < pos + 4 + n:
            return None
        payload = _unmask(b[pos + 4:pos + 4 + n], b[pos:pos + 4])
        self._buf = b[pos + 4 + n:]
        if opcode >= 0x8:
            if not fin or n > 125:
                raise ProtocolError("a control frame is fragmented or too long")
            return [(opcode, payload)]
        if opcode == CONTINUATION:
            if self._parts is None:
                raise ProtocolError("a continuation frame with no message to continue")
        else:
            if self._parts is not None:
                raise ProtocolError("a new message before the last one was finished")
            if opcode not in (TEXT, BINARY):
                raise ProtocolError(f"unknown opcode {opcode}")
            self._parts, self._size = (opcode, []), 0
        self._size += n
        if self._size > self.limit:
            raise ProtocolError(f"message over the limit of {self.limit} bytes")
        self._parts[1].append(payload)
        if not fin:
            return []
        opcode, parts = self._parts
        self._parts = None
        return [(opcode, b"".join(parts))]
