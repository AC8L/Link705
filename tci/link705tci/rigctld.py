"""Varanny's rig control: Hamlib's rigctld network protocol, guarded, for either kind of radio.

RadioMail and XARA tune and key the radio through a rigctld. Hamlib's own has
no key-down limit, does not unkey when its client goes and passes every mode
on. So varanny-cat runs this instead, `python3 -m link705tci.rigctld`:

- The TX-500MP (CAT_DRIVER lab599) is driven by the card's own driver:
  Hamlib's TX-500 entry cannot select DIG and would pass a CW mode on to the
  radio, which transmits continuously in CW and CW-R.
- A Hamlib radio (CAT_DRIVER hamlib: the QMX+) is driven by Hamlib's rigctld,
  which this starts on 127.0.0.1, on a free port, and ends with itself. The
  digital mode is the radio profile's HAMLIB_DIGU: RadioMail sets PKTUSB,
  which Hamlib sends to the QMX+ as MD9;, where it gave no decodable signal
  (bench, 2026-12-17); its digital mode is Hamlib's PKTLSB.

Its settings are in the environment:

  CAT_DRIVER              lab599 (default) or hamlib
  CAT_DEVICE              the radio's CAT serial port
  CAT_BAUD                its baud rate (default 9600)
  HAMLIB_MODEL            hamlib: the radio's model number
  HAMLIB_DIGU             hamlib: the mode every mode set becomes (default PKTUSB)
  CAT_PTT                 hamlib: how the radio is keyed, RIG (default, a CAT
                          command), RTS, DTR or NONE: with NONE (VOX, or keyed
                          by hand) T and t are answered and nothing is sent; a
                          Lab599 radio is keyed by CAT whatever this says
  TCI_RIGCTLD             hamlib: the program (default
                          /usr/local/lib/link705/hamlib/rigctld)
  VARANNY_RIG_PORT        the port to listen on (default 4532)
  RIGCTLD_BIND            the address to listen on (default 0.0.0.0); clients
                          from outside the local network are refused in any case
  RIGCTLD_MAX_TX_SECONDS  the key-down limit, 1 to 600, default 60
  TCI_RIG_STATUS          the file that says whether the radio answers
                          (rigstatus), set by varanny-run; empty or missing:
                          none

On start it asks the radio who it is (the TX-500MP's ID; is 019 or 505; a
Hamlib radio has to answer its frequency, mode and PTT, or with CAT_PTT=NONE
its frequency and mode; else it exits 1 with one line on stderr), selects the
digital mode (DIG, MD6;) and sends it to receive. Then it serves any number of clients at once, one command a line:

  f  F <hz>          get_freq, set_freq: the radio's own frequency; a set keeps DIG
  m  M <mode> <pb>   get_mode, set_mode: always PKTUSB 3000; every mode set
                     becomes the digital mode, except CW and CWR in any case:
                     RPRT -9, nothing sent to the radio
  t  T 0|1|2|3       get_ptt, set_ptt: 2 and 3 key as 1 does
  v  V, s  S         get_vfo, set_vfo, get_split_vfo, set_split_vfo: VFO A, no split
  \\chk_vfo, \\get_powerstat, \\dump_state (Hamlib's protocol 0 dump, below)
  q  Q  \\quit        closes the connection

The long forms (\\get_freq) do what the short ones do. A line starting with
"+" gets the extended reply: the command's long name and its arguments, a
"Label: value" line per value, and RPRT n. Anything else is RPRT -11, bad
arguments RPRT -1, a radio that does not answer RPRT -6.

The radio is unkeyed when a client that keyed it goes away (whoever else is
connected), when a key-down reaches the limit (a key sent again does not
restart it), and when the server stops, on SIGTERM or SIGINT (then it exits
0). When the rigctld it started ends by itself, it stops and exits 1. The driver blocks, so its calls run in a thread, one at a time, under a
lock, as in the TCI server. Clients are let in by the TCI server's rule:
loopback, link-local, private, Tailscale and the card's own networks.

Every frequency a client sets is logged with the client's address, and a
second later the radio is asked where it is, unless it is keyed then: a line
says so, a warning when it is not where it was set.

Whether the radio answers is noted in TCI_RIG_STATUS's file: that it does,
once it is started and at every frequency read or set; that it does not, at
every command it left unanswered. When there was no CAT call for 5 seconds and
the radio is not keyed, its status is read for that alone.
"""
import asyncio
import logging
import math
import os
import signal
import socket
import subprocess
import sys
import threading
import time
from dataclasses import dataclass

