"""The command, run as a package runs it: python3 -m link705station.

HOME is a pretend one with the real station and pages and pretend launchers;
their times are the real ones. Every station has a port of its own on this
computer.
"""
import http.client
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time

import pytest
from conftest import ROOT
from test_runner import (SERVE, SOON, alive, running, served, shack, unwritable,  # noqa: F401
                         until)
from test_station import furnish

from link705station import __main__ as command
from link705station import runner, system

# Read by every Python started with HOME/lib/station on its path. A slow
# computer may take long to list its processes. While the file "stays" is
# there the record can be neither removed nor replaced.
SITE = """\
import os
TOP = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(__file__))))
def unless_it_stays(does):
    def do(*names, **more):
        if str(names[-1]).endswith("/runner.json") and os.path.exists(TOP + "/stays"):
            raise PermissionError(1, "Operation not permitted", str(names[-1]))
        return does(*names, **more)
    return do
os.unlink, os.replace = unless_it_stays(os.unlink), unless_it_stays(os.replace)
from link705station import procs
procs.PS_LIMIT = 30
if "TEST_LOCK_WAIT" in os.environ:
    from link705station import runner
    runner.LOCK_WAIT = float(os.environ["TEST_LOCK_WAIT"])
"""
SLOW_END = SERVE.replace("trap '", """trap 'echo "$name ending" >> "$top/log"; sleep 1; """)
# It goes on when nobody reads what it says any more: the shell itself says
# something when a program of its own is ended.
QUIET = "exec >/dev/null 2>&1\n" + SERVE
host_name = system.host_name    # the shack has a name of its own
PRECHECK_FAILS = "echo 'tci-precheck: rigctld is not installed' >&2; exit 1\n"


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Site:
    """An installed package, and the stations started from it."""

    def __init__(self, shack):  # noqa: F811
        self.shack, self.top, self.home = shack, shack.top, shack.home
        self.paths = shack.paths
        self.port = free_port()
        self.stations = []
        (self.home / "lib" / "station").mkdir()
        (self.home / "lib" / "web").mkdir()
        no_cache = shutil.ignore_patterns("__pycache__")
        for part in ("station", "web"):
            shutil.copytree(ROOT / part / f"link705{part}",
                            self.home / "lib" / part / f"link705{part}", ignore=no_cache)
        (self.home / "lib" / "station" / "sitecustomize.py").write_text(SITE)
        furnish(shack)
        self.setting("tci.env", "TCI_BIND=127.0.0.1\n")     # so it is not announced

    def setting(self, name, text):
        (self.paths.settings / name).write_text(text)

    def argv(self, verb, *more):
        return [sys.executable, "-m", "link705station", verb, "--home", str(self.home),
                "--settings", str(self.top / "settings"), "--run", str(self.top / "run"), *more]

    def env(self, **more):
        return {**os.environ, "PYTHONPATH": str(self.home / "lib" / "station"),
                "LINK705_STATION_PORT": str(self.port), **more}

    def command(self, verb, *more, **env):
        """The command to its end. A serve that should have ended by itself
        ends with these tests."""
        read_end, write_end = os.pipe()
        if verb == "serve" and "--lifeline" not in more:
            more = (*more, "--lifeline", str(read_end))
        try:
            return subprocess.run(self.argv(verb, *more), env=self.env(**env), cwd="/",
                                  pass_fds=(read_end,), stdin=subprocess.DEVNULL,
                                  capture_output=True, text=True, timeout=120)
        finally:
            os.close(read_end)
            os.close(write_end)

    def start(self, lifeline=True):
        """A station whose lifeline is held here: it ends with these tests,
        also when they are killed."""
        read_end, write_end = os.pipe()
        more = ("--lifeline", str(read_end)) if lifeline else ()
        with open(self.top / "said", "a") as said:
            station = subprocess.Popen(self.argv("serve", *more), env=self.env(), cwd="/",
                                       pass_fds=(read_end,) if lifeline else (),
                                       stdin=subprocess.DEVNULL, stdout=said, stderr=said)
        os.close(read_end)
        station.lifeline = write_end
        self.stations.append(station)
        return station

    def serve(self, lifeline=True):
        """A station whose pages answer."""
        station = self.start(lifeline)
        self.answers(station)
        return station

    def answers(self, station):
        def answered():
            assert station.poll() is None, self.said()
            try:
                return self.get("/station")[0] == 200
            except OSError:
                return False
        until(answered)

    def said(self):
        return (self.top / "said").read_text()

    def ask(self, method, path, body=None, host=None, headers=None, address="127.0.0.1"):
        """(status, text, headers) of one request."""
        connection = http.client.HTTPConnection(address, self.port, timeout=60)
        try:
            connection.putrequest(method, path, skip_host=True)
            if host != "":
                connection.putheader("Host", host or f"localhost:{self.port}")
            for name, value in (headers or {}).items():
                connection.putheader(name, value)
            if body is not None:
                connection.putheader("Content-Type", "application/x-www-form-urlencoded")
                connection.putheader("Content-Length", str(len(body)))
            connection.endheaders(body.encode() if body is not None else None)
            answer = connection.getresponse()
            return answer.status, answer.read().decode(), dict(answer.getheaders())
        finally:
            connection.close()

    def get(self, path, **how):
        return self.ask("GET", path, **how)

    def post(self, path, body="", origin=None, **how):
        """A form of these pages sent, and the page it leads to."""
        answer = self.ask("POST", path, body, headers={
            "Origin": origin or f"http://localhost:{self.port}"}, **how)
        return self.get(answer[2]["Location"]) if answer[0] == 303 else answer

    def switch(self, mode):
        return self.post("/mode", f"mode={mode}")

    def close(self):
        for station in self.stations:
            if station.poll() is None:
                station.terminate()
            try:
                station.wait(60)
            except subprocess.TimeoutExpired:
                station.kill()
                station.wait()
            if station.lifeline is not None:
                os.close(station.lifeline)


