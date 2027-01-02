"""The TCI server: one client at a time, the radio, and the audio between them.

Server listens for WebSocket connections and lets one client in at a time
(a second that stays gets HTTP 503 after `busy_wait`). On a connection it reads the radio first (a radio
that does not answer is a 503 too), then sends TCI's greeting, and runs a
Session:

- the client's text commands go through Protocol; its actions are run on the
  radio; what changed is sent back;
- the radio is read every `poll` seconds while not transmitting, and changes
  made on the radio are sent to the client; a read that a command of the
  client has overtaken is dropped;
- with audio started, receive audio from the capture (arecord) goes out in
  the client's format and block size, except while transmitting;
- while transmitting, TX_CHRONO frames ask the client for audio at the
  pace of the sound card, and the audio it sends goes to the playback
  (aplay); the watchdog unkeys the radio when that audio stops or the
  key-down limit passes;
- when the client goes away, for whatever reason, and when the server is
  closed, a keyed radio is unkeyed.

Every status read is noted in the RigStatus given: whether the radio answers.
While no client is connected the server reads the status by itself, every
`idle_poll` seconds, so that the record stays true.

The CAT driver blocks, so its calls run in a thread, one at a time, under a
threading lock: a task cancelled while it waits for the radio cannot let a
second call onto the serial port.
"""
import asyncio
import ipaddress
import logging
import math
import os
import threading
import time
from dataclasses import dataclass

from . import frames, wsproto
from .catbase import CatError
from .protocol import Key, Protocol, ReadFilter, SetFilter, SetFrequency, SetMode, Unkey
from .rigstatus import RigStatus
from .safety import Watchdog

log = logging.getLogger("link705-tci")

RATE = 48000
_REQUEST_TIMEOUT = 10


_TAILSCALE = (ipaddress.ip_network("100.64.0.0/10"), ipaddress.ip_network("fd7a:115c:a1e0::/48"))


def card_networks(route_text, inet6_text):
    """The networks on the card's own links, from /proc/net/route and /proc/net/if_inet6.

    A home network may give every device a global IPv6 address: a client on
    the same link is still local, whatever its address looks like.
    """
    nets = []
    for line in route_text.splitlines()[1:]:
        f = line.split()
        if len(f) < 8:
            continue
        try:
            dest = ipaddress.IPv4Address(int(f[1], 16).to_bytes(4, "little"))
            mask = ipaddress.IPv4Address(int(f[7], 16).to_bytes(4, "little"))
        except ValueError:
            continue
        if int(mask) == 0:
            continue                    # the default route is not a link
        try:
            nets.append(ipaddress.ip_network(f"{dest}/{mask}", strict=False))
        except ValueError:
            continue
    for line in inet6_text.splitlines():
        f = line.split()
        if len(f) < 6 or len(f[0]) != 32:
            continue
        try:
            addr = ipaddress.IPv6Address(int(f[0], 16))
            plen = int(f[2], 16)
        except ValueError:
            continue
        if 0 < plen < 128:
            nets.append(ipaddress.ip_network(f"{addr}/{plen}", strict=False))
    return nets


