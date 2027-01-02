"""Tests for deploy/tcibridge-bin/rigctld.py: the filter TCIBridge starts in
place of Hamlib's rigctld. The real rigctld here is a pretend one that records
how it was started and every line it was sent. No serial port is opened."""
import json
import os
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
FILTER = REPO / "deploy" / "tcibridge-bin" / "rigctld.py"

PRETEND = r'''#!%s -I
import json, os, signal, socket, sys, threading
d = os.environ["PRETEND_DIR"]
argv = sys.argv[1:]
json.dump(argv, open(os.path.join(d, "argv"), "w"))
def ended(*_):
    open(os.path.join(d, "ended"), "w").close()
    os._exit(0)
signal.signal(signal.SIGTERM, ended)
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(argv[argv.index("-t") + 1])))
s.listen(8)
def serve(c):
    f = c.makefile("rwb")
    for raw in f:
        line = raw.decode().strip()
        with open(os.path.join(d, "lines"), "a") as log:
            log.write(line + "\n")
        word = line.split()[0] if line.split() else ""
        if line == "T 0" and os.path.exists(os.path.join(d, "t0-fails")):
            f.write(b"RPRT -5\n")
            f.flush()
            continue
        # A raw command in the extended form, as Hamlib 5's rigctld answers it
        # (bench, 2027-01-01): the radio's answer ends with a NUL and no line
        # end, and a radio that says nothing leaves "Reply: " with the report.
        if line == "+w FL;":
            quiet = os.path.exists(os.path.join(d, "fl-silent"))
            f.write(b"send_cmd: FL;\nReply: " + (b"" if quiet else b"FL00;\x00") + b"RPRT 0\n")
            f.flush()
            continue
        if line.startswith("+W "):
            f.write(b"send_cmd_rx: " + line[3:].encode() + b"\nReply: \x00RPRT 0\n")
            f.flush()
            continue
        f.write({"f": b"14074000\n", "m": b"USB\n2400\n", "t": b"0\n"}.get(word, b"RPRT 0\n"))
        f.flush()
while True:
    c, _ = s.accept()
    threading.Thread(target=serve, args=(c,), daemon=True).start()
'''


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class Run:
    def __init__(self, tmp_path, model, extra=(), limit="180", keep_start=False):
        self.dir = tmp_path
        pretend = tmp_path / "real-rigctld"
        pretend.write_text(PRETEND % sys.executable)
        pretend.chmod(0o755)
        self.port = free_port()
        env = dict(os.environ, LINK705_REAL_RIGCTLD=str(pretend), LINK705_MAX_TX=limit,
                   LINK705_FILTER_LOG=str(tmp_path / "filter.log"), PRETEND_DIR=str(tmp_path))
        self.proc = subprocess.Popen(
            [sys.executable, "-I", str(FILTER), "-m", str(model), "-t", str(self.port),
             "-T", "127.0.0.1", *extra], env=env)
        until = time.time() + 10
        while time.time() < until:
            try:
                socket.create_connection(("127.0.0.1", self.port), 0.2).close()
                break
            except OSError:
                assert self.proc.poll() is None, "the filter ended at once"
                time.sleep(0.05)
        else:
            raise AssertionError("the filter never listened")
        if not keep_start:
            # The filter starts by putting the radio in receive: that T 0 is
            # not part of what a test sends (keep_start: the test wants it).
            assert self.wait_sent("T 0", 5), "the filter did not start with T 0"
            (self.dir / "lines").write_text("")

    def connect(self):
        return socket.create_connection(("127.0.0.1", self.port), 5).makefile("rwb")

    def ask(self, line, lines=1, f=None):
        own = f is None
        f = f or self.connect()
        f.write(line.encode() + b"\n")
        f.flush()
        answer = [f.readline().decode().strip() for _ in range(lines)]
        if own:
            f.close()
        return answer

    def sent(self):
        try:
            return (self.dir / "lines").read_text().splitlines()
        except FileNotFoundError:
            return []

    def argv(self):
        return json.loads((self.dir / "argv").read_text())

    def wait_sent(self, line, seconds=5):
        until = time.time() + seconds
        while time.time() < until:
            if line in self.sent():
                return True
            time.sleep(0.05)
        return False

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(5)
            except subprocess.TimeoutExpired:
                self.proc.kill()