@pytest.fixture
def site(shack):  # noqa: F811
    site = Site(shack)
    yield site
    site.close()


def ended(station, number=signal.SIGTERM):
    """The exit code after the signal, or after what stopped it already."""
    if number:
        station.send_signal(number)
    return station.wait(60)


def listening(pid):
    """The addresses the process listens on."""
    if sys.platform == "darwin":
        out = subprocess.run(["/usr/sbin/lsof", "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:LISTEN",
                              "-FPtn"], capture_output=True, text=True, check=True).stdout
        kind, found = "", set()
        for line in out.splitlines():
            if line[0] == "t":
                kind = line[1:]
            elif line[0] == "n":
                address, _, port = line[1:].rpartition(":")
                found.add(({"IPv4": "0.0.0.0", "IPv6": "::"}[kind] if address == "*"
                           else address.strip("[]"), int(port)))
        return found
    mine = set()
    for fd in os.listdir(f"/proc/{pid}/fd"):
        try:
            mine.add(os.readlink(f"/proc/{pid}/fd/{fd}"))
        except OSError:
            pass
    found = set()
    for name, family in (("tcp", socket.AF_INET), ("tcp6", socket.AF_INET6)):
        for line in open(f"/proc/{pid}/net/{name}").read().splitlines()[1:]:
            word = line.split()
            if word[3] == "0A" and f"socket:[{word[9]}]" in mine:
                address, _, port = word[1].partition(":")
                words = [bytes.fromhex(address[i:i + 8])[::-1] for i in range(0, len(address), 8)]
                found.add((socket.inet_ntop(family, b"".join(words)), int(port, 16)))
    return found


def own_addresses():
    """Addresses of this computer that are not 127.0.0.1. One of the loopback
    interface is always there, also without a network."""
    return ["fe80::1%lo0" if sys.platform == "darwin" else "127.0.0.2", *system.addresses()]


def answers_at(address, port):
    try:
        with socket.create_connection((address, port), 1):
            return True
    except OSError:
        return False


# --- who can open the pages -------------------------------------------------

def test_listens_on_127_0_0_1_only(site):
    station = site.serve()
    assert listening(station.pid) == {("127.0.0.1", site.port)}
    for address in own_addresses():
        assert not answers_at(address, site.port), address


