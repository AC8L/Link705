"""The binary audio frames of TCI 2.1 (spec section 3.4).

A frame is a 64-byte header of 16 little-endian uint32 (receiver,
sample_rate, format, codec, crc, length, type, channels, count, 7 reserved),
then the samples. length counts sample values over all channels: JTDX's
Data_Stream calls it the "number of floats in the data field", and the spec
counts IQ samples the same way (complex samples = length / channels).
"""
import struct

import pytest

from link705tci import frames


def header(frame):
    return struct.unpack("<16I", frame[:64])


def test_rx_audio_float32_header_and_samples():
    frame = frames.encode(frames.RX_AUDIO_STREAM, [0.5, -0.25], fmt=frames.FLOAT32,
                          rate=48000, channels=1, count=7)
    h = header(frame)
    assert h[:9] == (0, 48000, frames.FLOAT32, 0, 0, 2, frames.RX_AUDIO_STREAM, 1, 7)
    assert h[9:] == (0,) * 7
    assert struct.unpack("<2f", frame[64:]) == (0.5, -0.25)


def test_stream_type_and_format_numbers_are_the_specs():
    assert (frames.IQ_STREAM, frames.RX_AUDIO_STREAM, frames.TX_AUDIO_STREAM,
            frames.TX_CHRONO, frames.LINEOUT_STREAM) == (0, 1, 2, 3, 4)
    assert (frames.INT16, frames.INT24, frames.INT32, frames.FLOAT32) == (0, 1, 2, 3)


@pytest.mark.parametrize("fmt,size", [(frames.INT16, 2), (frames.INT24, 3),
                                      (frames.INT32, 4), (frames.FLOAT32, 4)])
def test_each_format_round_trips_within_its_resolution(fmt, size):
    values = [0.0, 0.5, -0.5, 0.999, -1.0]
    frame = frames.encode(frames.RX_AUDIO_STREAM, values, fmt=fmt, rate=48000, channels=1)
    assert len(frame) == 64 + size * len(values)
    got = frames.decode(frame)
    assert got.length == len(values)
    assert got.samples == pytest.approx(values, abs=1 / 32767)


def test_values_beyond_full_scale_are_clipped_for_integer_formats():
    frame = frames.encode(frames.RX_AUDIO_STREAM, [1.5, -1.5], fmt=frames.INT16,
                          rate=48000, channels=1)
    assert struct.unpack("<2h", frame[64:]) == (32767, -32767)


def test_tx_chrono_carries_a_length_and_no_samples():
    frame = frames.chrono(length=2048, fmt=frames.FLOAT32, rate=48000, channels=2, count=3)
    h = header(frame)
    assert len(frame) == 64
    assert h[5] == 2048 and h[6] == frames.TX_CHRONO and h[7] == 2 and h[8] == 3


def test_decode_reads_the_header_fields():
    frame = frames.encode(frames.TX_AUDIO_STREAM, [0.1] * 4, fmt=frames.FLOAT32,
                          rate=24000, channels=2, receiver=1, count=9)
    got = frames.decode(frame)
    assert (got.receiver, got.rate, got.fmt, got.type, got.channels, got.count) == \
        (1, 24000, frames.FLOAT32, frames.TX_AUDIO_STREAM, 2, 9)


def test_decode_takes_length_values_when_the_frame_carries_more():
    # JTDX's TX audio frame carries length * 2 floats of data but only the
    # first `length` are its samples.
    raw = bytearray(frames.encode(frames.TX_AUDIO_STREAM, [0.1, 0.2, 0.3, 0.4],
                                  fmt=frames.FLOAT32, rate=48000, channels=2))
    raw[20:24] = struct.pack("<I", 2)
    got = frames.decode(bytes(raw))
    assert got.samples == pytest.approx([0.1, 0.2])


def test_decode_takes_what_is_there_when_length_claims_more():
    raw = bytearray(frames.encode(frames.TX_AUDIO_STREAM, [0.1, 0.2],
                                  fmt=frames.FLOAT32, rate=48000, channels=1))
    raw[20:24] = struct.pack("<I", 1000)
    assert frames.decode(bytes(raw)).samples == pytest.approx([0.1, 0.2])


@pytest.mark.parametrize("raw", [b"", b"\x00" * 63])
def test_decode_refuses_a_frame_shorter_than_the_header(raw):
    with pytest.raises(frames.FrameError):
        frames.decode(raw)


def test_decode_refuses_an_unknown_format():
    raw = bytearray(frames.chrono(length=0, fmt=frames.FLOAT32, rate=48000, channels=1))
    raw[8:12] = struct.pack("<I", 9)
    with pytest.raises(frames.FrameError):
        frames.decode(bytes(raw))


def test_mono_channel_of_interleaved_stereo():
    assert frames.channel0([0.1, 0.9, 0.2, 0.8], channels=2) == [0.1, 0.2]
    assert frames.channel0([0.1, 0.2], channels=1) == [0.1, 0.2]


def test_mono_to_interleaved_stereo_duplicates_each_sample():
    assert frames.spread([0.1, 0.2], channels=2) == [0.1, 0.1, 0.2, 0.2]
    assert frames.spread([0.1, 0.2], channels=1) == [0.1, 0.2]
