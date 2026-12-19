"""The card side of the audio: arecord and aplay at 48 kHz, 16-bit, mono.

Conversions between the sound card's 16-bit samples and the floats the
protocol uses, the block size the client asked for, and the two child
processes. In these tests a small Python program stands in for arecord and
aplay, so the pipes are real.
"""
import asyncio
import struct
import sys

import pytest

from link705tci import audio


def test_s16_to_floats():
    raw = struct.pack("<3h", 0, 16384, -32768)
    assert audio.s16_to_floats(raw) == pytest.approx([0.0, 0.5, -1.0])


def test_floats_to_s16_clips():
    assert struct.unpack("<4h", audio.floats_to_s16([0.0, 0.5, 1.5, -1.5])) == \
        (0, 16384, 32767, -32768)


def test_round_trip_keeps_16_bit_resolution():
    vals = [i / 1000 - 0.5 for i in range(1000)]
    assert audio.s16_to_floats(audio.floats_to_s16(vals)) == pytest.approx(vals, abs=1 / 32767)


def test_chunker_gives_whole_blocks_and_keeps_the_rest():
    c = audio.Chunker(4)
    assert c.add([1, 2, 3]) == []
    assert c.add([4, 5, 6, 7, 8, 9]) == [[1, 2, 3, 4], [5, 6, 7, 8]]
    assert c.add([10, 11, 12]) == [[9, 10, 11, 12]]


def test_chunker_size_can_change_between_adds():
    c = audio.Chunker(4)
    c.add([1, 2])
    c.size = 2
    assert c.add([3]) == [[1, 2]]


def test_argv_of_arecord_and_aplay():
    assert audio.arecord_argv("plughw:CARD=Transceiver,DEV=0") == [
        "arecord", "-q", "-D", "plughw:CARD=Transceiver,DEV=0", "-t", "raw",
        "-f", "S16_LE", "-r", "48000", "-c", "1"]
    a = audio.aplay_argv("plughw:CARD=Device,DEV=0", lead_ms=300)
    assert a[:4] == ["aplay", "-q", "-D", "plughw:CARD=Device,DEV=0"]
    assert "S16_LE" in a and "48000" in a


def test_aplay_holds_twice_the_lead_and_starts_once_the_lead_is_in():
    a = audio.aplay_argv("plughw:CARD=Device,DEV=0", lead_ms=300)
    assert "--buffer-time=600000" in a and "--start-delay=300000" in a


FAKE_ARECORD = [sys.executable, "-c",
                "import sys,struct;sys.stdout.buffer.write(struct.pack('<4h',0,16384,-16384,0));"
                "sys.stdout.flush()"]


def test_capture_reads_samples_from_the_child():
    async def run():
        cap = audio.Capture(FAKE_ARECORD)
        await cap.start()
        got = []
        while len(got) < 4:
            block = await cap.read()
            if block is None:
                break
            got += block
        await cap.stop()
        return got
    assert asyncio.run(run()) == pytest.approx([0.0, 0.5, -0.5, 0.0])


def test_capture_read_says_none_when_the_child_ends():
    async def run():
        cap = audio.Capture([sys.executable, "-c", "pass"])
        await cap.start()
        r = await cap.read()
        await cap.stop()
        return r
    assert asyncio.run(run()) is None


def test_playback_writes_s16_to_the_child(tmp_path):
    out = tmp_path / "played.raw"
    argv = [sys.executable, "-c",
            f"import sys;open({str(out)!r},'wb').write(sys.stdin.buffer.read())"]

    async def run():
        play = audio.Playback(argv)
        await play.start()
        await play.write([0.0, 0.5, -0.5])
        await play.stop()
    asyncio.run(run())
    assert struct.unpack("<3h", out.read_bytes()) == (0, 16384, -16384)


def test_playback_write_after_the_child_died_is_not_an_exception():
    async def run():
        play = audio.Playback([sys.executable, "-c", "pass"])
        await play.start()
        await asyncio.sleep(0.3)
        await play.write([0.1] * 1000)
        await play.stop()
        return play.failed
    assert asyncio.run(run())


def test_stop_ends_a_child_that_runs_forever():
    async def run():
        cap = audio.Capture([sys.executable, "-c", "import time; time.sleep(60)"])
        await cap.start()
        await asyncio.wait_for(cap.stop(), 5)
        return cap.proc.returncode
    assert asyncio.run(run()) is not None