def test_pages_listen_network_listens_on_all(site):
    site.setting("station.conf", "PAGES_LISTEN=network\n")
    station = site.serve()
    assert listening(station.pid) == {("0.0.0.0", site.port), ("::", site.port)}
    # Not the others: a VPN may keep a connection to its own address away.
    assert answers_at(own_addresses()[0], site.port)
    name = host_name().lower()
    for host in (name, f"{name}.local", *system.addresses()):
        shown = f"[{host}]" if ":" in host else host
        assert site.get("/station", host=f"{shown}:{site.port}")[0] == 200, host
    assert site.get("/station", host="evil.example")[0] == 403


@pytest.mark.parametrize("value", ["yes", "0.0.0.0", "Network"])
def test_a_bad_pages_listen_is_local(site, value):
    site.setting("station.conf", f"PAGES_LISTEN={value}\n")
    station = site.serve()
    assert listening(station.pid) == {("127.0.0.1", site.port)}
    assert site.said().count("PAGES_LISTEN") == 1 and value in site.said()


@pytest.mark.parametrize("text", [None, "PAGES_LISTEN=local\n", "PAGES_LISTEN=\n"])
def test_a_good_pages_listen_is_not_mentioned(site, text):
    if text is not None:
        site.setting("station.conf", text)
    station = site.serve()
    assert listening(station.pid) == {("127.0.0.1", site.port)}
    assert site.said() == ""


def test_only_the_names_it_answers_to(site):
    """Also when station.conf was changed since it started."""
    site.serve()
    for conf in ("PAGES_LISTEN=local\n", "PAGES_LISTEN=network\n"):
        site.setting("station.conf", conf)
        for host in ("localhost", "127.0.0.1"):
            assert site.get("/station", host=f"{host}:{site.port}")[0] == 200
        for host in (f"{host_name().lower()}.local", "[::1]", *own_addresses()[1:4]):
            assert site.get("/station", host=f"{host}:{site.port}")[0] == 403, host


def test_station_answers(site):
    site.serve(lifeline=False)      # as the deb's unit starts it
    status, text, headers = site.get("/station")
    assert status == 200 and headers["Content-Type"] == "application/json"
    assert json.loads(text) == {"name": "link705", "kind": "deb", "version": "0.0-test"}
    status, text, _ = site.get("/station", host="evil.example")
    assert status == 403 and "deb" not in text


# --- the port ---------------------------------------------------------------

@pytest.mark.parametrize("address", ["127.0.0.1", "0.0.0.0", "::1"])
def test_port_taken_is_exit_3(site, address):
    site.setting("mode", "tci\n")
    site.shack.on_record()
    status = site.paths.run / "inputs.status"
    status.write_text("{}\n")
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    with socket.create_server((address, site.port), family=family):
        done = site.command("serve")
    assert done.returncode == 3
    said = done.stdout + done.stderr
    assert len(said.splitlines()) == 1 and str(site.port) in said
    assert site.shack.log() == []
    assert site.shack.serving().exists() and status.exists()


def test_a_second_station_is_exit_3(site):
    first = site.serve()
    site.switch("tci")
    served(site.shack)
    before = site.shack.log()
    assert site.command("serve").returncode == 3
    assert site.shack.log() == before and first.poll() is None


@pytest.mark.parametrize("more", [["--lifeline", "77"], ["--lifeline", "x"], ["--what"]])
def test_wrong_use_is_exit_2(site, more):
    done = site.command("serve", *more)
    assert done.returncode == 2 and "usage:" in done.stderr
    assert site.shack.log() == []


def test_a_home_that_is_none_is_exit_1(site):
    (site.home / "share" / "kind").write_text("card\n")
    for verb in ("serve", "rx"):
        done = site.command(verb)
        assert done.returncode == 1, verb
        assert re.fullmatch(f"{verb}: not started: .*\n", done.stderr), verb


# --- the stop ---------------------------------------------------------------

def on(site):
    """A station with TCI on, from the remembered mode."""
    site.setting("mode", "tci\n")
    station = site.serve()
    served(site.shack)
    return station


