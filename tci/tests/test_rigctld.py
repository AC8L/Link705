"""link705tci.rigctld: the TX-500MP's rig control, in Hamlib's rigctld network protocol.

RadioMail and XARA tune and key the radio through it. Every mode a client
sets becomes DIG (MD6;), CW and CW-R are refused with RPRT -9 and nothing
is written, and the radio is unkeyed when the keying client goes, at the
key-down limit and when the server stops.

The server runs as the card runs it (`python3 -m link705tci.rigctld`), with
the fake TX-500MP behind a pseudo-terminal. A pseudo-terminal has no DTR or
RTS, so the launcher below hands open_port a clear_lines that does nothing,
as test_serialport.py does; no test opens a real serial port.
"""
import asyncio
import logging
import os
import select
import signal
import socket
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

from fake_tx500mp import FakeTX500MP
from link705tci import rigctld, server
from link705tci.cat_lab599 import Lab599
from link705tci.cat_rigctl import RigctlLink
from link705tci.catbase import CatError
from link705tci.rigstatus import RigStatus

TCI = Path(__file__).resolve().parents[1]

LAUNCH = """
import functools, runpy
from link705tci import serialport
serialport.open_port = functools.partial(serialport.open_port, clear_lines=lambda fd: None)
runpy.run_module("link705tci.rigctld", run_name="__main__", alter_sys=True)
"""