def file_networks(path):
    """The networks of a file, one a line, as 192.168.1.0/24 or 2001:db8::/64.

    A line that is no network, or is a default route (/0), is skipped. A file
    that cannot be read gives none.
    """
    try:
        with open(path, errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return []
    nets = []
    for line in lines:
        if "/" not in line:
            continue                    # an address alone is not a network
        try:
            net = ipaddress.ip_network(line.strip(), strict=False)
        except ValueError:
            continue
        if net.prefixlen > 0:
            nets.append(net)
    return nets


def read_card_networks():
    """The card's networks, or those of the file LINK705_NETWORKS names when it
    is set (a computer's: it takes the place of /proc/net)."""
    path = os.environ.get("LINK705_NETWORKS")
    if path is not None:
        return file_networks(path)
    texts = []
    for path in ("/proc/net/route", "/proc/net/if_inet6"):
        try:
            with open(path) as f:
                texts.append(f.read())
        except OSError:
            texts.append("")
    return card_networks(*texts)


def is_local_address(ip, networks=()):
    """A client address on the card's own links, private, loopback, link-local or Tailscale.

    TCI has no password: anyone who reaches the port can key the
    transmitter, so the server lets in only these, as the qFT8 bridge does
    with --local-only.
    """
    try:
        a = ipaddress.ip_address(ip.split("%")[0])
    except ValueError:
        return False
    if getattr(a, "ipv4_mapped", None):
        a = a.ipv4_mapped
    if any(a in net for net in _TAILSCALE if net.version == a.version):
        return True
    if any(a in net for net in networks if net.version == a.version):
        return True
    return a.is_loopback or a.is_link_local or (a.is_private and not a.is_unspecified)


@dataclass
class Settings:
    host: str
    port: int
    program: str
    device: object          # TCI's device name, or a function that gives it at each connection
    vfo_limits: tuple
    silence: float = 1.0
    max_tx: float = 180.0
    poll: float = 1.0
    idle_poll: float = 5.0  # seconds between status reads while no client is connected
    tx_lead: float = 0.3    # seconds of transmit audio asked for ahead
    busy_wait: float = 2.0  # seconds a second connection is left unanswered before its 503
    echo_wait: float = 0.7  # seconds the echo of trx:0,false waits for the radio to be unkeyed


class Server:
    def __init__(self, settings, cat, *, capture, playback, clock=time.monotonic,
                 rig_status=None):
        self.settings = settings
        self.cat = cat
        self.capture_factory = capture
        self.playback_factory = playback
        self.clock = clock
        self.rig_status = rig_status or RigStatus(None, log)
        self._cat_lock = threading.Lock()
        self._session = None
        self._busy = False
        self._srv = None
        self._idle_task = None
        self._closing = False
        self.port = None
        self.allow = lambda ip: is_local_address(ip, read_card_networks())
        self.host_of = lambda peer: peer[0] if peer else ""

    async def radio(self, fn, *args):
        """Runs one CAT call in a thread, never two at once."""
        def locked():
            with self._cat_lock:
                return fn(*args)
        return await asyncio.to_thread(locked)

    async def read_status(self):
        """The radio's status; whether it answered is noted."""
        return await self.radio(self._noted_status)

    def _noted_status(self):
        # Noted under the lock of the CAT call, so that the last note is that
        # of the last read.
        try:
            st = self.cat.status()
        except Exception:
            self.rig_status.note(False)
            raise
        self.rig_status.note(True)
        return st

    async def _idle_loop(self):
        """Reads the radio's status while no client is connected."""
        def read():
            # Decided under the lock: a client may have come meanwhile.
            return None if self._busy or self._closing else self._noted_status()
        failing = False
        while True:
            await asyncio.sleep(self.settings.idle_poll)
            if self._busy:              # its session reads the radio, or keys it
                continue
            try:
                st = await self.radio(read)
            except Exception as e:      # whatever the read broke on, the reads go on
                if not failing:
                    log.warning("the radio does not answer: %s",
                                e if isinstance(e, (CatError, OSError)) else repr(e))
                failing = True
                continue
            if st is not None and failing:
                log.info("the radio answers again")
                failing = False

    async def start(self):
        s = self.settings
        self._srv = await asyncio.start_server(self._accept, s.host, s.port,
                                               limit=wsproto.MAX_REQUEST)
        self.port = self._srv.sockets[0].getsockname()[1]
        log.info("listening on %s port %d", s.host or "every address", self.port)
        self._idle_task = asyncio.ensure_future(self._idle_loop())

    async def close(self):
        self._closing = True
        if self._srv is not None:
            self._srv.close()
        if self._idle_task is not None:
            self._idle_task.cancel()
            await asyncio.gather(self._idle_task, return_exceptions=True)
        if self._session is not None:
            await self._session.end()
        if self._srv is not None:
            await self._srv.wait_closed()

    async def filter_band(self, mode):
        """What the radio's receive filter passes in this mode, (low, high) in
        Hz, for TCI's rx_filter_band. None when it is not known: a back end
        with no filters of its own, a mode with none, a radio that does not
        answer."""
        read = getattr(self.cat, "filter_band", None)
        if read is None:
            return None
        try:
            return await self.radio(read, mode)
        except CatError as e:
            log.warning("the receive filter was not read: %s", e)
            return None

    async def _accept(self, reader, writer):
        peer = writer.get_extra_info("peername")
        try:
            raw = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), _REQUEST_TIMEOUT)
            key = wsproto.read_key(raw)
        except (asyncio.TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError,
                wsproto.HandshakeError, ConnectionError) as e:
            log.info("%s: not a TCI client (%s)", peer, e)
            await _refuse(writer, 400, "a TCI client connects with WebSocket\n")
            return
        ip = self.host_of(peer)
        if not self.allow(ip):
            log.warning("%s: refused, not on the local network", peer)
            await _refuse(writer, 403, "TCI is served to the local network only\n")
            return
        old = self._session
        if old is not None and self.host_of(old.peer) == self.host_of(peer):
            # The same machine connecting again: a client such as JTDX opens its
            # next connection before closing the last. The new one takes over;
            # the old is unkeyed and closed first.
            log.info("%s: takes over from %s", peer, old.peer)
            await old.end()
        if self._busy and not await _still_waiting(reader, self.settings.busy_wait):
            # A program on a Mac or an iPhone that connects to the card by name
            # opens the card's IPv6 and IPv4 addresses side by side, keeps the
            # first that answers and closes the other. A 503 on that other one
            # before the first is answered makes it give up both, so a second
            # connection is left unanswered for a moment: the program's spare
            # one is closed by the program itself meanwhile.
            log.info("%s: closed by the client unanswered, a client is already connected", peer)
            writer.close()
            return
        if self._busy:
            log.info("%s: refused, a client is already connected", peer)
            await _refuse(writer, 503, "another TCI client is connected\n")
            return
        self._busy = True
        session = None
        try:
            try:
                st = await self.read_status()
            except CatError as e:
                log.warning("%s: refused, the radio does not answer: %s", peer, e)
                await _refuse(writer, 503, f"the radio does not answer: {e}\n")
                return
            writer.write(wsproto.handshake_response(key))
            s = self.settings
            device = s.device
            if callable(device):
                # The card's name at this moment: it can change while the server runs.
                device = await asyncio.to_thread(device)
            proto = Protocol(program=s.program, device=device, vfo_limits=s.vfo_limits,
                             modes=self.cat.modes, freq=st.freq, mode=st.mode,
                             rx_filter=await self.filter_band(st.mode))
            proto.trx = st.tx
            session = self._session = Session(self, reader, writer, proto, peer)
            log.info("%s: connected", peer)
            await session.run()
        finally:
            if self._session is session:
                self._session = None
                self._busy = False
            log.info("%s: gone", peer)