@pytest.mark.parametrize("number", [signal.SIGTERM, signal.SIGINT])
def test_sigterm_and_sigint_stop_cleanly(site, number):
    site.shack.does("tci-run", SLOW_END)
    station = on(site)
    station.send_signal(number)
    until(lambda: "tci-run ending" in site.shack.log())
    for again in (signal.SIGTERM, signal.SIGINT):
        station.send_signal(again)
    assert site.get("/station")[0] == 200               # the pages end last
    assert station.wait(60) == 0
    assert site.shack.log()[-3:] == ["tci-run ending", "tci-run ended", "tci-run rx"]
    assert not site.shack.serving().exists() and site.shack.record() == {}
    assert (site.paths.settings / "mode").read_text() == "tci\n"
    assert "Traceback" not in site.said()


def test_a_terminal_that_closes_stops_cleanly(site):
    """SIGHUP, as SIGTERM: the pages end last, with the radio returned."""
    site.shack.does("tci-run", SLOW_END)
    station = on(site)
    station.send_signal(signal.SIGHUP)
    until(lambda: "tci-run ending" in site.shack.log())
    station.send_signal(signal.SIGHUP)
    assert site.get("/station")[0] == 200
    assert station.wait(60) == 0
    assert site.shack.log()[-3:] == ["tci-run ending", "tci-run ended", "tci-run rx"]
    assert not site.shack.serving().exists() and site.shack.record() == {}


def test_a_terminal_that_closes_with_a_radio_not_returned_is_exit_1(site):
    station = on(site)
    site.shack.does("tci-run-rx", "exit 1\n")
    assert ended(station, signal.SIGHUP) == 1
    assert site.shack.serving().exists()


def test_the_lifeline_closing_stops_the_station(site):
    station = on(site)
    os.write(station.lifeline, b"any data\n")
    assert site.get("/station")[0] == 200
    time.sleep(0.3)
    assert station.poll() is None
    os.close(station.lifeline)
    station.lifeline = None
    assert ended(station, None) == 0
    assert site.shack.log()[-2:] == ["tci-run ended", "tci-run rx"]


def test_a_stop_during_the_precheck_of_a_start(site):
    site.shack.does("tci-precheck", SERVE)
    station = site.serve()
    asking = threading.Thread(target=lambda: quiet(site.switch, "tci"))
    asking.start()
    until(lambda: "tci-precheck" in site.shack.log())
    began = time.monotonic()
    assert ended(station) == 0
    assert time.monotonic() - began < SOON
    asking.join(60)
    assert not running(str(site.home / "lib"))
    assert "tci-run" not in site.shack.log()


def test_a_stop_during_the_detector(site):
    station = on(site)
    (site.top / "hold").write_text("")
    asking = threading.Thread(target=lambda: quiet(site.post, "/radio/detect"))
    asking.start()
    until((site.top / "asked").exists)
    began = time.monotonic()
    assert ended(station) == 0
    assert time.monotonic() - began < SOON
    asking.join(60)
    assert not running(str(site.home / "lib"))
    assert site.shack.log().count("tci-run") == 1       # not started again
    assert site.shack.log()[-1] == "detect"
    assert site.command("rx").returncode == 0           # the lock is free


def quiet(ask, *args):
    """A request whose station may end before it has answered."""
    try:
        ask(*args)
    except (OSError, http.client.HTTPException):
        pass


def test_a_stop_while_the_start_ends_leftovers(site):
    """The remembered mode is not started any more, the radio is returned."""
    site.setting("mode", "tci\n")
    site.shack.on_record()
    site.shack.does("tci-run-rx", 'touch "$top/begun"; sleep 1\n')
    station = site.start()
    until((site.top / "begun").exists)
    assert ended(station) == 0
    assert site.shack.log() == ["tci-run rx"]
    assert not site.shack.serving().exists()


def test_a_stop_returns_what_is_still_on_record(site):
    """The runner's own return failed. The station tries once more."""
    station = on(site)
    site.shack.does("tci-run-rx", '[ -e "$top/tried" ] || { touch "$top/tried"; exit 1; }\n')
    assert ended(station) == 0
    assert site.shack.log()[-3:] == ["tci-run ended", "tci-run rx", "tci-run rx"]
    assert not site.shack.serving().exists()


def test_a_stop_with_nothing_on_record_is_clean(site):
    assert ended(site.serve()) == 0
    assert site.shack.log() == []


