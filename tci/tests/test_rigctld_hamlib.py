"""link705tci.rigctld for a radio driven through Hamlib (the QMX+).

The card's rig control starts Hamlib's own rigctld on 127.0.0.1, on a port of
its own choosing, and stands in front of it: what guards the TX-500MP guards
this radio too, and the mode a client sets becomes the radio's own digital
mode (HAMLIB_DIGU). RadioMail sets PKTUSB, which Hamlib sends to the QMX+ as
MD9;, where it gave no decodable signal; its digital mode is PKTLSB.

rigctld is a stand-in here, a program that keeps what it was told in a file.
"""
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

import pytest

from link705tci import rigctld
from link705tci.ptt import rigctld_args
from test_rigctld import TCI, Client, free_port, until

FAKE = r'''#!%(python)s
import os, signal, socketserver, sys, threading
log = open(%(log)r, "a", buffering=1)
args = sys.argv[1:]
log.write("start " + " ".join(args) + "\n")
if os.path.exists(%(log)r + ".silent"):
    signal.pause()
def term(*_):
    log.write("TERM\n")
    os._exit(0)
signal.signal(signal.SIGTERM, term)
state = {"freq": "7074000", "mode": "PKTUSB", "ptt": "0"}
class H(socketserver.StreamRequestHandler):
    def handle(self):
        for raw in self.rfile:
            words = raw.decode().strip().lstrip("+\\").split()
            log.write(" ".join(words) + "\n")
            name, rest = words[0], words[1:]
            out = name + ":\n"
            if name == "set_freq": state["freq"] = rest[0]
            elif name == "set_mode": state["mode"] = rest[0]
            elif name == "set_ptt": state["ptt"] = rest[0]
            elif name == "get_freq": out += "Frequency: " + state["freq"] + "\n"
            elif name == "get_mode": out += "Mode: " + state["mode"] + "\nPassband: 3000\n"
            elif name == "get_ptt": out += "PTT: " + state["ptt"] + "\n"
            code = "-6" if os.path.exists(%(log)r + ".deaf") else "0"
            self.wfile.write((out + "RPRT " + code + "\n").encode())
class S(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
S((args[args.index("-T") + 1], int(args[args.index("-t") + 1])), H).serve_forever()
'''


class Rig:
    def __init__(self, tmp, env, silent=False, deaf=False):
        self.log = tmp / "rigctld.log"
        self.log.write_text("")
        if silent:
            Path(str(self.log) + ".silent").touch()
        if deaf:
            Path(str(self.log) + ".deaf").touch()
        prog = tmp / "rigctld"
        prog.write_text(FAKE % {"python": sys.executable, "log": str(self.log)})
        prog.chmod(0o755)
        self.port = free_port()
        e = dict(os.environ, PYTHONPATH=str(TCI), CAT_DRIVER="hamlib", CAT_DEVICE="/dev/serial/by-id/usb-QMX",
                 CAT_BAUD="115200", HAMLIB_MODEL="2057", HAMLIB_DIGU="PKTLSB", HAMLIB_DIGL="none",
                 TCI_RIGCTLD=str(prog), VARANNY_RIG_PORT=str(self.port), RIGCTLD_BIND="127.0.0.1")
        e.update(env)
        self.proc = subprocess.Popen([sys.executable, "-B", "-m", "link705tci.rigctld"], env=e,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)

    def lines(self):
        return self.log.read_text().splitlines()

    def backend(self):
        """The arguments the stand-in was started with."""
        return self.lines()[0].split()[1:]

    def backend_gone(self):
        port = int(self.backend()[self.backend().index("-t") + 1])
        try:
            socket.create_connection(("127.0.0.1", port), timeout=1).close()
            return False
        except OSError:
            return True

    def listening(self):
        try:
            socket.create_connection(("127.0.0.1", self.port), timeout=1).close()
            return True
        except OSError:
            return False

    def ended(self, timeout=8):
        """Waits for the rig control to end; its exit code and what it said."""
        _, err = self.proc.communicate(timeout=timeout)
        return self.proc.returncode, err

    def ptt(self):
        return [x for x in self.lines() if x.startswith("set_ptt")]


@pytest.fixture
def rig(tmp_path):
    made = []

    def start(wait=True, silent=False, deaf=False, **env):
        r = Rig(tmp_path, env, silent, deaf)
        made.append(r)
        if wait and not until(r.listening, 10):
            r.proc.kill()
            pytest.fail(f"not listening: {r.proc.communicate()[1]}")
        return r
    yield start
    for r in made:
        if r.proc.poll() is None:
            r.proc.terminate()
            try:
                r.proc.communicate(timeout=8)
            except subprocess.TimeoutExpired:
                r.proc.kill()
                r.proc.communicate()


def test_starts_rigctld_on_localhost_in_the_digital_mode_and_in_receive(rig):
    r = rig()
    a = r.backend()
    port = a[a.index("-t") + 1]
    assert a == ["-m", "2057", "-r", "/dev/serial/by-id/usb-QMX", "-s", "115200", "-T", "127.0.0.1",
                 "-t", port, *rigctld_args("RIG", "/dev/serial/by-id/usb-QMX", 2057)]
    assert int(port) != r.port
    assert "set_mode PKTLSB 0" in r.lines() and r.ptt() == ["set_ptt 0"]


def test_rts_as_the_ptt_line_is_given_to_rigctld(rig):
    r = rig(CAT_PTT="RTS")
    assert r.backend()[-5:] == ["-p", "/dev/serial/by-id/usb-QMX", "-P", "RTS", "--set-conf=serial_handshake=None,dtr_state=OFF"]


