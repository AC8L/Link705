"""The TCI server end to end, on localhost.

The real WebSocket layer, protocol, watchdog and TX-500MP driver, with the
fake radio (fake_tx500mp) and in-memory audio in place of arecord and aplay.
A small client here speaks WebSocket as a TCI client does.
"""
import asyncio
import logging
import os
import re
import struct
import threading
import time

import pytest

from fake_tx500mp import FakeTX500MP
from link705tci import frames, wsproto
from link705tci.cat_lab599 import Lab599
from link705tci.rigstatus import RigStatus
from link705tci.server import Server, Settings


# In-memory audio

class FakeCapture:
    """Gives blocks of a steady test signal, as arecord would, at real-time pace."""
    started = 0

    def __init__(self):
        self.running = False

    async def start(self):
        FakeCapture.started += 1
        self.running = True

    async def read(self):
        await asyncio.sleep(0.01)
        return [0.25] * 480 if self.running else None

    async def stop(self):
        self.running = False


class FakePlayback:
    def __init__(self, radio=None, stop_delay=0.0, start_delay=0.0):
        self.stop_delay = stop_delay
        self.start_delay = start_delay
        self.samples = []
        self.running = False
        self.failed = False
        self.radio = radio
        self.keyed_at_stop = None

    async def start(self):
        await asyncio.sleep(self.start_delay)   # aplay being started
        self.running = True

    async def write(self, samples):
        self.samples += samples

    async def stop(self):
        await asyncio.sleep(self.stop_delay)    # aplay playing out what it holds
        self.running = False
        if self.radio is not None:
            self.keyed_at_stop = self.radio.tx


# A TCI client