def test_a_radio_that_could_not_be_returned_is_exit_1(site):
    """It may still transmit: no clean stop."""
    station = on(site)
    site.shack.does("tci-run-rx", "exit 1\n")
    assert ended(station) == 1
    assert site.shack.log()[-3:] == ["tci-run ended", "tci-run rx", "tci-run rx"]
    assert site.shack.serving().exists()
    assert "the radio may not be in receive" in site.said()


def test_a_record_that_can_be_neither_read_nor_removed_is_exit_1(site):
    """Nobody knows what it named."""
    station = site.serve()
    (site.paths.run / "runner.json").write_text("garbage")
    with unwritable(site.paths.run):
        assert ended(station) == 1
    assert "runner: the record cannot be removed: " in site.said()
    assert str(site.paths.run / "runner.json") in site.said()


def test_a_record_that_cannot_be_read_but_removed_is_a_clean_stop(site):
    station = site.serve()
    (site.paths.run / "runner.json").write_text("garbage")
    assert ended(station) == 0
    assert not (site.paths.run / "runner.json").exists()


def test_a_close_that_fails_still_returns_the_radio(shack):  # noqa: F811
    from link705station import serve

    class Broken:
        def close(self, until):
            raise OSError("no close")
    shack.on_record()
    assert serve.stopped(shack.paths, Broken(), time.monotonic()) is False
    assert shack.log() == ["tci-run rx"]
    assert not shack.serving().exists()


def test_a_run_folder_that_is_gone_is_no_clean_stop(shack, capfd):  # noqa: F811
    from link705station import serve

    class Closed:
        def close(self, until):
            pass
    shutil.rmtree(shack.paths.run)
    assert serve.stopped(shack.paths, Closed(), time.monotonic()) is False
    assert "runner.lock" in capfd.readouterr().out


def test_the_whole_stop_has_an_end(shack, monkeypatch):  # noqa: F811
    """What hangs is not waited for longer; that is no clean stop."""
    from link705station import serve
    assert runner.WHOLE_STOP < serve.STOP_LIMIT < 42
    monkeypatch.setattr(serve, "STOP_LIMIT", 0.5)
    release = threading.Event()

    class Stuck:
        def close(self, until):
            release.wait(60)
    began = time.monotonic()
    assert serve.stopped(shack.paths, Stuck(), began) is False
    assert 0.5 <= time.monotonic() - began < SOON
    release.set()


def test_a_station_without_its_pages_ends(shack):  # noqa: F811
    from link705station import serve
    from link705station.log import Log

    class Broken:
        def run(self):
            raise RuntimeError("the pages broke")
    stop, log = threading.Event(), Log(shack.paths)
    serve._run(Broken(), stop, log)
    assert stop.is_set() and stop.failed
    assert log.tail()[-1] == "RuntimeError: the pages broke"


# --- killed, and started again ----------------------------------------------

def test_the_station_killed(site):
    station = on(site)
    launcher = site.shack.record()["groups"][0]["pgid"]
    began = time.monotonic()
    station.kill()
    station.wait()
    until(lambda: "tci-run rx" in site.shack.log() and not site.shack.record(), 42)
    assert time.monotonic() - began < runner.WHOLE_STOP
    assert not alive(launcher)
    assert site.shack.log()[-2:] == ["tci-run ended", "tci-run rx"]


def test_started_again_at_once_after_a_kill(site):
    site.shack.does("tci-run", SLOW_END)
    station = on(site)
    station.kill()
    station.wait()
    again = site.start()
    until(lambda: site.shack.log().count("tci-run") == 2)
    assert site.shack.log() == ["tci-precheck", "tci-run", "tci-run ending", "tci-run ended",
                                "tci-run rx", "tci-precheck", "tci-run"]
    site.answers(again)
    assert "Traceback" not in site.said()


def test_leftovers_of_a_killed_station_and_runner(site):
    site.shack.does("tci-run", QUIET)
    station = on(site)
    record = site.shack.record()
    launcher = record["groups"][0]["pgid"]
    os.kill(station.pid, signal.SIGKILL)
    os.kill(record["runner"], signal.SIGKILL)
    station.wait()
    until(lambda: not alive(record["runner"]))
    assert alive(launcher) and "tci-run rx" not in site.shack.log()
    site.setting("mode", "standby\n")
    site.serve()
    assert site.shack.log()[-2:] == ["tci-run ended", "tci-run rx"]
    assert not alive(launcher)
    assert not site.shack.serving().exists() and site.shack.record() == {}


