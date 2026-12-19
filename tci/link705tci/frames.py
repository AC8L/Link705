"""TCI's binary audio frames (TCI 2.1, section 3.4).

A frame is a 64-byte header, 16 little-endian uint32:

    receiver, sample_rate, format, codec (0), crc (0), length, type,
    channels, count, reserved[7]

followed by the samples. length counts sample values over all channels
(interleaved when there are two), as the spec counts IQ samples and as
JTDX reads it. count is a packet counter kept per stream.

Samples are handled here as floats in -1.0 .. 1.0 whatever the format on the
wire.
"""
import struct
from dataclasses import dataclass

# Stream types.
IQ_STREAM = 0
RX_AUDIO_STREAM = 1
TX_AUDIO_STREAM = 2
TX_CHRONO = 3
LINEOUT_STREAM = 4

# Sample formats.
INT16 = 0
INT24 = 1
INT32 = 2
FLOAT32 = 3

FORMAT_NAMES = {"int16": INT16, "int24": INT24, "int32": INT32, "float32": FLOAT32}

HEADER = struct.Struct("<16I")
HEADER_SIZE = HEADER.size  # 64

_SIZE = {INT16: 2, INT24: 3, INT32: 4, FLOAT32: 4}
_FULL = {INT16: 32767, INT24: 8388607, INT32: 2147483647}


class FrameError(ValueError):
    """A binary message that is not a TCI frame this server can read."""


@dataclass
class Frame:
    receiver: int
    rate: int
    fmt: int
    length: int
    type: int
    channels: int
    count: int
    samples: list


def _clip(v):
    return 1.0 if v > 1.0 else -1.0 if v < -1.0 else v


def _pack(values, fmt):
    if fmt == FLOAT32:
        return struct.pack(f"<{len(values)}f", *values)
    full = _FULL[fmt]
    ints = [round(_clip(v) * full) for v in values]
    if fmt == INT16:
        return struct.pack(f"<{len(ints)}h", *ints)
    if fmt == INT32:
        return struct.pack(f"<{len(ints)}i", *ints)
    return b"".join(i.to_bytes(3, "little", signed=True) for i in ints)


def _unpack(data, fmt, n):
    if fmt == FLOAT32:
        return list(struct.unpack(f"<{n}f", data[:4 * n]))
    full = _FULL[fmt]
    if fmt == INT16:
        ints = struct.unpack(f"<{n}h", data[:2 * n])
    elif fmt == INT32:
        ints = struct.unpack(f"<{n}i", data[:4 * n])
    else:
        ints = [int.from_bytes(data[3 * i:3 * i + 3], "little", signed=True) for i in range(n)]
    return [i / full for i in ints]


def _header(stream_type, length, fmt, rate, channels, receiver, count):
    return HEADER.pack(receiver, rate, fmt, 0, 0, length, stream_type, channels, count,
                       *([0] * 7))


def encode(stream_type, values, *, fmt, rate, channels, receiver=0, count=0):
    """A frame of the given type carrying values (floats, interleaved if stereo)."""
    if fmt not in _SIZE:
        raise FrameError(f"unknown sample format {fmt}")
    return _header(stream_type, len(values), fmt, rate, channels, receiver, count) + \
        _pack(values, fmt)


def chrono(*, length, fmt, rate, channels, receiver=0, count=0):
    """A TX_CHRONO frame: asks the client for `length` sample values of TX audio."""
    return _header(TX_CHRONO, length, fmt, rate, channels, receiver, count)


def decode(raw):
    """Reads a frame. Takes `length` values, or fewer if the frame carries fewer."""
    if len(raw) < HEADER_SIZE:
        raise FrameError(f"frame of {len(raw)} bytes is shorter than the 64-byte header")
    h = HEADER.unpack_from(raw)
    receiver, rate, fmt, _codec, _crc, length, stream_type, channels, count = h[:9]
    if fmt not in _SIZE:
        raise FrameError(f"unknown sample format {fmt}")
    there = (len(raw) - HEADER_SIZE) // _SIZE[fmt]
    n = min(length, there)
    return Frame(receiver, rate, fmt, length, stream_type, channels, count,
                 _unpack(raw[HEADER_SIZE:], fmt, n))


def channel0(values, channels):
    """The first channel of interleaved samples: what goes to a mono sound card."""
    return list(values[::channels]) if channels > 1 else list(values)


def spread(mono, channels):
    """Mono samples copied into every channel, interleaved."""
    if channels <= 1:
        return list(mono)
    return [v for v in mono for _ in range(channels)]