from . import ptt, serialport
from .cat_lab599 import Lab599
from .cat_rigctl import RigctlLink
from .catbase import CatError
from .main import ConfigError, _data_mode, _number, _ptt
from .rigstatus import RigStatus
from .server import is_local_address, read_card_networks

log = logging.getLogger("link705-rigctld")

PROGRAM = "/usr/local/lib/link705/hamlib/rigctld"   # the card's own Hamlib
_MAX_LINE = 1024
_BACKEND_SECONDS = 8              # how long Hamlib's rigctld may take to answer its port
READ_BACK_SECONDS = 1.0           # after a frequency set; Hamlib repeats its own number for the first 0.5 s
IDLE_POLL_SECONDS = 5.0           # without a CAT call, before the status is read
_MAX_HZ = 99_999_999_999          # what FA takes: 11 digits

SHORT = {"f": "get_freq", "F": "set_freq", "m": "get_mode", "M": "set_mode",
         "t": "get_ptt", "T": "set_ptt", "v": "get_vfo", "V": "set_vfo",
         "s": "get_split_vfo", "S": "set_split_vfo"}
COMMANDS = set(SHORT.values()) | {"chk_vfo", "get_powerstat", "dump_state"}
# The commands whose success is an answer of the radio, with either driver. The
# others are answered from memory, or sent to the TX-500MP, which does not reply.
ANSWERED = {"get_freq", "set_freq"}
QUIT = {"q", "Q", "\\quit"}
ONE_LINE = {"chk_vfo"}            # rigctld 4.6.2: "+\\chk_vfo" is "ChkVFO: 0", no header, no RPRT
CW = {"CW", "CWR"}

# Hamlib's dump_state in protocol 0, as a NET rigctl client reads it: the
# protocol, the model (2, NET rigctl), the ITU region, the receive and the
# transmit ranges (start end modes low_power high_power vfo antenna), each list
# ended by a line of zeros, no tuning steps and no filters ("0 0" ends each),
# then max RIT, XIT and IF shift, announces, the preamp and attenuator lists,
# and the get and set masks of functions, levels and parameters: none.
_RANGE = "150000.000000 30000000.000000 0x1ff -1 -1 0x3 0x3\n"
DUMP_STATE = ("0\n2\n2\n"
              + _RANGE + "0 0 0 0 0 0 0\n"
              + _RANGE + "0 0 0 0 0 0 0\n"
              + "0 0\n" "0 0\n"
              + "0\n0\n0\n0\n"
              + "0\n0\n"
              + "0x0\n" * 6)


class Failed(Exception):
    """A command answered with RPRT code instead of its values."""

    def __init__(self, code):
        super().__init__(code)
        self.code = code


@dataclass
class Config:
    device: str
    baud: int
    port: int
    bind: str
    max_tx: int
    driver: str = "lab599"
    model: str = ""
    digu: str = "PKTUSB"
    program: str = PROGRAM
    ptt: str = "RIG"


def config(env):
    device = env.get("CAT_DEVICE", "").strip()
    if not device:
        raise ConfigError("CAT_DEVICE is empty: the radio's CAT serial port is needed")
    driver = env.get("CAT_DRIVER", "").strip() or "lab599"
    if driver not in ("lab599", "hamlib"):
        raise ConfigError(f"CAT_DRIVER must be lab599 or hamlib, not {driver!r}")
    model = env.get("HAMLIB_MODEL", "").strip()
    digu = _data_mode(env, "HAMLIB_DIGU", "PKTUSB") if driver == "hamlib" else "PKTUSB"
    if driver == "hamlib" and not model:
        raise ConfigError("HAMLIB_MODEL is empty: the radio's Hamlib model number is needed")
    if digu is None:
        raise ConfigError("HAMLIB_DIGU is none: the modem needs the radio's digital mode")
    return Config(device=device,
                  baud=_number(env, "CAT_BAUD", 9600, 1200, 115200),
                  port=_number(env, "VARANNY_RIG_PORT", 4532, 1, 65535),
                  bind=env.get("RIGCTLD_BIND", "").strip() or "0.0.0.0",
                  max_tx=_number(env, "RIGCTLD_MAX_TX_SECONDS", 60, 1, 600),
                  driver=driver, model=model, digu=digu, ptt=_ptt(env),
                  program=env.get("TCI_RIGCTLD", "").strip() or PROGRAM)


def answer(name, args, extended, values, code):
    """The reply to one command: values is a list of (label, value), a dump's text, or None."""
    if extended and name in ONE_LINE and code == 0:
        return "".join(f"{label}: {value}\n" for label, value in values)
    if extended:
        out = name + ":" + "".join(" " + a for a in args) + "\n"
        if code == 0 and isinstance(values, str):
            out += values
        elif code == 0 and values:
            out += "".join(f"{label}: {value}\n" for label, value in values)
        return out + f"RPRT {code}\n"
    if code != 0 or values is None:
        return f"RPRT {code}\n"
    if isinstance(values, str):
        return values
    return "".join(f"{value}\n" for _, value in values)