def runner_killed(site):
    """The runner of a station with TCI on killed: its record."""
    record = site.shack.record()
    os.kill(record["runner"], signal.SIGKILL)
    return record


STAYS = "runner: the record cannot be removed: "


def test_a_runner_killed_with_a_record_that_stays(site):
    """All it names is seen to be gone: the radio is returned at once, not at
    the stop. Nothing is started while the record is there."""
    site.shack.does("tci-run", QUIET)
    station = on(site)
    (site.top / "stays").write_text("")
    launcher = runner_killed(site)["groups"][0]["pgid"]
    until(lambda: site.said().count(STAYS) >= 2)        # the next runner has met it too
    until(lambda: "tci-run rx" in site.shack.log(), SOON)
    assert not alive(launcher)
    time.sleep(1)
    assert site.shack.log() == ["tci-precheck", "tci-run", "tci-run ended", "tci-run rx"]
    assert ended(station) == 1
    assert site.shack.log().count("tci-run") == 1 and site.shack.log()[-1] == "tci-run rx"


def test_a_runner_killed_with_a_record_that_can_be_removed(site):
    site.shack.does("tci-run", QUIET)
    station = on(site)
    old = runner_killed(site)["runner"]
    until(lambda: site.shack.log().count("tci-run") == 2)
    assert site.shack.log() == ["tci-precheck", "tci-run", "tci-run ended", "tci-run rx",
                                "tci-precheck", "tci-run"]
    until(lambda: site.shack.record().get("runner", old) != old)
    assert ended(station) == 0


@pytest.mark.parametrize("text", ["garbage", "{}", '{"groups": [{"pgid": "?"}]}'])
def test_a_runner_killed_with_a_record_that_tells_nothing_and_stays(site, text):
    """Nobody knows what runs: no return to receive beside it but at the stop."""
    site.shack.does("tci-run", QUIET)
    station = on(site)
    record = site.shack.record()
    launcher = record["groups"][0]["pgid"]
    os.kill(record["runner"], signal.SIGSTOP)           # so that it writes no other
    (site.paths.run / "runner.json").write_text(text)
    (site.top / "stays").write_text("")
    try:
        os.kill(record["runner"], signal.SIGKILL)
        until(lambda: site.said().count(STAYS) >= 2)
        time.sleep(1)
        assert site.shack.log() == ["tci-precheck", "tci-run"] and alive(launcher)
        assert ended(station) == 1
        assert "tci-run rx" in site.shack.log()
    finally:
        os.killpg(launcher, signal.SIGKILL)


# --- the start --------------------------------------------------------------

def test_inputs_are_refreshed_before_the_remembered_mode_starts(site):
    site.shack.mac()
    on(site)
    log = site.shack.log()
    assert log.index("refresh") < log.index("tci-precheck")


def test_a_tool_that_fails_is_said_at_every_start(site):
    """RUN outlives a restart on the Mac."""
    site.shack.mac("exit 1")
    for count in (1, 2):
        assert ended(site.serve()) == 0
        assert site.said().count("link705-mac sounds failed: exit 1") == count


def test_inputs_that_cannot_be_written_stop_nothing(site):
    site.shack.mac()
    (site.paths.run / "sounds").mkdir()
    site.serve()
    assert "the inputs could not be refreshed: " in site.said()


def test_the_remembered_mode_starts(site):
    on(site)
    assert "TCI is On" in site.get("/")[1]


def test_a_radio_on_record_is_returned_before_the_remembered_mode_starts(site):
    site.shack.on_record("varanny")
    on(site)
    assert site.shack.log() == ["varanny-run rx", "tci-precheck", "tci-run"]


def test_a_mode_that_cannot_start_shows_its_reason(site):
    site.setting("mode", "tci\n")
    site.shack.does("tci-precheck", PRECHECK_FAILS)
    site.serve()
    page = until(lambda: (text := site.get("/")[1]) and "has failed" in text and text)
    assert "tci-precheck: rigctld is not installed" in page
    assert "tci-run" not in site.shack.log()