class Client:
    @classmethod
    async def open(cls, port, request=None):
        """Connects and asks for the upgrade, without waiting for the answer."""
        self = cls()
        self.r, self.w = await asyncio.open_connection("127.0.0.1", port)
        key = "dGhlIHNhbXBsZSBub25jZQ=="
        self.w.write(request or (
            "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        self.texts, self.binaries = [], []
        return self

    async def answer(self):
        self.status = (await self.r.readuntil(b"\r\n\r\n")).decode()
        return self.status

    @classmethod
    async def connect(cls, port, request=None):
        self = await cls.open(port, request)
        await self.answer()
        return self

    def send(self, opcode, payload):
        mask = os.urandom(4)
        n = len(payload)
        head = bytes([0x80 | opcode])
        if n < 126:
            head += bytes([0x80 | n])
        elif n < 65536:
            head += bytes([0xFE]) + struct.pack(">H", n)
        else:
            head += bytes([0xFF]) + struct.pack(">Q", n)
        self.w.write(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def text(self, s):
        self.send(wsproto.TEXT, s.encode())

    async def frame(self, timeout=2.0):
        async def one():
            b0, b1 = await self.r.readexactly(2)
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", await self.r.readexactly(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", await self.r.readexactly(8))[0]
            return b0 & 0x0F, await self.r.readexactly(n)
        return await asyncio.wait_for(one(), timeout)

    async def until_text(self, want, timeout=3.0):
        """Reads frames until a text line equal to want (or for which want(line) is true)."""
        loop = asyncio.get_running_loop()
        end = loop.time() + timeout
        while True:
            op, data = await self.frame(max(0.01, end - loop.time()))
            if op == wsproto.TEXT:
                line = data.decode()
                self.texts.append(line)
                if (want(line) if callable(want) else line == want):
                    return line
            elif op == wsproto.BINARY:
                self.binaries.append(frames.decode(data))

    async def until_binary(self, stream_type, timeout=3.0):
        loop = asyncio.get_running_loop()
        end = loop.time() + timeout
        while True:
            op, data = await self.frame(max(0.01, end - loop.time()))
            if op == wsproto.BINARY:
                f = frames.decode(data)
                if f.type == stream_type:
                    return f
            elif op == wsproto.TEXT:
                self.texts.append(data.decode())

    async def close(self):
        self.w.close()
        try:
            await self.w.wait_closed()
        except (ConnectionError, OSError):
            pass


# The server under test

class Bench:
    def __init__(self, radio, server, playbacks):
        self.radio, self.server, self.playbacks = radio, server, playbacks

    @property
    def port(self):
        return self.server.port


@pytest.fixture
def bench():
    def make(**kw):
        radio = kw.pop("radio", None) or FakeTX500MP(mode=6)
        playbacks = []
        stop_delay = kw.pop("stop_delay", 0.0)
        start_delay = kw.pop("start_delay", 0.0)

        def new_playback():
            p = FakePlayback(radio, stop_delay, start_delay)
            playbacks.append(p)
            return p
        settings = Settings(host="127.0.0.1", port=0, program="esdr",
                            device="Lab599 TX-500MP", vfo_limits=(100000, 56000000),
                            silence=kw.pop("silence", 0.3), max_tx=kw.pop("max_tx", 30.0),
                            poll=kw.pop("poll", 0.1), tx_lead=kw.pop("tx_lead", 0.0),
                            busy_wait=kw.pop("busy_wait", 0.3),
                            idle_poll=kw.pop("idle_poll", 5.0))
        driver = Lab599(radio, timeout=0.05)
        driver._dig = True
        server = Server(settings, driver, capture=FakeCapture, playback=new_playback,
                        rig_status=kw.pop("rig_status", None))
        return Bench(radio, server, playbacks)
    return make


def run(coro):
    return asyncio.run(asyncio.wait_for(coro, 20))


async def until_unkeyed(radio, timeout=1.0):
    """True once the radio is in receive. It is when the echo of trx:0,false
    comes, unless the audio took longer to play out than the echo waits."""
    loop = asyncio.get_running_loop()
    end = loop.time() + timeout
    while radio.tx and loop.time() < end:
        await asyncio.sleep(0.02)
    return not radio.tx


def test_a_client_gets_the_greeting_ending_in_ready_and_start(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        assert c.status.startswith("HTTP/1.1 101")
        await c.until_text("ready;")
        await c.until_text("start;")
        assert "protocol:esdr,2.1;" in c.texts
        assert "vfo:0,0,7074000;" in c.texts and "modulation:0,digu;" in c.texts
        await c.close()
        await b.server.close()
    run(go())


def test_a_frequency_from_the_client_reaches_the_radio_and_is_echoed(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("vfo:0,0,14074000;")
        await c.until_text("vfo:0,0,14074000;")
        assert b.radio.freq == 14074000
        await c.close()
        await b.server.close()
    run(go())


def test_cw_is_refused_and_never_reaches_the_radio(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("modulation:0,cw;")
        await c.until_text("modulation:0,digu;")
        assert b.radio.mode == 6
        assert not any(w.startswith(("MD3", "MD7")) for w in b.radio.writes)
        await c.close()
        await b.server.close()
    run(go())


def test_a_change_made_on_the_radio_is_told_to_the_client(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        b.radio.freq = 10136000
        await c.until_text("vfo:0,0,10136000;")
        await c.close()
        await b.server.close()
    run(go())


def test_a_device_name_given_as_a_function_is_asked_at_every_connection(bench):
    """The card's name may change while the server runs (the Bridge page)."""
    async def go():
        b = bench()
        names = ["link705-one", "link705-two"]
        b.server.settings.device = lambda: names.pop(0)
        await b.server.start()
        for want in ("device:link705-one;", "device:link705-two;"):
            c = await Client.connect(b.port)
            await c.until_text(want)
            await c.close()
            await asyncio.sleep(0.1)
        await b.server.close()
    run(go())


def slow_radio(b, seconds):
    """The radio takes `seconds` to answer the read made when a client connects."""
    status = b.server.cat.status

    def slow():
        time.sleep(seconds)
        return status()
    b.server.cat.status = slow


def test_the_other_half_of_a_connection_made_twice_gets_no_503(bench):
    """A program on a Mac or an iPhone that connects to the card by name opens
    the card's IPv6 and IPv4 addresses side by side and keeps the first that
    answers. A 503 on the other one, before the first is answered, makes it
    give up both (RadioMail, 2026-12-23)."""
    async def go():
        b = bench(busy_wait=2.0)
        slow_radio(b, 0.3)
        await b.server.start()
        b.server.allow = lambda ip: True
        v6 = await Client.open(b.port)
        first = v6.w.get_extra_info("sockname")[1]
        b.server.host_of = lambda peer: "fe80::1" if peer[1] == first else "192.168.8.126"
        await asyncio.sleep(0.1)                 # the radio is still being read
        v4 = await Client.open(b.port)
        assert (await v6.answer()).startswith("HTTP/1.1 101")
        with pytest.raises(asyncio.TimeoutError):
            await asyncio.wait_for(v4.r.read(1), 0.5)    # nothing said to the other
        await v4.close()                         # the program drops the one it did not keep
        await v6.until_text("start;")
        v6.text("vfo:0,0,14074000;")
        await v6.until_text("vfo:0,0,14074000;")
        await v6.close()
        await b.server.close()
    run(go())


def test_a_second_client_that_waited_gets_in_when_the_first_has_left(bench):
    async def go():
        b = bench(busy_wait=0.5)
        await b.server.start()
        c1 = await Client.connect(b.port)
        await c1.until_text("start;")
        first = c1.w.get_extra_info("sockname")[1]
        b.server.allow = lambda ip: True
        b.server.host_of = lambda peer: peer[0] if peer[1] == first else "192.168.1.50"
        c2 = await Client.open(b.port)
        await asyncio.sleep(0.1)
        await c1.close()
        assert (await c2.answer()).startswith("HTTP/1.1 101")
        await c2.until_text("start;")
        await c2.close()
        await b.server.close()
    run(go())


def test_a_client_on_another_host_is_refused_while_one_is_connected(bench):
    async def go():
        b = bench()
        await b.server.start()
        c1 = await Client.connect(b.port)
        await c1.until_text("start;")
        first = c1.w.get_extra_info("sockname")[1]
        b.server.allow = lambda ip: True
        # every connection but the first comes from another machine
        b.server.host_of = lambda peer: peer[0] if peer[1] == first else "192.168.1.50"
        c2 = await Client.connect(b.port)
        assert c2.status.startswith("HTTP/1.1 503")
        c1.text("vfo:0,0,14074000;")
        await c1.until_text("vfo:0,0,14074000;")   # the first keeps its session
        b.server.host_of = lambda peer: peer[0]
        await c2.close()
        await c1.close()
        await asyncio.sleep(0.2)
        c3 = await Client.connect(b.port)
        assert c3.status.startswith("HTTP/1.1 101")
        await c3.close()
        await b.server.close()
    run(go())


def test_a_new_connection_from_the_same_host_takes_over_and_unkeys_the_old(bench):
    # JTDX opens its next connection before it closes the last one (Test CAT,
    # the settings dialog); refusing it left JTDX with no session at all.
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c1 = await Client.connect(b.port)
        await c1.until_text("start;")
        c1.text("trx:0,true;")
        await c1.until_text("trx:0,true;")
        assert b.radio.tx
        c2 = await Client.connect(b.port)
        assert c2.status.startswith("HTTP/1.1 101")
        assert not b.radio.tx                      # unkeyed before the new one is served
        await c2.until_text("start;")
        with pytest.raises((asyncio.IncompleteReadError, ConnectionError)):
            while True:                            # the old connection is closed
                await c1.frame(1.0)
        c2.text("vfo:0,0,14074000;")
        await c2.until_text("vfo:0,0,14074000;")   # and the new one is the session
        await c1.close()
        await c2.close()
        await b.server.close()
    run(go())


def test_a_request_that_is_not_websocket_gets_400(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port, request=b"GET / HTTP/1.1\r\nHost: x\r\n\r\n")
        assert c.status.startswith("HTTP/1.1 400")
        await c.close()
        await b.server.close()
    run(go())


def test_receive_audio_comes_in_the_clients_format_and_block_size(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("audio_stream_sample_type:int16;audio_stream_channels:1;"
               "audio_stream_samples:960;audio_start:0;")
        await c.until_text("audio_start:0;")
        f = await c.until_binary(frames.RX_AUDIO_STREAM)
        assert (f.fmt, f.channels, f.length, f.rate) == (frames.INT16, 1, 960, 48000)
        assert f.samples[0] == pytest.approx(0.25, abs=1e-4)
        await c.close()
        await b.server.close()
    run(go())


def test_stereo_receive_audio_carries_the_sample_in_both_channels(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("audio_start:0;")
        f = await c.until_binary(frames.RX_AUDIO_STREAM)
        assert (f.fmt, f.channels, f.length) == (frames.FLOAT32, 2, 2048)
        assert f.samples[:4] == pytest.approx([0.25] * 4)
        await c.close()
        await b.server.close()
    run(go())


def test_transmit_keys_the_radio_sends_chrono_and_plays_the_clients_audio(bench):
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("audio_start:0;trx:0,true,tci;")
        await c.until_text("trx:0,true;")
        assert b.radio.tx
        chrono = await c.until_binary(frames.TX_CHRONO)
        assert chrono.length == 2048 and chrono.channels == 2
        tone = [0.5, 0.0] * 1024           # stereo: left 0.5, right 0
        c.send(wsproto.BINARY, frames.encode(frames.TX_AUDIO_STREAM, tone, fmt=frames.FLOAT32,
                                             rate=48000, channels=2))
        await asyncio.sleep(0.2)
        played = b.playbacks[-1].samples
        assert len(played) == 1024 and played[0] == pytest.approx(0.5)
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        assert await until_unkeyed(b.radio)
        await c.close()
        await b.server.close()
    run(go())


def test_transmit_asks_for_the_lead_at_once_then_keeps_pace(bench):
    async def go():
        b = bench(silence=5.0, tx_lead=0.2)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_binary(frames.TX_CHRONO)
        loop = asyncio.get_running_loop()
        end = loop.time() + 0.05
        n = 1
        while loop.time() < end:
            try:
                op, data = await c.frame(max(0.001, end - loop.time()))
            except asyncio.TimeoutError:
                break
            if op == wsproto.BINARY and frames.decode(data).type == frames.TX_CHRONO:
                n += 1
        # 0.2 s of 1024-sample blocks is 10 frames; without a lead, 3 at most in 50 ms
        assert n >= 10
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        await c.close()
        await b.server.close()
    run(go())


def test_when_the_client_unkeys_the_audio_in_hand_plays_out_before_the_radio_unkeys(bench):
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        assert await until_unkeyed(b.radio)
        assert b.playbacks[-1].keyed_at_stop is True
        await c.close()
        await b.server.close()
    run(go())


def test_the_unkey_echo_comes_when_the_radio_is_back_in_receive(bench, caplog):
    # RadioMail takes the echo of trx:0,false as "the radio is in receive": it
    # starts listening on it, and takes a request for transmit audio that
    # comes after it as a radio stuck keyed ("still keyed, un-keying it").
    async def go():
        b = bench(silence=5.0, stop_delay=0.3)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        assert not b.radio.tx and b.playbacks[-1].keyed_at_stop is True
        await c.close()
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    assert not any("not yet unkeyed" in r.getMessage() for r in caplog.records)


def test_the_unkey_echo_waits_no_longer_for_the_radio_than_jtdx_allows(bench, caplog):
    # JTDX waits 1 s for the trx echo, then counts the rig as failed and
    # starts its connection again (TCITransceiver::do_ptt). The echo is sent
    # 0.7 s after the request when the audio has not played out by then.
    async def go():
        b = bench(silence=5.0, stop_delay=1.5, poll=0.1)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        loop = asyncio.get_running_loop()
        t0 = loop.time()
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;", timeout=3)
        assert 0.65 <= loop.time() - t0 < 0.95
        assert b.radio.tx
        # while the audio plays out the radio is still keyed: the poll must
        # not tell the client so
        with pytest.raises(asyncio.TimeoutError):
            await c.until_text("trx:0,true;", timeout=1.0)
        for _ in range(20):
            if not b.radio.tx:
                break
            await asyncio.sleep(0.05)
        assert not b.radio.tx and b.playbacks[-1].keyed_at_stop is True
        await c.close()
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    said = [r.getMessage() for r in caplog.records if "not yet unkeyed" in r.getMessage()]
    assert len(said) == 1 and "trx:0,false told after 0.7 s, the radio not yet unkeyed" in said[0], said


def test_commands_after_an_unkey_in_the_same_message_are_carried_out_before_it(bench):
    # The unkey takes its time (the play-out). A command to the radio and a
    # key that follow it in the same message must not run beside it: the key
    # would start a second playback that the unkey then drops without
    # stopping it.
    async def go():
        b = bench(silence=5.0, stop_delay=0.3)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        c.text("trx:0,false;vfo:0,0,7075000;trx:0,true;")
        await c.until_text("vfo:0,0,7075000;")
        assert await until_unkeyed(b.radio)
        await asyncio.sleep(0.2)
        assert len(b.playbacks) == 1 and b.playbacks[0].running is False
        assert b.radio.freq == 7075000
        await c.close()
        await b.server.close()
    run(go())


def test_a_client_that_goes_away_while_the_audio_plays_out_leaves_the_radio_unkeyed(bench):
    async def go():
        b = bench(silence=5.0, stop_delay=1.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        await c.close()                  # during the play-out
        await asyncio.sleep(2.0)
        assert not b.radio.tx
        await b.server.close()
    run(go())


def test_an_unkey_cut_off_by_the_client_leaving_still_stops_the_audio(bench, caplog):
    # On the bench: JTDX left during a transmission, the silence watchdog's
    # unkey was cancelled with the watchdog when the session ended, and the
    # aplay it was to stop held the sound card from then on.
    async def go():
        b = bench(silence=0.3)
        slow = b.server.cat.unkey

        def slow_unkey():
            import time
            time.sleep(0.5)
            slow()
        b.server.cat.unkey = slow_unkey
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        await asyncio.sleep(0.5)          # the watchdog's unkey has begun
        await c.close()
        await asyncio.sleep(1.5)
        assert not b.radio.tx
        assert b.playbacks[-1].running is False
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    assert any("unkeyed" in r.getMessage() for r in caplog.records)


def test_a_safety_unkey_unkeys_the_radio_before_the_audio_stops(bench):
    async def go():
        b = bench(silence=0.3)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        await c.until_text("trx:0,false;", timeout=3)
        assert b.playbacks[-1].keyed_at_stop is False
        await c.close()
        await b.server.close()
    run(go())


def unkey_line_after(bench, caplog, sent, stop_delay=0.0):
    """The server's line for one transmission in which the client sent `sent`
    (lists of stereo float samples, one per audio frame)."""
    async def go():
        b = bench(silence=5.0, stop_delay=stop_delay)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_binary(frames.TX_CHRONO)
        for samples in sent:
            c.send(wsproto.BINARY, frames.encode(frames.TX_AUDIO_STREAM, samples,
                                                 fmt=frames.FLOAT32, rate=48000, channels=2))
        await asyncio.sleep(0.1)
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        await c.close()
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    return next(r.getMessage() for r in caplog.records if "unkeyed" in r.getMessage())


def test_the_unkey_line_gives_the_level_of_the_audio_the_client_sent(bench, caplog):
    """How loud a program's transmit audio is decides the radio's power: half of
    full scale all the way is a peak and an average of -6 dBFS."""
    line = unkey_line_after(bench, caplog, [[0.5, 0.0] * 1024, [-0.5, 0.0] * 1024])
    assert "2048 samples" in line
    assert "peak -6.0 dBFS, average -6.0 dBFS, 0 samples at full scale" in line


def test_the_level_is_taken_before_clipping_and_counts_what_is_at_full_scale(bench, caplog):
    line = unkey_line_after(bench, caplog, [[1.0, 0.0, -2.0, 0.0] + [0.0, 0.0] * 1022])
    assert "peak 6.0 dBFS" in line and "2 samples at full scale" in line


def test_the_level_of_silence_and_of_no_audio_at_all(bench, caplog):
    assert unkey_line_after(bench, caplog, [[0.0, 0.0] * 1024]).endswith("1024 samples, silence")
    caplog.clear()
    assert unkey_line_after(bench, caplog, []).endswith("0 samples, no level")


def test_the_unkey_line_says_how_long_after_the_request_the_radio_was_unkeyed(bench, caplog):
    """The radio stays keyed while the sound card plays out what it holds
    (0.4 s here) after a program ends a transmission. The line gives that
    time, from the client's trx:0,false to the radio's RX."""
    line = unkey_line_after(bench, caplog, [[0.5, 0.0] * 1024], stop_delay=0.4)
    m = re.search(r"after \d+\.\d s, (\d+\.\d\d) s after the request: ", line)
    assert m, line
    assert 0.4 <= float(m.group(1)) < 0.9


def test_a_safety_unkey_has_no_request_to_count_from(bench, caplog):
    async def go():
        b = bench(silence=0.3)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,false;", timeout=3)
        await c.close()
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    line = next(r.getMessage() for r in caplog.records if "unkeyed" in r.getMessage())
    assert "after the request" not in line and re.search(r"after \d+\.\d s: ", line), line


def test_the_unkey_line_counts_what_the_transmission_carried(bench, caplog):
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_binary(frames.TX_CHRONO)
        c.send(wsproto.BINARY, frames.encode(frames.TX_AUDIO_STREAM, [0.1, 0.0] * 1024,
                                             fmt=frames.FLOAT32, rate=48000, channels=2))
        await asyncio.sleep(0.1)
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        await c.close()
        await b.server.close()
    caplog.set_level("INFO")
    run(go())
    line = next(r.getMessage() for r in caplog.records if "unkeyed" in r.getMessage())
    assert "1 audio frames" in line and "1024 samples" in line and "chrono" in line


def test_transmit_audio_is_read_with_the_agreed_channels_not_the_frame_header(bench):
    # JTDX never fills in the channels field of its TX_AUDIO_STREAM frames:
    # it holds whatever the reused buffer held before.
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_binary(frames.TX_CHRONO)
        c.send(wsproto.BINARY, frames.encode(frames.TX_AUDIO_STREAM, [0.5, 0.0] * 1024,
                                             fmt=frames.FLOAT32, rate=48000, channels=7))
        await asyncio.sleep(0.1)
        played = b.playbacks[-1].samples
        assert len(played) == 1024 and all(v == pytest.approx(0.5) for v in played)
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        await c.close()
        await b.server.close()
    run(go())


def test_no_transmit_audio_unkeys_the_radio(bench):
    async def go():
        b = bench(silence=0.3)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        assert b.radio.tx
        await c.until_text("trx:0,false;", timeout=3)
        assert not b.radio.tx
        await c.close()
        await b.server.close()
    run(go())


def test_the_key_down_limit_unkeys_with_audio_flowing(bench):
    async def go():
        b = bench(silence=5.0, max_tx=0.5)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        audio = frames.encode(frames.TX_AUDIO_STREAM, [0.1] * 200, fmt=frames.FLOAT32,
                              rate=48000, channels=2)

        async def feed():
            while True:
                c.send(wsproto.BINARY, audio)
                await asyncio.sleep(0.05)
        t = asyncio.ensure_future(feed())
        await c.until_text("trx:0,false;", timeout=3)
        t.cancel()
        assert not b.radio.tx
        await c.close()
        await b.server.close()
    run(go())


def test_a_client_that_goes_away_while_transmitting_leaves_the_radio_unkeyed(bench):
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        assert b.radio.tx
        await c.close()
        for _ in range(50):
            if not b.radio.tx:
                break
            await asyncio.sleep(0.05)
        assert not b.radio.tx and b.radio.writes[-1] == "RX;"
        await b.server.close()
    run(go())


def test_closing_the_server_while_transmitting_unkeys(bench):
    async def go():
        b = bench(silence=5.0)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        await b.server.close()
        assert not b.radio.tx
        await c.close()
    run(go())


def test_ping_is_answered_with_pong(bench):
    async def go():
        b = bench()
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.send(wsproto.PING, b"hi")
        while True:
            op, data = await c.frame()
            if op == wsproto.PONG:
                assert data == b"hi"
                break
        await c.close()
        await b.server.close()
    run(go())


def test_a_radio_that_does_not_answer_at_connect_closes_the_client(bench):
    async def go():
        b = bench(radio=FakeTX500MP(silent=True))
        await b.server.start()
        c = await Client.connect(b.port)
        assert c.status.startswith("HTTP/1.1 503")
        await c.close()
        await b.server.close()
    run(go())


# Only the local network

@pytest.mark.parametrize("ip,ok", [("192.168.1.13", True), ("10.42.0.5", True),
                                   ("172.16.4.4", True), ("127.0.0.1", True),
                                   ("100.101.102.103", True),          # Tailscale
                                   ("169.254.9.9", True), ("fe80::1", True), ("::1", True),
                                   ("fd7a:115c:a1e0::1", True),        # Tailscale IPv6
                                   ("8.8.8.8", False), ("2001:4860::8888", False),
                                   ("100.128.0.1", False), ("not an address", False)])
def test_local_addresses(ip, ok):
    from link705tci.server import is_local_address
    assert is_local_address(ip) is ok


def test_a_client_from_outside_the_local_network_is_refused(bench):
    async def go():
        b = bench()
        b.server.allow = lambda ip: False
        await b.server.start()
        c = await Client.connect(b.port)
        assert c.status.startswith("HTTP/1.1 403")
        assert not any(w == "IF;" for w in b.radio.writes)   # the radio was not even read
        await c.close()
        await b.server.close()
    run(go())


# On the same link as the card: a home network's global IPv6 prefix

ROUTE = """Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT
wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0
wlan0\t0001A8C0\t00000000\t0001\t0\t0\t600\t00FFFFFF\t0\t0\t0
"""
IF_INET6 = """2600404020de25001c964392e043ca35 03 40 00 00 wlan0
fe80000000000000ba27ebfffe123456 03 40 20 80 wlan0
00000000000000000000000000000001 01 80 10 80 lo
"""


def test_card_networks_from_the_kernels_tables():
    from link705tci.server import card_networks
    nets = {str(n) for n in card_networks(ROUTE, IF_INET6)}
    assert "192.168.1.0/24" in nets
    assert "2600:4040:20de:2500::/64" in nets
    assert "0.0.0.0/0" not in nets          # the default route is not a link


@pytest.mark.parametrize("ip,ok", [("2600:4040:20de:2500:aaaa::1", True),
                                   ("2600:4040:20de:2501::1", False),
                                   ("8.8.8.8", False)])
def test_an_address_on_the_cards_own_links_is_local(ip, ok):
    from link705tci.server import card_networks, is_local_address
    assert is_local_address(ip, card_networks(ROUTE, IF_INET6)) is ok


# The receive filter (rx_filter_band): RadioMail asks for a band before a
# session and puts the former one back after it. The TX-500MP has four
# filters; the answer is always the band of the one in use.

def with_client(bench, body, **kw):
    """Runs body(b, c) with a client connected to a started server."""
    async def go():
        b = bench(**kw)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        await body(b, c)
        await c.close()
        await b.server.close()
    run(go())


def test_the_greeting_gives_the_receive_filter_in_use(bench):
    async def body(b, c):
        assert "rx_filter_band:0,220,3200;" in c.texts
    with_client(bench, body)


def test_a_set_selects_a_filter_and_answers_with_its_band(bench, caplog):
    async def body(b, c):
        c.text("rx_filter_band:0,800,2200;")
        await c.until_text("rx_filter_band:0,270,2250;")
        assert b.radio.fl == "10"
    caplog.set_level("INFO")
    with_client(bench, body)
    assert any("800 to 2200 Hz asked, 270 to 2250 Hz in use" in r.getMessage()
               for r in caplog.records)


def test_a_read_asks_the_radio_each_time(bench):
    async def body(b, c):
        b.radio.fl = "20"                    # changed on the radio's own panel
        c.text("rx_filter_band:0;")
        await c.until_text("rx_filter_band:0,350,1500;")
    with_client(bench, body)


def test_a_change_of_mode_by_the_client_is_followed_by_that_mode_s_band(bench):
    async def body(b, c):
        c.text("modulation:0,usb;")
        await c.until_text("modulation:0,usb;")
        await c.until_text("rx_filter_band:0,270,3260;")
    with_client(bench, body)


def test_a_change_of_mode_on_the_radio_is_followed_by_that_mode_s_band(bench):
    async def body(b, c):
        b.radio.mode = 1
        await c.until_text("modulation:0,lsb;")      # no band is known for LSB
        b.radio.mode = 2
        await c.until_text("modulation:0,usb;")
        await c.until_text("rx_filter_band:0,270,3260;")
        assert "rx_filter_band:0,220,3200;" in c.texts and len(
            [t for t in c.texts if t.startswith("rx_filter_band")]) == 2
    with_client(bench, body)


def test_a_radio_that_does_not_answer_fl_is_served_without_a_filter(bench):
    async def body(b, c):
        assert not any(t.startswith("rx_filter_band") for t in c.texts)
        c.text("rx_filter_band:0,800,2200;")
        c.text("rx_filter_band:0;")
        c.text("trx:0;")
        await c.until_text("trx:0,false;")           # still served
        assert not any(t.startswith("rx_filter_band") for t in c.texts)
    with_client(bench, body, radio=FakeTX500MP(mode=6, rejects={"FL"}))


class WithoutFilter:
    """A CAT back end with no receive filter of its own (Hamlib's)."""
    def __init__(self, cat):
        self._cat = cat

    def __getattr__(self, name):
        if name in ("filter_band", "set_filter_band"):
            raise AttributeError(name)
        return getattr(self._cat, name)


def test_a_back_end_without_filters_answers_nothing_about_them(bench):
    async def go():
        b = bench()
        b.server.cat = WithoutFilter(b.server.cat)
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        c.text("rx_filter_band:0,800,2200;")
        c.text("rx_filter_band:0;")
        c.text("trx:0;")
        await c.until_text("trx:0,false;")
        assert not any(t.startswith("rx_filter_band") for t in c.texts)
        assert b.radio.fl == "00"
        await c.close()
        await b.server.close()
    run(go())


# A status read that a command of the program has overtaken. The radio is
# read every `poll` seconds and a read takes a while. What a read brought
# that was taken before a command was carried out is not a change on the
# radio, and the program is not told it (2026-12-28, RadioMail on a TX-500MP:
# "key refused" for one call in thirty, and a receive filter chosen from the
# filters of the mode just left).

def hold_status(b):
    """The radio's next status read is taken at once and handed over only
    when release is set: a read that was under way when a command came."""
    taken, release = threading.Event(), threading.Event()
    status = b.server.cat.status

    def held():
        st = status()
        taken.set()
        release.wait(5)
        return st
    b.server.cat.status = held
    return taken, release


def test_a_status_read_under_way_does_not_undo_a_frequency_the_client_set(bench):
    async def body(b, c):
        taken, release = hold_status(b)
        assert await asyncio.to_thread(taken.wait, 2)
        n = len(c.texts)
        c.text("vfo:0,0,14074000;")
        await asyncio.sleep(0.1)             # the command is in and waits for the port
        release.set()
        await c.until_text("vfo:0,0,14074000;")
        with pytest.raises(asyncio.TimeoutError):
            await c.until_text("vfo:0,0,7074000;", timeout=0.4)
        assert "vfo:0,0,7074000;" not in c.texts[n:]
        assert b.radio.freq == 14074000
    with_client(bench, body)


def test_a_filter_asked_with_a_new_mode_is_chosen_from_that_mode_s_filters(bench):
    async def body(b, c):
        taken, release = hold_status(b)
        assert await asyncio.to_thread(taken.wait, 2)
        n = len(c.texts)
        c.text("modulation:0,usb;")
        c.text("rx_filter_band:0,1100,1900;")
        await asyncio.sleep(0.1)
        release.set()
        await c.until_text(lambda line: line.startswith("rx_filter_band") and line != "rx_filter_band:0,270,3260;")
        assert c.texts[-1] == "rx_filter_band:0,350,2400;"       # USB's, not DIG's 270 to 2250
        assert b.radio.mode == 2 and b.radio.fl == "30"
        assert "modulation:0,digu;" not in c.texts[n:]
    with_client(bench, body)


def test_a_status_read_while_the_transmit_audio_starts_does_not_say_receive(bench):
    async def body(b, c):
        n = len(c.texts)
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        with pytest.raises(asyncio.TimeoutError):
            await c.until_text("trx:0,false;", timeout=0.3)
        assert "trx:0,false;" not in c.texts[n:]
        assert b.radio.tx
        c.text("trx:0,false;")
        await c.until_text("trx:0,false;")
        assert await until_unkeyed(b.radio)
    with_client(bench, body, start_delay=0.3, poll=0.05, silence=5.0)


# Whether the radio answers, on record: every status read says so, and while
# no client is connected the server reads the status by itself.

@pytest.fixture
def status_file(tmp_path):
    return tmp_path / "rig-status"


def status_to(path):
    return RigStatus(str(path), logging.getLogger("link705-tci"))


async def until(cond, timeout=2.0):
    loop = asyncio.get_running_loop()
    end = loop.time() + timeout
    while not cond() and loop.time() < end:
        await asyncio.sleep(0.01)
    return cond()


def says(path, word):
    return lambda: path.exists() and path.read_text() == word + "\n"


def reads(radio):
    return radio.writes.count("IF;")


def test_with_no_client_the_radio_is_read_and_each_change_is_noted_and_said_once(
        bench, status_file, caplog):
    caplog.set_level(logging.INFO)

    async def go():
        b = bench(idle_poll=0.02, rig_status=status_to(status_file))
        await b.server.start()
        assert await until(says(status_file, "connected"))
        b.radio.silent = True
        assert await until(says(status_file, "disconnected"))
        n = reads(b.radio)
        assert await until(lambda: reads(b.radio) >= n + 3)
        b.radio.silent = False
        assert await until(says(status_file, "connected"))
        n = reads(b.radio)
        assert await until(lambda: reads(b.radio) >= n + 3)
        await b.server.close()
        assert set(b.radio.writes) == {"IF;"}       # a status read and nothing else
    run(go())
    said = [r.getMessage() for r in caplog.records if "answer" in r.getMessage()]
    assert said == ["the radio does not answer: no reply to 'IF;' in 0.05 s",
                    "the radio answers again"]


def test_a_port_that_fails_is_a_radio_that_does_not_answer(bench, status_file, caplog):
    async def go():
        b = bench(idle_poll=0.02, rig_status=status_to(status_file))
        status = b.server.cat.status

        def gone():
            raise OSError("Input/output error")
        b.server.cat.status = gone
        await b.server.start()
        assert await until(says(status_file, "disconnected"))
        b.server.cat.status = status
        assert await until(says(status_file, "connected"))
        await b.server.close()
    run(go())


def test_the_radio_is_not_read_for_the_record_while_a_client_is_connected(bench, status_file):
    async def go():
        b = bench(idle_poll=0.02, poll=30.0, rig_status=status_to(status_file))
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        n = reads(b.radio)
        await asyncio.sleep(0.3)
        assert reads(b.radio) == n
        c.text("trx:0,true;")
        await c.until_text("trx:0,true;")
        assert await until(lambda: b.radio.tx)
        sent = len(b.radio.writes)
        await asyncio.sleep(0.15)
        assert b.radio.tx and len(b.radio.writes) == sent
        await c.close()
        assert await until(lambda: reads(b.radio) > n)      # and again once it has gone
        assert not b.radio.tx
        await b.server.close()
    run(go())


def test_a_read_that_waited_for_the_port_is_dropped_when_a_client_has_come(bench):
    async def go():
        b = bench(idle_poll=0.02)
        await b.server.start()
        b.server._cat_lock.acquire()
        await asyncio.sleep(0.1)                # the server's own read waits for the port
        b.server._busy = True
        b.server._cat_lock.release()
        await asyncio.sleep(0.1)
        assert reads(b.radio) == 0
        b.server._busy = False
        await b.server.close()
    run(go())


def test_the_reads_of_a_session_are_noted(bench, status_file):
    async def go():
        b = bench(poll=0.03, rig_status=status_to(status_file))
        await b.server.start()
        c = await Client.connect(b.port)
        await c.until_text("start;")
        assert says(status_file, "connected")()             # the read at the connection
        b.radio.silent = True
        assert await until(says(status_file, "disconnected"))
        b.radio.silent = False
        assert await until(says(status_file, "connected"))
        await c.close()
        await b.server.close()
    run(go())


def test_a_client_refused_because_the_radio_does_not_answer_is_noted(bench, status_file):
    async def go():
        b = bench(radio=FakeTX500MP(silent=True), rig_status=status_to(status_file))
        await b.server.start()
        c = await Client.connect(b.port)
        assert c.status.startswith("HTTP/1.1 503")
        assert says(status_file, "disconnected")()
        await c.close()
        await b.server.close()
    run(go())


@pytest.mark.parametrize("under_way", [False, True])
def test_the_radio_is_not_read_after_close_and_no_task_is_left(bench, under_way):
    async def go():
        b = bench(idle_poll=0.02)
        await b.server.start()
        assert await until(lambda: reads(b.radio) >= 1)
        if under_way:
            b.server._cat_lock.acquire()
            await asyncio.sleep(0.1)            # a read waits for the port
        await b.server.close()
        n = reads(b.radio)
        if under_way:
            b.server._cat_lock.release()
        await asyncio.sleep(0.1)
        assert reads(b.radio) == n
        assert asyncio.all_tasks() == {asyncio.current_task()}
    asyncio.run(go())


def test_the_radio_is_read_every_five_seconds_unless_set_otherwise():
    assert Settings(host="", port=0, program="", device="", vfo_limits=(0, 1)).idle_poll == 5.0


def test_an_answer_that_breaks_the_read_does_not_end_the_reads(bench, status_file, caplog):
    caplog.set_level(logging.INFO)

    async def go():
        b = bench(idle_poll=0.02, rig_status=status_to(status_file))
        status, calls = b.server.cat.status, []

        def broken():
            calls.append(1)
            return int(float("inf"))
        await b.server.start()
        assert await until(says(status_file, "connected"))
        b.server.cat.status = broken
        assert await until(says(status_file, "disconnected"))
        assert await until(lambda: len(calls) >= 3)
        b.server.cat.status = status
        assert await until(says(status_file, "connected"))
        await b.server.close()
    run(go())
    said = [r.getMessage() for r in caplog.records if "answer" in r.getMessage()]
    assert len(said) == 2 and "OverflowError" in said[0] and said[1] == "the radio answers again"