class RigServer:
    def __init__(self, cat, *, bind, port, max_tx, idle_poll=IDLE_POLL_SECONDS,
                 rig_status=None):
        self.cat = cat
        self.bind = bind
        self.port = port
        self.max_tx = max_tx
        self.idle_poll = idle_poll
        self.rig_status = rig_status or RigStatus(None, log)
        self.keyed = False
        self._unkeying = 0           # the unkeys under way: the radio may still transmit
        self.keyers = set()          # the clients that keyed the radio since it was last unkeyed
        self.allow = lambda ip: is_local_address(ip, read_card_networks())
        self._cat_lock = threading.Lock()
        self._limit_task = None
        self._read_back_task = None
        self._idle_task = None
        self._closing = False
        self._last_cat = time.monotonic()    # when the last CAT call ended
        self._clients = set()
        self._failing = False
        self._srv = None

    async def radio(self, fn, *args):
        """Runs one CAT call in a thread, never two at once."""
        def locked():
            with self._cat_lock:
                try:
                    return fn(*args)
                finally:
                    self._last_cat = time.monotonic()
        return await asyncio.to_thread(locked)

    async def start(self):
        self._srv = await asyncio.start_server(self._client, self.bind, self.port, limit=_MAX_LINE)
        self.port = self._srv.sockets[0].getsockname()[1]
        log.info("listening on %s port %d", self.bind, self.port)
        self._last_cat = time.monotonic()
        self._idle_task = asyncio.ensure_future(self._idle_loop())

    async def close(self):
        self._closing = True
        if self._srv is not None:
            self._srv.close()
        tasks = list(self._clients)
        for t in tasks:
            t.cancel()
        if self._read_back_task is not None:
            self._read_back_task.cancel()
            tasks.append(self._read_back_task)
        if self._idle_task is not None:
            self._idle_task.cancel()
            tasks.append(self._idle_task)
        await asyncio.gather(*tasks, return_exceptions=True)
        if self.keyed:
            await self.unkey("the server stops")
        if self._srv is not None:
            try:
                await asyncio.wait_for(self._srv.wait_closed(), 5)
            except asyncio.TimeoutError:
                pass

    # Whether the radio answers.

    def _answers(self):
        if self._failing:
            log.info("the radio answers again")
        self._failing = False
        self.rig_status.note(True)

    def _no_answer(self, why):
        if not self._failing:
            log.warning("the radio does not answer: %s", why)
        self._failing = True
        self.rig_status.note(False)

    def _status_in_receive(self):
        """The radio's status; None, the radio not asked, while it is keyed, until
        its unkey has been sent, and once the server closes. Run through radio(),
        so that it is decided under the lock: a read that has waited for the port
        never goes in front of the RX; that ends a transmission."""
        if self.keyed or self._unkeying or self._closing:
            return None
        return self.cat.status()

    async def _idle_loop(self):
        """Reads the radio's status when no CAT call was made for idle_poll seconds."""
        while True:
            left = self._last_cat + self.idle_poll - time.monotonic()
            if left > 0 or self.keyed:
                await asyncio.sleep(left if left > 0 else self.idle_poll)
                continue
            try:
                st = await self.radio(self._status_in_receive)
            except (CatError, OSError) as e:
                self._no_answer(e)
            except Exception as e:      # an answer the driver breaks on: the reads go on
                self._no_answer(repr(e))
                self._last_cat = time.monotonic()
            else:
                if st is not None:
                    self._answers()

    # Connections.

    async def _client(self, reader, writer):
        peer = writer.get_extra_info("peername")
        who = f"{peer[0]} port {peer[1]}" if peer else "?"
        if not self.allow(peer[0] if peer else ""):
            log.warning("%s: refused, not on the local network", who)
            writer.close()
            return
        log.info("%s: connected", who)
        me = asyncio.current_task()
        self._clients.add(me)
        try:
            while True:
                try:
                    raw = await reader.readline()
                except ValueError:
                    log.warning("%s: closed, a line longer than %d bytes", who, _MAX_LINE)
                    return
                if not raw:
                    return
                line = raw.decode("ascii", "replace").rstrip("\n").rstrip("\r")
                words = line[1:].split() if line.startswith("+") else line.split()
                if not words:
                    continue
                if words[0] in QUIT:
                    return
                writer.write((await self.command(line, me, who)).encode("ascii", "replace"))
                await writer.drain()
        except ConnectionError:
            pass
        finally:
            self._clients.discard(me)
            if self.keyed and me in self.keyers:
                await self.unkey(f"{who} went away while keyed")
            writer.close()
            log.info("%s: gone", who)

    async def command(self, line, client, peer):
        """Runs one command line from a client and returns its reply."""
        extended = line.startswith("+")
        word, *args = (line[1:] if extended else line).split()
        long_name = word[1:] if word.startswith("\\") else SHORT.get(word, word)
        handler = getattr(self, "_" + long_name, None) if long_name in COMMANDS else None
        values, code = None, 0
        if handler is None:
            code = -11
        else:
            try:
                values = await handler(args, client, peer)
                if long_name in ANSWERED:
                    self._answers()
            except Failed as e:
                code = e.code
            except CatError as e:
                self._no_answer(e)
                code = -6
        return answer(long_name, args, extended, values, code)

    # Commands: each returns its values, a text, or None for a set.

    async def _get_freq(self, args, client, peer):
        st = await self.radio(self.cat.status)
        return [("Frequency", st.freq)]

    async def _set_freq(self, args, client, peer):
        try:
            hz = float(args[0])
        except (IndexError, ValueError):
            raise Failed(-1) from None
        if not math.isfinite(hz) or not 0 < round(hz) <= _MAX_HZ:
            raise Failed(-1)
        hz = int(round(hz))
        if self._read_back_task is not None:
            self._read_back_task.cancel()
        try:
            await self.radio(self.cat.set_frequency, hz)
        except CatError as e:
            log.warning("%s: frequency %d Hz not set: %s", peer, hz, e)
            raise
        log.info("%s: frequency %d Hz set", peer, hz)
        self._read_back_task = asyncio.ensure_future(self._read_back(hz))

    async def _read_back(self, hz):
        """Logs where the radio is, a moment after it was set to hz."""
        await asyncio.sleep(READ_BACK_SECONDS)
        try:
            st = await self.radio(self._status_in_receive)
        except CatError as e:
            log.warning("%d Hz was set, and the radio does not say where it is: %s", hz, e)
            return
        if st is None:
            return
        if st.freq == hz:
            log.info("the radio is on %d Hz", hz)
        else:
            log.warning("the radio is on %d Hz, not on the %d Hz set", st.freq, hz)

    async def _get_mode(self, args, client, peer):
        return [("Mode", "PKTUSB"), ("Passband", 3000)]

    async def _set_mode(self, args, client, peer):
        if not args:
            raise Failed(-1)
        if args[0].upper() in CW:
            log.warning("%s: refused mode %s: CW and CW-R are never selected", peer, args[0])
            raise Failed(-9)
        await self.radio(self.cat.set_mode, "digu")

    async def _get_ptt(self, args, client, peer):
        return [("PTT", int(self.keyed))]

    async def _set_ptt(self, args, client, peer):
        if not args or args[0] not in ("0", "1", "2", "3"):
            raise Failed(-1)
        if args[0] == "0":
            if not await self.unkey():
                raise Failed(-6)
        else:
            await self.key(client)

    async def _get_vfo(self, args, client, peer):
        return [("VFO", "VFOA")]

    async def _set_vfo(self, args, client, peer):
        return None

    async def _get_split_vfo(self, args, client, peer):
        return [("Split", 0), ("TX VFO", "VFOA")]

    async def _set_split_vfo(self, args, client, peer):
        return None

    async def _chk_vfo(self, args, client, peer):
        return [("ChkVFO", 0)]

    async def _get_powerstat(self, args, client, peer):
        return [("Power Status", 1)]

    async def _dump_state(self, args, client, peer):
        return DUMP_STATE

    # Transmit.

    async def key(self, client):
        self.keyers.add(client)
        if self.keyed:
            return
        self.keyed = True
        self._limit_task = asyncio.ensure_future(self._limit())
        try:
            await self.radio(self._send_key)
        except CatError:
            await self.unkey("keying failed")
            raise

    # A T 1 and a T 0 from two clients each set `keyed` at once, but their CAT
    # calls wait for the lock in no set order. So each call decides under the
    # lock, from `keyed` as it is then: TX; only while the server still means
    # to transmit, RX; only while it does not. The last of them to run sees the
    # last change, so the radio ends up as `keyed` says.

    def _send_key(self):
        if self.keyed:
            self.cat.key()

    def _send_unkey(self):
        if not self.keyed:
            self.cat.unkey()

    async def _limit(self):
        await asyncio.sleep(self.max_tx)
        await self.unkey(f"keyed for the limit of {self.max_tx:g} s")

    async def unkey(self, why=None):
        """Unkeys the radio; tries twice. Returns whether the radio took it.

        why: a reason to log, for an unkey the client did not ask for.
        """
        self.keyed = False
        self._unkeying += 1
        self.keyers.clear()
        limit, self._limit_task = self._limit_task, None
        if limit is not None and limit is not asyncio.current_task():
            limit.cancel()
        done = False
        try:
            for attempt in (1, 2):
                try:
                    await asyncio.shield(self.radio(self._send_unkey))
                    done = True
                    break
                except CatError as e:
                    log.error("unkey attempt %d failed: %s", attempt, e)
                    self._no_answer(e)
        finally:
            self._unkeying -= 1
        if why:
            log.warning("unkeyed: %s", why)
        return done