def test_with_no_ptt_method_keying_is_only_remembered(rig):
    r = rig(CAT_PTT="NONE")
    c = Client(r.port)
    assert c.ask("t") == "0\n"
    assert c.ask("T 1") == "RPRT 0\n"
    assert c.ask("t") == "1\n"
    assert c.ask("T 0") == "RPRT 0\n"
    assert c.ask("t") == "0\n"
    c.close()
    r.proc.terminate()
    assert r.ended()[0] == 0
    assert not [x for x in r.lines()[1:] if "ptt" in x]


def test_the_program_is_the_cards_own_hamlib():
    c = rigctld.config(dict(CAT_DEVICE="/dev/x"))
    assert (c.program, c.ptt) == ("/usr/local/lib/link705/hamlib/rigctld", "RIG")


@pytest.mark.parametrize("model", ["2050", "2060"])
def test_a_lab599_radio_is_keyed_by_cat_whatever_is_set(model):
    e = dict(CAT_DRIVER="hamlib", CAT_DEVICE="/dev/x", HAMLIB_MODEL=model, CAT_PTT="NONE")
    assert rigctld.config(e).ptt == "RIG"


@pytest.mark.parametrize("asked", ["PKTUSB 3000", "USB 0", "PKTLSB 0", "FM 0"])
def test_every_mode_becomes_the_radios_digital_mode(rig, asked):
    r = rig()
    c = Client(r.port)
    before = len(r.lines())
    assert c.ask(f"\\set_mode {asked}") == "RPRT 0\n"
    assert r.lines()[before:] == ["set_mode PKTLSB 0"]
    assert c.ask("m", 2) == "PKTUSB\n3000\n"
    c.close()


@pytest.mark.parametrize("cw", ["CW", "CWR", "cw"])
def test_cw_is_refused(rig, cw):
    r = rig()
    c = Client(r.port)
    before = len(r.lines())
    assert c.ask(f"M {cw} 0") == "RPRT -9\n"
    assert r.lines()[before:] == []
    c.close()


def test_frequency_and_key_reach_the_radio(rig):
    r = rig()
    c = Client(r.port)
    assert c.ask("F 7100000") == "RPRT 0\n"
    assert c.ask("f") == "7100000\n"
    assert c.ask("T 1") == "RPRT 0\n"
    assert c.ask("t") == "1\n"
    assert c.ask("T 0") == "RPRT 0\n"
    assert r.ptt() == ["set_ptt 0", "set_ptt 1", "set_ptt 0"]
    c.close()


def test_unkeyed_when_the_client_goes(rig):
    r = rig()
    c = Client(r.port)
    c.ask("T 1")
    c.close()
    assert until(lambda: r.ptt()[-1] == "set_ptt 0" and len(r.ptt()) == 3, 3)


def test_unkeyed_at_the_limit(rig):
    r = rig(RIGCTLD_MAX_TX_SECONDS="1")
    c = Client(r.port)
    c.ask("T 1")
    assert until(lambda: len(r.ptt()) == 3 and r.ptt()[-1] == "set_ptt 0", 4)
    c.close()


@pytest.mark.parametrize("sig", [signal.SIGTERM, signal.SIGINT])
def test_a_stop_unkeys_first_and_then_ends_rigctld(rig, sig):
    r = rig()
    c = Client(r.port)
    c.ask("T 1")
    r.proc.send_signal(sig)
    code, _ = r.ended()
    assert code == 0
    assert r.lines()[-1] == "TERM" and r.ptt()[-1] == "set_ptt 0"
    assert r.backend_gone()
    c.close()


def test_rigctld_ending_by_itself_ends_the_rig_control(rig):
    r = rig()
    pid = int(subprocess.run(["pgrep", "-P", str(r.proc.pid)], capture_output=True, text=True).stdout.split()[0])
    os.kill(pid, signal.SIGKILL)
    code, err = r.ended()
    assert code == 1 and "rigctld ended" in err
    assert not r.listening()


def test_a_stop_while_rigctld_is_still_starting_leaves_nothing(rig):
    r = rig(wait=False, silent=True)
    assert until(lambda: r.lines(), 5)
    t0 = time.monotonic()
    r.proc.terminate()
    r.ended()
    assert time.monotonic() - t0 < 5
    assert subprocess.run(["pgrep", "-f", str(r.log.parent / "rigctld")], capture_output=True).stdout == b""


def test_a_radio_that_does_not_answer_is_exit_1_and_rigctld_is_ended(rig):
    r = rig(wait=False, deaf=True)
    code, err = r.ended()
    assert code == 1 and "RPRT -6" in err
    assert r.backend_gone()


def test_a_rigctld_that_is_not_there_is_exit_1(rig):
    code, err = rig(wait=False, TCI_RIGCTLD="/nonexistent/rigctld").ended()
    assert code == 1 and "/nonexistent/rigctld" in err


@pytest.mark.parametrize("bad", [dict(HAMLIB_MODEL=""), dict(HAMLIB_DIGU="none"), dict(HAMLIB_DIGU="CW"),
                                 dict(CAT_DRIVER="yaesu"), dict(CAT_PTT="CAT")])
def test_bad_settings_are_refused(bad):
    e = dict(CAT_DRIVER="hamlib", CAT_DEVICE="/dev/x", HAMLIB_MODEL="2057", HAMLIB_DIGU="PKTLSB")
    e.update(bad)
    with pytest.raises(rigctld.ConfigError):
        rigctld.config(e)