@pytest.fixture
def run(tmp_path):
    made = []

    def start(model, extra=(), limit="180"):
        r = Run(tmp_path, model, extra, limit)
        made.append(r)
        return r
    yield start
    for r in made:
        r.stop()


def test_passes_frequency_mode_and_ptt(run):
    r = run(2060)
    f = r.connect()
    assert r.ask("f", f=f) == ["14074000"]
    assert r.ask("m", 2, f=f) == ["USB", "2400"]
    assert r.ask("t", f=f) == ["0"]
    assert r.ask("F 14074000", f=f) == ["RPRT 0"]
    assert r.ask("M PKTUSB -1", f=f) == ["RPRT 0"]
    assert r.ask("T 1", f=f) == ["RPRT 0"]
    assert r.ask("T 0", f=f) == ["RPRT 0"]
    f.close()
    assert r.sent() == ["f", "m", "t", "F 14074000", "M PKTUSB -1", "T 1", "T 0"]


@pytest.mark.parametrize("model", [1, 2050, 2060, 3073])
def test_cw_is_refused_for_every_model(run, model):
    r = run(model)
    for line in ("M CW 0", "M CWR 0", "M cw -1"):
        assert r.ask(line) == ["RPRT -1"], line
    # The long form: refused as CW, or for a Lab599 radio as a line it never gets.
    for line in ("\\set_mode CW 0", "\\set_mode CWR 500"):
        assert r.ask(line) == (["RPRT -11"] if model in (2050, 2060) else ["RPRT -1"]), line
    assert r.ask("M USB 0") == ["RPRT 0"]
    assert r.sent() == ["M USB 0"]


@pytest.mark.parametrize("model", [2050, 2060])
def test_lab599_gets_only_frequency_mode_and_ptt(run, model):
    r = run(model)
    for line in ("L RFPOWER 0.5", "l RFPOWER", "w PC;", "\\dump_caps", "\\set_level RFPOWER 1",
                 "V VFOB", "\\send_cmd MD3;", "", "J 100"):
        assert r.ask(line) == ["RPRT -11"], line
    assert r.sent() == []


# --- the TX-500MP's receive filter, chosen by number ---

def test_tx500mp_reads_and_sets_its_receive_filter(run):
    r = run(2060)
    f = r.connect()
    assert r.ask("+w FL;", 2, f=f) == ["send_cmd: FL;", "Reply: FL00;\x00RPRT 0"]
    assert r.ask("+W FL11; 0", 2, f=f) == ["send_cmd_rx: FL11; 0", "Reply: \x00RPRT 0"]
    assert r.ask("f", f=f) == ["14074000"]          # the answers are still in step
    (r.dir / "fl-silent").touch()                   # a radio that says nothing to FL;
    assert r.ask("+w FL;", 2, f=f) == ["send_cmd: FL;", "Reply: RPRT 0"]
    assert r.ask("t", f=f) == ["0"]
    f.close()
    assert r.sent() == ["+w FL;", "+W FL11; 0", "f", "+w FL;", "t"]
    assert "receive filter set (+W FL11; 0)" in (r.dir / "filter.log").read_text()


RAW_BUT_NOT_THE_FILTER = (
    "w FL;", "W FL11; 0", "+w FL", "+w FL;FL;", "+w FL11;", "+W FL11;", "+W FL11; 5", "+W FL11; 00",
    "+W FL41; 0", "+W FL12; 0", "+W FL1; 0", "+W FL111; 0", "+w MD3;", "+W MD3; 0", "+w TX;", "+W TX; 0",
    "+W FL11;TX; 0", "+w FL; T 1", "+w FL; +w FL;", "+\\send_cmd FL;", "+f", "+T 1", "+M CW 0", "+w fl;",
    "+W FL11; 0 0", "\\send_cmd_rx FL11; 0")


def test_tx500mp_gets_no_other_raw_command(run):
    r = run(2060)
    for line in RAW_BUT_NOT_THE_FILTER:
        assert r.ask(line) == ["RPRT -11"], line
    assert r.sent() == []