class Backend:
    """Hamlib's rigctld for one radio, on 127.0.0.1 and a free port of its own."""

    def __init__(self, c):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.port = s.getsockname()[1]
        self.proc = subprocess.Popen(
            [c.program, "-m", c.model, "-r", c.device, "-s", str(c.baud), "-T", "127.0.0.1",
             "-t", str(self.port),
             *ptt.rigctld_args(c.ptt, c.device, int(c.model) if c.model.isdecimal() else None)])

    def connect(self):
        return socket.create_connection(("127.0.0.1", self.port), timeout=2)

    def ended(self):
        return self.proc.poll() is not None

    def wait_ready(self, stopping):
        """Waits until its port answers. False when a stop came first."""
        deadline = time.monotonic() + _BACKEND_SECONDS
        while not stopping.is_set():
            if self.ended():
                raise CatError(f"rigctld ended while starting (exit {self.proc.returncode})")
            try:
                self.connect().close()
                return True
            except OSError:
                if time.monotonic() > deadline:
                    raise CatError(f"rigctld did not answer within {_BACKEND_SECONDS} s") from None
            time.sleep(0.1)
        return False

    def end(self):
        if not self.ended():
            self.proc.terminate()
            try:
                self.proc.wait(2)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.proc.wait()


async def serve(c, cat, stopping, backend=None, rig_status=None):
    """Serves until a stop, or until the rigctld behind it has ended; returns the exit code."""
    srv = RigServer(cat, bind=c.bind, port=c.port, max_tx=c.max_tx, rig_status=rig_status)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)
    if stopping.is_set():               # it came before the handlers above
        return 0
    await srv.start()
    code = 0
    while not stop.is_set():
        if backend is not None and backend.ended():
            log.error("link705-rigctld: rigctld ended (exit %s)", backend.proc.returncode)
            code = 1
            break
        try:
            await asyncio.wait_for(stop.wait(), None if backend is None else 0.5)
        except asyncio.TimeoutError:
            pass
    log.info("stopping")
    await srv.close()
    return code