class PtyRadio:
    """The fake TX-500MP on the master side of a pseudo-terminal.

    The server opens the slave by its path. Every command the fake receives
    is kept, whole and with its ';', in commands.

    What the server writes reaches this class's thread a moment later: on
    Linux an answer of the server on its socket can be here first. So commands
    and tx() write a mark of their own into the port, behind all that was
    written until then, and wait for it to come out. What they give is then
    exactly what the server had written when they were asked.
    """

    def __init__(self, fake):
        self.fake = fake
        self._commands = []
        self._marks = 0             # marks written
        self._mark = threading.Event()
        self.master, self.slave = os.openpty()
        self.path = os.ttyname(self.slave)
        self._stop = False
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def _run(self):
        buf = b""
        while not self._stop:
            try:
                ready, _, _ = select.select([self.master], [], [], 0.05)
                if not ready:
                    continue
                buf += os.read(self.master, 1024)
            except OSError:
                time.sleep(0.05)
                continue
            while b";" in buf:
                cmd, _, buf = buf.partition(b";")
                text = cmd.decode("ascii", "replace") + ";"
                if text == f"~{self._marks};":
                    self._mark.set()
                    continue
                self._commands.append(text)
                self.fake.write(text.encode())
                out = self.fake.read(4096)
                if out:
                    os.write(self.master, out)

    def _catch_up(self):
        self._mark.clear()
        self._marks += 1
        os.write(self.slave, b"~%d;" % self._marks)
        assert self._mark.wait(5), "the pretend radio does not read its port"

    @property
    def commands(self):
        """What the server has written to the port until now."""
        self._catch_up()
        return list(self._commands)

    def tx(self):
        """Whether what the server has written until now leaves the radio keyed."""
        self._catch_up()
        return self.fake.tx

    def mds(self, since=0):
        return [c for c in self.commands[since:] if c.startswith("MD")]

    def close(self):
        self._stop = True
        self._thread.join(1)
        os.close(self.master)
        os.close(self.slave)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def until(cond, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if cond():
            return True
        time.sleep(0.02)
    return cond()


class Client:
    def __init__(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=3)
        self.file = self.sock.makefile("rb")

    def ask(self, line, lines=1):
        """Sends one command line and returns the next `lines` lines of the answer."""
        self.sock.sendall(line.encode() + b"\n")
        return "".join(self.file.readline().decode() for _ in range(lines))

    def close(self):
        self.file.close()
        self.sock.close()


class Rig:
    def __init__(self, fake, env):
        self.radio = PtyRadio(fake)
        self.fake = fake
        self.port = free_port()
        e = dict(os.environ, PYTHONPATH=str(TCI), CAT_DEVICE=self.radio.path, CAT_BAUD="9600",
                 VARANNY_RIG_PORT=str(self.port), RIGCTLD_BIND="127.0.0.1")
        e.update(env)
        self.proc = subprocess.Popen([sys.executable, "-B", "-c", LAUNCH], env=e,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        self.clients = []

    def wait_listening(self):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                pytest.fail(f"rigctld exited {self.proc.returncode}: {self.proc.stderr.read()}")
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=1).close()
                return
            except OSError:
                time.sleep(0.05)
        pytest.fail("rigctld did not listen in 10 s")

    def client(self):
        c = Client(self.port)
        self.clients.append(c)
        return c

    def stop(self):
        for c in self.clients:
            c.close()
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.communicate()
        self.radio.close()


@pytest.fixture
def rig():
    made = []

    def start(fake=None, wait=True, **env):
        r = Rig(fake or FakeTX500MP(), env)
        made.append(r)
        if wait:
            r.wait_listening()
        return r
    yield start
    for r in made:
        r.stop()


def test_starts_in_dig(rig):
    r = rig()
    assert r.radio.commands[:2] == ["ID;", "MD6;"]
    assert "MD3;" not in r.radio.commands and "MD7;" not in r.radio.commands
    assert r.fake.mode == 6 and not r.fake.tx


def test_refuses_to_start_without_id(rig):
    r = rig(FakeTX500MP(silent=True), wait=False)
    assert r.proc.wait(10) == 1
    lines = [x for x in r.proc.stderr.read().splitlines() if x.strip()]
    assert len(lines) == 1 and "ID;" in lines[0]
    assert r.radio.mds() == []


def test_set_and_get_freq(rig):
    r = rig()
    c = r.client()
    assert c.ask("F 7102000") == "RPRT 0\n"
    assert "FA00007102000;" in r.radio.commands
    assert c.ask("f") == "7102000\n"
    assert c.ask("F 14074000.000000") == "RPRT 0\n"
    assert r.fake.freq == 14074000
    assert set(r.radio.mds()) == {"MD6;"}
    assert r.fake.mode == 6


def test_bad_frequencies_are_refused(rig):
    r = rig()
    c = r.client()
    for line in ("F", "F seven", "F 0", "F -7074000", "F 1e12"):
        assert c.ask(line) == "RPRT -1\n", line
    assert r.fake.freq == 7074000


def test_long_and_extended_forms(rig):
    r = rig()
    c = r.client()
    assert c.ask("\\set_freq 7102000") == "RPRT 0\n"
    assert c.ask("\\get_freq") == c.ask("f") == "7102000\n"
    assert c.ask("+f", 3) == "get_freq:\nFrequency: 7102000\nRPRT 0\n"
    assert c.ask("+\\get_mode", 4) == "get_mode:\nMode: PKTUSB\nPassband: 3000\nRPRT 0\n"
    assert c.ask("+T 1", 2) == "set_ptt: 1\nRPRT 0\n"
    assert c.ask("+t", 3) == "get_ptt:\nPTT: 1\nRPRT 0\n"
    assert c.ask("+\\set_ptt 0", 2) == "set_ptt: 0\nRPRT 0\n"
    assert c.ask("+s", 4) == "get_split_vfo:\nSplit: 0\nTX VFO: VFOA\nRPRT 0\n"
    assert c.ask("+v", 3) == "get_vfo:\nVFO: VFOA\nRPRT 0\n"


def test_a_trailing_carriage_return_is_dropped(rig):
    r = rig()
    c = r.client()
    assert c.ask("f\r") == "7074000\n"
    assert c.ask("+T 0\r", 2) == "set_ptt: 0\nRPRT 0\n"


def test_mode_is_dig(rig):
    r = rig()
    c = r.client()
    for line in ("M USB 2400", "M PKTUSB 0", "M LSB 0", "\\set_mode FM 0"):
        assert c.ask(line) == "RPRT 0\n", line
    assert c.ask("m", 2) == "PKTUSB\n3000\n"
    assert set(r.radio.mds()) == {"MD6;"}
    assert r.fake.mode == 6


def test_cw_refused(rig):
    r = rig()
    c = r.client()
    before = len(r.radio.commands)
    for line, lines in (("M CW 500", 1), ("\\set_mode CWR 0", 1), ("+M cw 0", 2),
                        ("+\\set_mode cwr 0", 2), ("M Cw", 1)):
        assert c.ask(line, lines).endswith("RPRT -9\n"), line
    assert r.radio.mds(before) == []
    assert c.ask("f") == "7074000\n"            # the connection stays usable
    assert "MD3;" not in r.radio.commands and "MD7;" not in r.radio.commands


def test_key_and_unkey(rig):
    r = rig()
    c = r.client()
    assert c.ask("T 1") == "RPRT 0\n"
    assert r.radio.commands[-1] == "TX;" and r.fake.tx
    assert c.ask("t") == "1\n"
    assert c.ask("T 0") == "RPRT 0\n"
    assert r.radio.commands[-1] == "RX;" and not r.fake.tx
    assert c.ask("t") == "0\n"
    assert c.ask("T 2") == "RPRT 0\n" and r.radio.tx()      # PTT from mic or data port: keyed
    assert c.ask("\\set_ptt 0") == "RPRT 0\n" and not r.radio.tx()
    assert c.ask("T 5") == "RPRT -1\n" and not r.radio.tx()


def test_unkey_when_client_goes(rig):
    r = rig()
    c = r.client()
    assert c.ask("T 1") == "RPRT 0\n" and r.radio.tx()
    c.close()
    assert until(lambda: not r.fake.tx and r.radio.commands[-1] == "RX;", 1)


def test_unkey_at_limit(rig):
    r = rig(RIGCTLD_MAX_TX_SECONDS="1")
    c = r.client()
    assert c.ask("T 1") == "RPRT 0\n" and r.radio.tx()
    assert until(lambda: not r.fake.tx, 2)
    assert r.radio.commands[-1] == "RX;"
    assert c.ask("t") == "0\n"


def test_a_key_again_does_not_restart_the_limit(rig):
    r = rig(RIGCTLD_MAX_TX_SECONDS="1")
    c = r.client()
    assert c.ask("T 1") == "RPRT 0\n" and r.radio.tx()
    time.sleep(0.6)
    assert c.ask("T 1") == "RPRT 0\n"
    assert until(lambda: not r.fake.tx, 0.9)


def test_unkey_on_term(rig):
    r = rig()
    c = r.client()
    assert c.ask("T 1") == "RPRT 0\n"
    r.proc.send_signal(signal.SIGTERM)
    assert r.proc.wait(5) == 0
    assert r.radio.commands[-1] == "RX;" and not r.fake.tx


def test_int_stops_it_too(rig):
    r = rig()
    r.proc.send_signal(signal.SIGINT)
    assert r.proc.wait(5) == 0
    assert r.radio.commands[-1] == "RX;"


def test_second_client_cannot_hold_key(rig):
    r = rig()
    a, b = r.client(), r.client()
    assert a.ask("T 1") == "RPRT 0\n"
    assert b.ask("f") == "7074000\n"
    a.close()
    assert until(lambda: not r.fake.tx and r.radio.commands[-1] == "RX;", 1)
    assert b.ask("t") == "0\n"


def test_unknown_command(rig):
    r = rig()
    c = r.client()
    assert c.ask("\\get_level STRENGTH") == "RPRT -11\n"
    assert c.ask("+\\get_level STRENGTH", 2) == "get_level: STRENGTH\nRPRT -11\n"
    c.sock.sendall(b"+\\get_l\xc3\xa9vel \xff\n")
    assert c.file.readline().startswith(b"get_l") and c.file.readline() == b"RPRT -11\n"
    assert c.ask("f") == "7074000\n"


def test_a_line_too_long_closes_the_connection(rig):
    r = rig()
    c = r.client()
    c.sock.sendall(b"F " + b"7" * 5000 + b"\n")
    try:
        assert c.file.read() == b""
    except ConnectionResetError:
        pass                                    # closed with bytes unread: closed all the same
    assert r.client().ask("f") == "7074000\n"


def test_a_radio_that_does_not_answer(rig):
    r = rig()
    c = r.client()
    r.fake.silent = True
    assert c.ask("f") == "RPRT -6\n"
    assert c.ask("+F 7102000", 2) == "set_freq: 7102000\nRPRT -6\n"
    r.fake.silent = False
    assert c.ask("f") == "7102000\n"


def test_vfo_split_power_and_state(rig):
    r = rig()
    c = r.client()
    assert c.ask("v") == "VFOA\n"
    assert c.ask("V VFOA") == "RPRT 0\n"
    assert c.ask("\\set_vfo VFOB") == "RPRT 0\n"
    assert c.ask("s", 2) == "0\nVFOA\n"
    assert c.ask("S 0 VFOA") == "RPRT 0\n"
    assert c.ask("\\chk_vfo") == "0\n"
    assert c.ask("\\get_powerstat") == "1\n"
    dump = c.ask("\\dump_state", rigctld.DUMP_STATE.count("\n"))
    assert dump == rigctld.DUMP_STATE
    assert dump.startswith("0\n2\n2\n150000.000000 30000000.000000 0x1ff -1 -1 0x3 0x3\n"
                           "0 0 0 0 0 0 0\n")
    assert c.ask("f") == "7074000\n"            # nothing of the dump is left over


@pytest.mark.parametrize("word", ["q", "Q", "\\quit"])
def test_quit_closes_the_connection(rig, word):
    r = rig()
    c = r.client()
    c.sock.sendall(word.encode() + b"\n")
    assert c.file.read() == b""


def test_cat_rigctl_client_understands_it(rig):
    r = rig()
    link = RigctlLink(lambda: socket.create_connection(("127.0.0.1", r.port), timeout=3))
    link.set_frequency(14074000)
    st = link.status()
    assert (st.freq, st.mode, st.tx) == (14074000, "digu", False)
    link.key()
    assert link.status().tx and r.fake.tx
    link.unkey()
    assert not r.radio.tx()
    link._drop()


def test_client_rule():
    assert rigctld.is_local_address is server.is_local_address
    assert not server.is_local_address("8.8.8.8")
    for ip in ("127.0.0.1", "192.168.1.5", "10.42.0.7", "100.100.1.1"):
        assert server.is_local_address(ip), ip


def test_a_refused_client_is_closed_unread():
    fake = FakeTX500MP()

    async def go():
        srv = rigctld.RigServer(Lab599(fake, timeout=0.05), bind="127.0.0.1", port=0, max_tx=60)
        srv.allow = lambda ip: False
        await srv.start()
        reader, writer = await asyncio.open_connection("127.0.0.1", srv.port)
        data = await asyncio.wait_for(reader.read(), 2)   # closed, nothing said
        writer.close()
        await srv.close()
        return data
    assert asyncio.run(go()) == b""
    assert fake.writes == [] and not fake.tx


@pytest.mark.parametrize("bad", [dict(CAT_DEVICE=""), dict(VARANNY_RIG_PORT="0"),
                                 dict(VARANNY_RIG_PORT="rig"), dict(RIGCTLD_MAX_TX_SECONDS="0"),
                                 dict(RIGCTLD_MAX_TX_SECONDS="601"), dict(CAT_BAUD="fast")])
def test_bad_settings_are_refused(bad):
    e = {"CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600"}
    e.update(bad)
    with pytest.raises(rigctld.ConfigError):
        rigctld.config(e)


def test_settings_defaults():
    c = rigctld.config({"CAT_DEVICE": "/dev/ttySC1"})
    assert (c.device, c.baud, c.port, c.bind, c.max_tx) == ("/dev/ttySC1", 9600, 4532, "0.0.0.0", 60)


def test_extended_forms_as_rigctld_4_6_2(rig):
    # The replies of the card's real rigctld (Hamlib 4.6.2, 2026-12-21), in form byte for byte.
    r = rig()
    c = r.client()
    assert c.ask("\\chk_vfo") == "0\n"
    assert c.ask("+\\chk_vfo") == "ChkVFO: 0\n"            # one line: no header, no RPRT
    assert c.ask("\\get_powerstat") == "1\n"
    assert c.ask("+\\get_powerstat", 3) == "get_powerstat:\nPower Status: 1\nRPRT 0\n"
    assert c.ask("+f", 3) == "get_freq:\nFrequency: 7074000\nRPRT 0\n"
    assert c.ask("+m", 4) == "get_mode:\nMode: PKTUSB\nPassband: 3000\nRPRT 0\n"
    assert c.ask("+v", 3) == "get_vfo:\nVFO: VFOA\nRPRT 0\n"
    assert c.ask("+s", 4) == "get_split_vfo:\nSplit: 0\nTX VFO: VFOA\nRPRT 0\n"
    assert c.ask("T 1") == "RPRT 0\n"
    assert c.ask("+T 0", 2) == "set_ptt: 0\nRPRT 0\n"
    assert c.ask("+M PKTUSB 3000", 2) == "set_mode: PKTUSB 3000\nRPRT 0\n"
    assert c.ask("F abc") == "RPRT -1\n"
    assert c.ask("+F abc", 2) == "set_freq: abc\nRPRT -1\n"   # an error: header, then RPRT


class StubCat:
    """Records what reaches the radio; the CAT calls are run by the test, in the order it picks."""

    def __init__(self):
        self.sent = []

    def key(self):
        self.sent.append("TX;")

    def unkey(self):
        self.sent.append("RX;")


@pytest.mark.parametrize("first", ["key", "unkey"])
@pytest.mark.parametrize("radio_order", ["as issued", "reversed"])
def test_key_and_unkey_from_two_clients_in_any_order(first, radio_order):
    # B's T 1 and C's T 0 come in together (on a radio in receive for "key"
    # first, keyed by A for "unkey" first), and their CAT calls reach the
    # radio in either order: threading.Lock promises none. Whatever the
    # order, the last command the radio got agrees with what the server says,
    # and a keyed radio has a running limit and a keyer.
    async def go():
        cat = StubCat()
        srv = rigctld.RigServer(cat, bind="127.0.0.1", port=0, max_tx=60)
        pending = []

        async def radio(fn, *args):
            fut = asyncio.get_running_loop().create_future()
            pending.append((fn, args, fut))
            return await fut

        async def wait_pending(n):
            for _ in range(1000):
                if len(pending) >= n:
                    return
                await asyncio.sleep(0)
            raise AssertionError(f"{len(pending)} CAT calls waiting, not {n}")

        def run_all(order):
            for fn, args, fut in order:
                fut.set_result(fn(*args))
            pending.clear()

        srv.radio = radio
        if first == "unkey":
            a = asyncio.ensure_future(srv.key("A"))
            await wait_pending(1)
            run_all(list(pending))
            await a
        ops = {"key": lambda: srv.key("B"), "unkey": srv.unkey}
        second = "unkey" if first == "key" else "key"
        tasks = [asyncio.ensure_future(ops[first]())]
        await wait_pending(1)
        tasks.append(asyncio.ensure_future(ops[second]()))
        await wait_pending(2)
        run_all(pending[::-1] if radio_order == "reversed" else list(pending))
        await asyncio.gather(*tasks)
        last = cat.sent[-1] if cat.sent else None
        state = (srv.keyed, srv._limit_task is not None and not srv._limit_task.done(),
                 bool(srv.keyers))
        if srv._limit_task:
            srv._limit_task.cancel()
        return last, state
    last, (keyed, limit_running, has_keyer) = asyncio.run(go())
    assert last == ("TX;" if keyed else "RX;")
    if keyed:
        assert limit_running and has_keyer


# Whether the radio answers, on record.

def says(path, word):
    return lambda: path.exists() and path.read_text() == word + "\n"


def test_the_record_follows_the_radio_from_the_start(rig, tmp_path):
    path = tmp_path / "rig-status"
    r = rig(TCI_RIG_STATUS=str(path))
    assert says(path, "connected")()
    c = r.client()
    r.fake.silent = True
    assert c.ask("f") == "RPRT -6\n"
    assert says(path, "disconnected")()
    r.fake.silent = False
    assert c.ask("f") == "7074000\n"
    assert says(path, "connected")()


def test_a_radio_that_never_answered_leaves_no_record(rig, tmp_path):
    path = tmp_path / "rig-status"
    r = rig(FakeTX500MP(silent=True), wait=False, TCI_RIG_STATUS=str(path))
    assert r.proc.wait(10) == 1
    assert not path.exists()


def on_server(path, body, *, idle_poll=0.05):
    """Runs body(srv, fake) on a rig control in this process."""
    fake = FakeTX500MP(mode=6)

    async def go():
        srv = rigctld.RigServer(Lab599(fake, timeout=0.05), bind="127.0.0.1", port=0, max_tx=60,
                                idle_poll=idle_poll, rig_status=RigStatus(str(path), rigctld.log))
        await srv.start()
        try:
            await body(srv, fake)
        finally:
            await srv.close()
        n = len(fake.writes)
        await asyncio.sleep(idle_poll * 3 if idle_poll < 1 else 0)
        assert len(fake.writes) == n                        # nothing is read after close
        assert asyncio.all_tasks() == {asyncio.current_task()}
    asyncio.run(go())
    return fake


async def wait_for(cond, timeout=2.0):
    end = time.monotonic() + timeout
    while not cond() and time.monotonic() < end:
        await asyncio.sleep(0.01)
    return cond()


def answer_lines(caplog):
    return [r.getMessage() for r in caplog.records if "answer" in r.getMessage()]


def test_a_quiet_radio_is_read_and_each_change_is_noted_and_said_once(tmp_path, caplog):
    caplog.set_level(logging.INFO)
    path = tmp_path / "rig-status"

    async def body(srv, fake):
        assert await wait_for(says(path, "connected"))
        fake.silent = True
        assert await wait_for(says(path, "disconnected"))
        assert (await srv.command("f", "me", "me")) == "RPRT -6\n"     # said already
        n = fake.writes.count("IF;")
        assert await wait_for(lambda: fake.writes.count("IF;") >= n + 2)
        fake.silent = False
        assert await wait_for(says(path, "connected"))
        assert (await srv.command("f", "me", "me")) == "7074000\n"
    fake = on_server(path, body)
    assert set(fake.writes) == {"IF;"}
    assert answer_lines(caplog) == ["the radio does not answer: no reply to 'IF;' in 0.05 s",
                                    "the radio answers again"]


@pytest.mark.parametrize("line", ["t", "m", "v", "s", "\\chk_vfo", "\\get_powerstat",
                                  "\\dump_state", "T 0", "M USB 0"])
def test_a_command_the_radio_did_not_answer_does_not_say_it_answers(tmp_path, caplog, line):
    # What is answered from memory, and what is sent without an answer to wait for.
    caplog.set_level(logging.INFO)
    path = tmp_path / "rig-status"

    async def body(srv, fake):
        fake.silent = True
        assert (await srv.command("f", "me", "me")) == "RPRT -6\n"
        assert not (await srv.command(line, "me", "me")).startswith("RPRT -")
        assert says(path, "disconnected")()
    on_server(path, body, idle_poll=5.0)
    assert len(answer_lines(caplog)) == 1


def test_a_radio_in_use_is_not_read_beside_the_commands(tmp_path):
    async def body(srv, fake):
        for _ in range(20):
            await srv.command("M USB 0", "me", "me")
            await asyncio.sleep(0.02)
        assert "IF;" not in fake.writes
        assert await wait_for(lambda: "IF;" in fake.writes)
    on_server(tmp_path / "rig-status", body, idle_poll=0.2)


def test_a_keyed_radio_is_not_read(tmp_path):
    async def body(srv, fake):
        assert (await srv.command("T 1", "me", "me")) == "RPRT 0\n"
        n = len(fake.writes)
        await asyncio.sleep(0.3)
        assert fake.tx and len(fake.writes) == n
        assert (await srv.command("T 0", "me", "me")) == "RPRT 0\n"
        assert await wait_for(lambda: len(fake.writes) > n + 1)
    on_server(tmp_path / "rig-status", body)


def test_a_read_that_waited_for_the_port_is_dropped_when_the_radio_was_keyed(tmp_path):
    async def body(srv, fake):
        srv._cat_lock.acquire()
        await asyncio.sleep(0.15)               # the server's own read waits for the port
        srv.keyed = True
        srv._cat_lock.release()
        await asyncio.sleep(0.1)
        assert fake.writes == []
        srv.keyed = False
    on_server(tmp_path / "rig-status", body)


def test_a_read_that_waits_for_the_port_at_close_is_dropped(tmp_path):
    fake = FakeTX500MP(mode=6)

    async def go():
        srv = rigctld.RigServer(Lab599(fake, timeout=0.05), bind="127.0.0.1", port=0, max_tx=60,
                                idle_poll=0.02)
        await srv.start()
        srv._cat_lock.acquire()
        await asyncio.sleep(0.1)
        await srv.close()
        srv._cat_lock.release()
        await asyncio.sleep(0.1)
        assert fake.writes == []
    asyncio.run(go())


@pytest.mark.parametrize("reader", ["idle read", "read back"])
def test_no_status_read_comes_before_the_unkey_that_is_waiting(tmp_path, monkeypatch, reader):
    # The radio still transmits between unkey() and its RX;. A status read
    # that is due then would hold the port, and the RX; with it.
    monkeypatch.setattr(rigctld, "READ_BACK_SECONDS", 0.1)

    async def body(srv, fake):
        read_waits = asyncio.Event()
        radio = srv.radio

        async def rx_after_the_read(fn, *args):
            # The RX; is handed over behind the read, as in a busy event loop.
            if fn == srv._send_unkey:
                await asyncio.wait_for(read_waits.wait(), 2)
                await asyncio.sleep(0.05)
            elif fn != srv._send_key:
                read_waits.set()
            return await radio(fn, *args)
        if reader == "read back":
            assert (await srv.command("F 7102000", "me", "me")) == "RPRT 0\n"
        assert (await srv.command("T 1", "me", "me")) == "RPRT 0\n"
        n = len(fake.writes)
        srv.radio = rx_after_the_read
        srv._cat_lock.acquire()
        unkey = asyncio.ensure_future(srv.unkey())
        try:
            await asyncio.wait_for(read_waits.wait(), 2)
            await asyncio.sleep(0.1)            # both wait for the port
            assert fake.tx and len(fake.writes) == n
        finally:
            srv._cat_lock.release()
        assert await unkey
        assert fake.writes[n] == "RX;" and not fake.tx
        if reader == "idle read":               # and the reads go on afterwards
            assert await wait_for(lambda: "IF;" in fake.writes[n:])
    on_server(tmp_path / "rig-status", body, idle_poll=0.05 if reader == "idle read" else 5.0)


def test_an_unkey_the_radio_does_not_take_is_noted(tmp_path, caplog):
    caplog.set_level(logging.INFO)
    path = tmp_path / "rig-status"

    async def body(srv, fake):
        assert (await srv.command("f", "me", "me")) == "7074000\n"
        assert says(path, "connected")()

        def refused():
            raise CatError("no reply")
        srv.cat.unkey = refused
        assert (await srv.command("T 0", "me", "me")) == "RPRT -6\n"
        assert says(path, "disconnected")()
    on_server(path, body, idle_poll=5.0)
    assert answer_lines(caplog) == ["the radio does not answer: no reply"]


def test_an_answer_that_breaks_the_read_does_not_end_the_reads(tmp_path, caplog):
    caplog.set_level(logging.INFO)
    path = tmp_path / "rig-status"

    async def body(srv, fake):
        assert await wait_for(says(path, "connected"))
        status, calls = srv.cat.status, []

        def broken():
            calls.append(1)
            return int(float("inf"))
        srv.cat.status = broken
        assert await wait_for(says(path, "disconnected"))
        assert await wait_for(lambda: len(calls) >= 3)
        srv.cat.status = status
        assert await wait_for(says(path, "connected"))
    on_server(path, body)
    said = answer_lines(caplog)
    assert len(said) == 2 and "OverflowError" in said[0] and said[1] == "the radio answers again"