def level_text(samples, peak, squares, full):
    """The level of a transmission's audio for the log: its peak and its
    average (RMS) in dB against full scale, and how many samples were at full
    scale or beyond. A tone at full scale reads peak 0.0, average -3.0."""
    if not samples:
        return "no level"
    if peak <= 0 or squares <= 0:
        return "silence"
    return (f"peak {20 * math.log10(peak):.1f} dBFS, "
            f"average {10 * math.log10(squares / samples):.1f} dBFS, "
            f"{full} samples at full scale")


async def _still_waiting(reader, seconds):
    """False when the client closes, or says anything, within `seconds` of asking."""
    try:
        await asyncio.wait_for(reader.read(1), seconds)
    except asyncio.TimeoutError:
        return True
    except ConnectionError:
        pass
    return False


async def _refuse(writer, status, text):
    try:
        writer.write(wsproto.refusal(status, text))
        await writer.drain()
    except ConnectionError:
        pass
    writer.close()


class Session:
    def __init__(self, server, reader, writer, proto, peer):
        self.server = server
        self.reader = reader
        self.writer = writer
        self.proto = proto
        self.peer = peer
        s = server.settings
        self.watchdog = Watchdog(silence=s.silence, limit=s.max_tx)
        self.keyed = False
        self.unkeying = False    # the radio still keyed while the audio plays out
        self._unkey_task = None
        self._unkey_asked = None    # when the client's trx:0,false came in
        self._commands = 0          # the client's commands taken so far
        self._acting = 0            # those not yet carried out
        self.capture = None
        self.playback = None
        self.rx_task = None
        self.chrono_task = None
        self.rx_count = 0
        self.chrono_count = 0
        self.tx_frames = self.tx_samples = 0
        self.tx_peak = self.tx_squares = 0.0
        self.tx_full = 0
        self.keyed_at = None
        self._done = asyncio.Event()
        self._bad_frames = 0

    # Sending.

    def _write(self, data):
        if not self.writer.is_closing():
            self.writer.write(data)

    def _write_binary(self, tci_frame):
        self._write(wsproto.frame(wsproto.BINARY, tci_frame))

    async def send_lines(self, lines):
        for line in lines:
            self._write(wsproto.frame(wsproto.TEXT, line.encode()))
        await self._drain()

    async def _drain(self):
        try:
            await self.writer.drain()
        except ConnectionError:
            self.writer.close()

    # The session.

    async def run(self):
        loops = []
        try:
            await self.send_lines(self.proto.greeting())
            loops = [asyncio.ensure_future(self._poll_loop()),
                     asyncio.ensure_future(self._watchdog_loop())]
            await self._read_loop()
        except (ConnectionError, wsproto.ProtocolError) as e:
            log.info("%s: connection ended: %s", self.peer, e)
        finally:
            for t in loops:
                t.cancel()
            await self._cleanup()
            self._done.set()

    async def end(self):
        """Ends the session from the server's side and waits for its cleanup."""
        self.writer.close()
        try:
            await asyncio.wait_for(self._done.wait(), 10)
        except asyncio.TimeoutError:
            log.error("%s: session did not end in 10 s", self.peer)

    async def _cleanup(self):
        if self.keyed:
            await self.unkey("the client went away")
        elif self._unkey_task is not None and not self._unkey_task.done():
            await asyncio.shield(self._unkey_task)
        if self.playback is not None:
            await self.playback.stop()
            self.playback = None
        if self.chrono_task:
            self.chrono_task.cancel()
        await self._stop_capture()
        self.writer.close()

    async def _read_loop(self):
        ws = wsproto.Reader()
        while True:
            data = await self.reader.read(65536)
            if not data:
                return
            for opcode, payload in ws.feed(data):
                if opcode == wsproto.TEXT:
                    await self.on_text(payload.decode("utf-8", "replace"))
                elif opcode == wsproto.BINARY:
                    await self.on_binary(payload)
                elif opcode == wsproto.PING:
                    self._write(wsproto.frame(wsproto.PONG, payload))
                elif opcode == wsproto.CLOSE:
                    self._write(wsproto.frame(wsproto.CLOSE, payload[:2]))
                    await self._drain()
                    return

    # Commands.

    async def on_text(self, text):
        received = self.server.clock()
        # Protocol takes the command as done at once; the radio follows. Until
        # it has, a status read says what the radio did before the command.
        self._commands += 1
        self._acting += 1
        try:
            reply = self.proto.handle(text)
            for why in reply.refused:
                log.warning("%s: refused: %s", self.peer, why)
            fixes, unkeys = [], []
            for action in reply.actions:
                if isinstance(action, Unkey):
                    # Last: what follows it in the same message must not run
                    # beside the play-out.
                    unkeys.append(action)
                    self._unkey_asked = received
                    continue
                fixes += await self._act(action)
            unkeys = [asyncio.ensure_future(self._act(action)) for action in unkeys]
            if unkeys:
                # The echo of trx:0,false says the radio is in receive: RadioMail
                # starts listening on it. So it waits for the play-out of the
                # audio in hand and the unkey, but not long: JTDX gives it 1 s,
                # then starts its connection again.
                wait = self.server.settings.echo_wait - (self.server.clock() - received)
                _, late = await asyncio.wait(unkeys, timeout=max(0.0, wait))
                if late:
                    log.info("%s: trx:0,false told after %.1f s, the radio not yet unkeyed",
                             self.peer, self.server.clock() - received)
            await self.send_lines(reply.to_all + reply.to_me + fixes)
            for unkey in unkeys:
                await unkey
            await self._follow_audio_setting()
        finally:
            self._acting -= 1

    async def _act(self, action):
        """Runs one action on the radio; returns lines that correct what was said if it failed."""
        try:
            if isinstance(action, SetFrequency):
                await self.server.radio(self.server.cat.set_frequency, action.hz)
            elif isinstance(action, SetMode):
                await self.server.radio(self.server.cat.set_mode, action.mode)
                # Each mode has filters of its own.
                return self.proto.radio_filter(await self.server.filter_band(self.proto.mode))
            elif isinstance(action, SetFilter):
                choose = getattr(self.server.cat, "set_filter_band", None)
                if choose is None:
                    return []
                band = await self.server.radio(choose, self.proto.mode, action.low, action.high)
                if band is not None:
                    log.info("%s: receive filter: %d to %d Hz asked, %d to %d Hz in use",
                             self.peer, action.low, action.high, *band)
                return self.proto.filter_is(band)
            elif isinstance(action, ReadFilter):
                return self.proto.filter_is(await self.server.filter_band(self.proto.mode))
            elif isinstance(action, Key):
                await self.key()
            elif isinstance(action, Unkey):
                await self.unkey("the client asked", play_out=True)
            return []
        except CatError as e:
            log.warning("%s: %s failed: %s", self.peer, action, e)
            if isinstance(action, Key):
                await self.unkey("keying failed")
                return self.proto.radio_trx(False)
            return await self._resync()

    async def _resync(self):
        try:
            st = await self.server.read_status()
        except CatError as e:
            log.warning("%s: the radio does not answer: %s", self.peer, e)
            return []
        return (self.proto.radio_frequency(st.freq) + self.proto.radio_mode(st.mode))

    # Transmit.

    async def key(self):
        if self.keyed:
            return
        self.playback = self.server.playback_factory()
        await self.playback.start()
        self.keyed = True
        self.watchdog.keyed(self.server.clock())
        await self.server.radio(self.server.cat.key)
        self.chrono_count = 0
        self.tx_frames = self.tx_samples = 0
        self.tx_peak = self.tx_squares = 0.0
        self.tx_full = 0
        self.keyed_at = self.server.clock()
        self._unkey_asked = None
        self.chrono_task = asyncio.ensure_future(self._chrono_loop())
        log.info("%s: keyed", self.peer)

    async def unkey(self, why, play_out=False):
        """Unkeys the radio, in a task of its own: a caller that is cancelled
        (the watchdog's loop when the session ends) does not cut it short.
        An unkey already under way is waited for, not started again.
        """
        if self._unkey_task is None or self._unkey_task.done():
            self._unkey_task = asyncio.ensure_future(self._unkey(why, play_out))
        await asyncio.shield(self._unkey_task)

    async def _unkey(self, why, play_out):
        """Unkeys the radio. Tries twice.

        play_out: the client ended the transmission, so the audio already in
        hand (the lead) is played before the radio unkeys. A safety unkey
        unkeys the radio first and cuts the audio after.
        """
        self.keyed = False
        self.unkeying = True
        self.watchdog.unkeyed()
        asked, self._unkey_asked = self._unkey_asked, None
        took = ""
        if self.chrono_task:
            self.chrono_task.cancel()
            self.chrono_task = None
        try:
            if play_out and self.playback is not None:
                try:
                    await self.playback.stop()
                finally:
                    self.playback = None
        finally:
            # The radio is unkeyed whatever happened to the play-out.
            try:
                for attempt in (1, 2):
                    try:
                        await asyncio.shield(self.server.radio(self.server.cat.unkey))
                        if asked is not None:
                            took = f", {self.server.clock() - asked:.2f} s after the request"
                        break
                    except CatError as e:
                        log.error("%s: unkey attempt %d failed: %s", self.peer, attempt, e)
                if self.playback is not None:
                    await self.playback.stop()
                    self.playback = None
            finally:
                self.rx_count = 0
                self.unkeying = False
        log.info("%s: unkeyed (%s) after %.1f s%s: %d chrono, %d audio frames, %d samples, %s",
                 self.peer, why, self.server.clock() - (self.keyed_at or self.server.clock()),
                 took,
                 self.chrono_count, self.tx_frames, self.tx_samples,
                 level_text(self.tx_samples, self.tx_peak, self.tx_squares, self.tx_full))

    async def _chrono_loop(self):
        loop = asyncio.get_running_loop()
        # Ask for the lead at once, then keep pace: the sound card then always
        # has the lead in hand when a reply is late on the network.
        due = loop.time() - self.server.settings.tx_lead
        while self.keyed:
            a = self.proto.audio
            self._write_binary(frames.chrono(length=a.samples, fmt=a.fmt, rate=RATE,
                                             channels=a.channels, count=self.chrono_count))
            self.chrono_count += 1
            await self._drain()
            due += (a.samples // a.channels) / RATE
            await asyncio.sleep(max(0.0, due - loop.time()))

    async def on_binary(self, payload):
        try:
            f = frames.decode(payload)
        except frames.FrameError as e:
            self._bad_frames += 1
            if self._bad_frames == 1:
                log.warning("%s: unreadable binary frame: %s", self.peer, e)
            return
        if f.type != frames.TX_AUDIO_STREAM or not self.keyed or self.playback is None:
            return
        self.watchdog.audio(self.server.clock())
        # The channels agreed with the client, not the frame's: JTDX leaves
        # that header field unset in its TX audio frames.
        mono = frames.channel0(f.samples, self.proto.audio.channels)
        self.tx_frames += 1
        self.tx_samples += len(mono)
        self._measure(mono)
        await self.playback.write(mono)

    def _measure(self, mono):
        """Adds one frame to the transmission's level, as the client sent it
        (the sound card's own clipping comes later). The sums run in C: the
        card has every sample of the transmit audio to handle as it is."""
        if not mono:
            return
        root = math.hypot(*mono)            # the square root of the sum of squares
        if not math.isfinite(root):
            return                          # a frame with a NaN or an infinity in it
        peak = max(max(mono), -min(mono))
        self.tx_squares += root * root
        if peak > self.tx_peak:
            self.tx_peak = peak
        if peak >= 1.0:
            self.tx_full += sum(1 for v in mono if v >= 1.0 or v <= -1.0)

    async def _watchdog_loop(self):
        while True:
            await asyncio.sleep(0.1)
            if not self.keyed:
                continue
            why = self.watchdog.check(self.server.clock())
            if why:
                await self.unkey(why)
                await self.send_lines(self.proto.radio_trx(False))
            elif self.playback is not None and self.playback.failed:
                await self.unkey("the sound card stopped taking audio")
                await self.send_lines(self.proto.radio_trx(False))

    # What the radio does by itself.

    def _overtaken(self, seen):
        """True when a read of the radio begun at command count `seen` is no
        longer what the client should be told: the radio is keyed or being
        unkeyed, or a command of the client came in or is still being carried
        out. Such a read was taken before the command reached the radio, and
        told as a change it would undo what Protocol holds: a key answered
        with trx:0,false (RadioMail's "key refused"), the mode just left
        (and a receive filter chosen from its filters), the old frequency.
        """
        return bool(self.keyed or self.unkeying or self._acting or self._commands != seen)

    async def _poll_loop(self):
        failing = False
        while True:
            await asyncio.sleep(self.server.settings.poll)
            seen = self._commands
            if self._overtaken(seen):
                continue
            try:
                st = await self.server.read_status()
            except CatError as e:
                if not failing:
                    log.warning("%s: the radio does not answer: %s", self.peer, e)
                failing = True
                continue
            if failing:
                log.info("%s: the radio answers again", self.peer)
            failing = False
            if self._overtaken(seen):
                continue
            mode = self.proto.radio_mode(st.mode)
            lines = self.proto.radio_frequency(st.freq) + mode + self.proto.radio_trx(st.tx)
            if mode:
                band = await self.server.filter_band(self.proto.mode)
                if not self._overtaken(seen):
                    lines += self.proto.radio_filter(band)
            await self.send_lines(lines)

    # Receive audio.

    async def _follow_audio_setting(self):
        if self.proto.audio.on and self.capture is None:
            self.capture = self.server.capture_factory()
            await self.capture.start()
            self.rx_count = 0
            self.rx_task = asyncio.ensure_future(self._rx_loop())
        elif not self.proto.audio.on and self.capture is not None:
            await self._stop_capture()

    async def _stop_capture(self):
        if self.rx_task:
            self.rx_task.cancel()
            self.rx_task = None
        if self.capture is not None:
            await self.capture.stop()
            self.capture = None

    async def _rx_loop(self):
        from .audio import Chunker
        chunker = Chunker(1)
        while True:
            block = await self.capture.read()
            if block is None:
                log.error("%s: the receive audio ended (arecord stopped)", self.peer)
                return
            a = self.proto.audio
            chunker.size = max(1, a.samples // a.channels)
            for chunk in chunker.add(block):
                if self.keyed:
                    continue
                self._write_binary(frames.encode(frames.RX_AUDIO_STREAM,
                                                 frames.spread(chunk, a.channels), fmt=a.fmt,
                                                 rate=RATE, channels=a.channels,
                                                 count=self.rx_count))
                self.rx_count += 1
            await self._drain()