@pytest.mark.parametrize("model", [1, 2050, 3073])
def test_the_filter_lines_are_for_the_tx500mp_alone(run, model):
    r = run(model)
    for line in ("+w FL;", "+W FL11; 0"):
        assert r.ask(line) == ["RPRT -11"], line
    assert r.sent() == []


def test_another_model_gets_levels(run):
    r = run(3073)
    assert r.ask("L RFPOWER 0.5") == ["RPRT 0"]
    assert r.sent() == ["L RFPOWER 0.5"]


@pytest.mark.parametrize("model", [2050, 2060])
@pytest.mark.parametrize("ptt", ["RTS", "DTR", "RIG"])
def test_lab599_ptt_is_always_by_cat(run, model, ptt):
    r = run(model, ("-r", "/dev/ttyX", "-s", "9600", "-P", ptt))
    argv = r.argv()
    assert "-P" not in argv and ptt not in argv
    assert "--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF" in argv
    assert argv[argv.index("-r") + 1] == "/dev/ttyX" and argv[argv.index("-s") + 1] == "9600"
    assert argv[argv.index("-m") + 1] == str(model)


def test_another_model_keeps_the_line_its_ptt_uses(run):
    r = run(3073, ("-r", "/dev/ttyX", "-s", "19200", "-P", "RTS"))
    argv = r.argv()
    assert argv[argv.index("-P") + 1] == "RTS"
    assert "--set-conf=serial_handshake=None,dtr_state=OFF" in argv
    assert not any("rts_state" in a for a in argv)


def test_another_model_without_a_ptt_line_has_both_held_off(run):
    r = run(3073, ("-r", "/dev/ttyX", "-s", "19200"))
    assert "--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF" in r.argv()


def test_without_a_serial_port_no_line_is_set(run):
    r = run(1)
    assert not any(a.startswith("--set-conf") for a in r.argv())


def test_the_real_rigctld_gets_a_port_of_its_own_on_this_machine(run):
    r = run(2060)
    argv = r.argv()
    assert argv[argv.index("-t") + 1] != str(r.port)
    assert argv[argv.index("-T") + 1] == "127.0.0.1"


def test_the_limit_unkeys(run):
    r = run(2060, limit="1")
    f = r.connect()
    assert r.ask("T 1", f=f) == ["RPRT 0"]
    assert r.wait_sent("T 0", 4)
    assert r.sent() == ["T 1", "T 0"]
    f.close()


def test_a_connection_that_closes_keyed_unkeys(run):
    r = run(2060)
    f = r.connect()
    assert r.ask("T 1", f=f) == ["RPRT 0"]
    f.close()
    assert r.wait_sent("T 0")


def test_a_connection_that_closes_in_receive_sends_nothing(run):
    r = run(2060)
    f = r.connect()
    r.ask("T 1", f=f)
    r.ask("T 0", f=f)
    f.close()
    time.sleep(0.5)
    assert r.sent() == ["T 1", "T 0"]


def test_term_unkeys_and_ends_the_real_rigctld(run):
    r = run(2060)
    f = r.connect()
    r.ask("T 1", f=f)
    r.proc.send_signal(signal.SIGTERM)
    assert r.proc.wait(8) == 0
    assert r.sent() == ["T 1", "T 0"]
    assert (r.dir / "ended").exists()


@pytest.mark.skipif(sys.platform != "linux", reason="the parent-death signal is Linux's")
def test_killed_the_real_rigctld_still_ends(run):
    r = run(2060)
    r.proc.kill()
    r.proc.wait(5)
    until = time.time() + 5
    while time.time() < until and not (r.dir / "ended").exists():
        time.sleep(0.05)
    assert (r.dir / "ended").exists()


def test_the_real_rigctld_ending_ends_the_filter(run, tmp_path):
    r = run(2060)
    subprocess.run(["pkill", "-TERM", "-f", str(tmp_path / "real-rigctld")], check=False)
    assert r.proc.wait(8) is not None


# --- one line, one command: only the lines TCIBridge sends are passed on ---

SMUGGLED = ["F 14074000 M CW 0", "f M CWR 0", "+M CW 0", "MCW 0", "X CW 0", "\\set_split_mode CW 0",
            "w MD3;", "b MD3;", "F 7074000 T 1", "f T 1", "\\set_ptt 1", "+T 1", "M USB 0 T 1",
            "F 14074000 F 7074000", "M USB", "T 1 1", "T 9"]