def run(c, cat, stopping, backend=None):
    """Puts the radio in its digital mode and in receive, serves, and leaves it in receive."""
    rig_status = RigStatus(os.environ.get("TCI_RIG_STATUS"), log)
    if backend is None:
        what = f"TX-500MP, ID {cat.identify()}, in DIG"
    else:
        cat.status()
        what = f"Hamlib model {c.model}, in {c.digu}"
    try:
        cat.set_mode("digu")
        cat.unkey()                     # whatever happened before, start in receive
        log.info("radio: %s", what)
        rig_status.note(True)
        return asyncio.run(serve(c, cat, stopping, backend, rig_status))
    finally:
        # A second signal must not cut the cleaning up short.
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, signal.SIG_IGN)
        try:
            cat.unkey()                 # and leave in receive, whatever happened
        except CatError as e:
            log.error("link705-rigctld: could not send the radio to receive: %s", e)


def main():
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(message)s")
    # Until serve() has its own handlers a stop is only noted, so that a
    # rigctld already started is never left behind.
    stopping = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stopping.set())
    port = backend = None
    try:
        c = config(os.environ)
        if c.driver == "hamlib":
            backend = Backend(c)
            if not backend.wait_ready(stopping):
                return 0
            link = RigctlLink(backend.connect, digu=c.digu, digl=None, ptt=c.ptt != "NONE")
            return run(c, link, stopping, backend)
        port = serialport.open_port(c.device, c.baud)
        return run(c, Lab599(port), stopping)
    except (ConfigError, CatError, OSError) as e:
        log.error("link705-rigctld: %s", e)
        return 1
    finally:
        if port is not None:
            port.close()
        if backend is not None:
            backend.end()


if __name__ == "__main__":
    sys.exit(main())