# --- rx ---------------------------------------------------------------------

def test_rx_command(site):
    done = site.command("rx")
    assert (done.returncode, done.stdout, done.stderr) == (0, "", "")
    assert site.shack.log() == []
    site.shack.on_record()
    assert site.command("rx").returncode == 0
    assert site.shack.log() == ["tci-run rx"]
    assert not site.shack.serving().exists()


def test_rx_that_fails_is_exit_1(site):
    site.shack.on_record()
    site.shack.does("tci-run-rx", "exit 1\n")
    assert site.command("rx").returncode == 1
    assert site.shack.log() == ["tci-run rx"]
    assert site.shack.serving().exists()


def test_rx_with_a_service_folder_that_cannot_be_searched_is_exit_1(site):
    """Whether a radio was served there is not known, which is not none."""
    if os.geteuid() == 0:
        pytest.skip("root may search everywhere")
    site.shack.on_record("varanny")
    site.shack.on_record()
    folder = site.shack.serving().parent
    folder.chmod(0o600)
    try:
        done = site.command("rx")
    finally:
        folder.chmod(0o700)
    assert done.returncode == 1
    said = done.stdout + done.stderr
    assert said.count("runner: the serving file cannot be looked at: ") == 1
    assert str(site.shack.serving()) in said and "Traceback" not in said
    assert site.shack.log() == ["varanny-run rx", "tci-run rx"]     # tried all the same
    assert site.shack.serving().exists() and not site.shack.serving("varanny").exists()
    site.shack.serving().unlink()                       # searchable, and no file
    assert site.command("rx").returncode == 0
    assert site.shack.log() == ["varanny-run rx", "tci-run rx"]


def test_rx_while_a_service_runs_is_exit_1(site):
    on(site)
    before = site.shack.log()
    done = site.command("rx", TEST_LOCK_WAIT="0.5")
    assert done.returncode == 1 and len((done.stdout + done.stderr).splitlines()) == 1
    assert site.shack.log() == before
    assert runner.LOCK_WAIT == 45                       # without the test's own


@pytest.mark.parametrize("record", ["garbage", '{"runner": 1, "groups": [{"pgid": 999999, "started": "x"}]}'])
def test_rx_with_a_record_that_cannot_be_removed_is_1(shack, capfd, record):  # noqa: F811
    """Called here: the command gives RUN its mode back before it begins."""
    (shack.paths.run / "runner.json").write_text(record)
    with runner.lock(shack.paths):
        pass
    with unwritable(shack.paths.run):
        assert command.rx(shack.paths) == 1
    assert "runner: the record cannot be removed: " in capfd.readouterr().out
    assert command.rx(shack.paths) == 0                 # it can be removed now
    assert not (shack.paths.run / "runner.json").exists()


@pytest.mark.parametrize("record", ["garbage", "", "{}", "[]", "null", "5", '{"groups": null}',
                                    '{"groups": 5}'])
def test_rx_runs_whatever_the_record_holds(shack, record):  # noqa: F811
    name = shack.paths.run / "runner.json"
    name.write_text(record)
    shack.on_record()
    with runner.lock(shack.paths):
        pass
    with unwritable(shack.paths.run):
        assert command.rx(shack.paths) == 1
    assert shack.log() == ["tci-run rx"]
    assert name.read_text() == record and shack.serving().exists()
    assert command.rx(shack.paths) == 0                 # it can be removed now
    assert shack.log() == ["tci-run rx"] * 2
    assert not name.exists() and not shack.serving().exists()


def test_rx_command_with_a_record_that_cannot_be_removed_is_exit_1(site):
    """A folder in its place is neither read nor removed. The radio is
    returned all the same, and stays on record."""
    site.shack.on_record()
    (site.paths.run / "runner.json").mkdir()
    done = site.command("rx")
    assert done.returncode == 1
    assert "runner: the record cannot be removed: " in done.stdout + done.stderr
    assert site.shack.log() == ["tci-run rx"]
    assert site.shack.serving().exists()


def test_rx_needs_no_pages(site):
    shutil.rmtree(site.home / "lib" / "web")
    site.shack.on_record()
    assert site.command("rx").returncode == 0
    assert site.shack.log() == ["tci-run rx"]