@pytest.mark.parametrize("model", [1, 2050, 2060, 3073])
def test_a_line_with_more_than_one_command_or_another_spelling_never_reaches_the_radio(run, model):
    r = run(model)
    for line in SMUGGLED:
        answer = r.ask(line)
        assert answer in (["RPRT -1"], ["RPRT -11"]), (line, answer)
    assert r.sent() == []
    # Nothing of it left the radio taken as keyed: closing sends no T 0.
    time.sleep(0.5)
    assert r.sent() == []


@pytest.mark.parametrize("model", [1, 3073])
def test_another_model_gets_what_tcibridge_sends_and_nothing_else(run, model):
    r = run(model)
    f = r.connect()
    for line in ("F 14074000", "M PKTUSB -1", "M USB 0", "L RFPOWER 0.50", "T 3", "T 0"):
        assert r.ask(line, f=f) == ["RPRT 0"], line
    for line in ("l RFPOWER", "\\dump_caps", "V VFOB", "\\send_cmd MD3;", "J 100", "L RFPOWER 0.5 T 1"):
        assert r.ask(line, f=f) == ["RPRT -11"], line
    f.close()
    assert r.sent() == ["F 14074000", "M PKTUSB -1", "M USB 0", "L RFPOWER 0.50", "T 3", "T 0"]


# --- the radio is taken as unkeyed only when rigctld says so ---

def test_the_filter_starts_by_putting_the_radio_in_receive(tmp_path):
    r = Run(tmp_path, 2060, keep_start=True)
    try:
        assert r.wait_sent("T 0", 3)
        assert r.sent() == ["T 0"]
        time.sleep(1.5)
        assert r.sent() == ["T 0"]          # once, also when nothing is keyed
    finally:
        r.stop()


def test_the_limit_keeps_trying_until_rigctld_confirms(run):
    r = run(2060, limit="1")
    (r.dir / "t0-fails").touch()
    f = r.connect()
    assert r.ask("T 1", f=f) == ["RPRT 0"]
    until = time.time() + 6
    while time.time() < until and r.sent().count("T 0") < 3:
        time.sleep(0.1)
    assert r.sent().count("T 0") >= 3, r.sent()     # a refused unkey is tried again
    (r.dir / "t0-fails").unlink()
    time.sleep(2.5)                                 # the next try succeeds
    n = r.sent().count("T 0")
    time.sleep(2)
    assert r.sent().count("T 0") == n               # and that was the last
    f.close()


def test_an_unkey_rigctld_refuses_leaves_the_limit_running(run):
    r = run(2060, limit="2")
    (r.dir / "t0-fails").touch()
    f = r.connect()
    assert r.ask("T 1", f=f) == ["RPRT 0"]
    assert r.ask("T 0", f=f) == ["RPRT -5"]         # the program's own unkey did not work
    (r.dir / "t0-fails").unlink()
    until = time.time() + 6
    while time.time() < until and r.sent().count("T 0") < 2:
        time.sleep(0.1)
    assert r.sent() == ["T 1", "T 0", "T 0"]        # so the limit still unkeys
    f.close()


def test_a_connection_that_closes_after_a_refused_unkey_is_unkeyed_until_confirmed(run):
    r = run(2060)
    (r.dir / "t0-fails").touch()
    f = r.connect()
    r.ask("T 1", f=f)
    f.close()
    until = time.time() + 6
    while time.time() < until and r.sent().count("T 0") < 2:
        time.sleep(0.1)
    assert r.sent().count("T 0") >= 2, r.sent()
    (r.dir / "t0-fails").unlink()


@pytest.mark.parametrize("given, used", [("0", "1"), ("-5", "1"), ("0.2", "1"), ("100000", "600"),
                                         ("inf", "600"), ("nan", "180"), ("soon", "180"), ("", "180"),
                                         ("45", "45")])
def test_the_limit_is_kept_between_1_and_600_seconds(run, given, used):
    r = run(2060, limit=given)
    assert "(the limit is %s s)" % used in (r.dir / "filter.log").read_text()
