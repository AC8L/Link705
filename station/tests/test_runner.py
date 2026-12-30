"""The runner, around pretend launchers.

The launchers write their name and arguments to tmp_path/"log" and then do
what the shell lines in tmp_path/"<name>.sh" (or "<name>-rx.sh") say. They
open no device. The runner is a process of its own, its times shortened.
"""
import contextlib
import json
import os
import shlex
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest
from conftest import LAUNCHERS, ROOT

from link705station import paths as P
from link705station import procs, runner

# What a test waits out is short. What only a slow computer would reach is
# long: it costs nothing where all goes well.
TIMES = {"STOP_LIMIT": 20, "KILL_WAIT": 10, "REFRESH_END": 30, "RESTART": 0.2,
         "LOOK_EVERY": 0.1, "LOOK_ENDING": 0.05, "REFRESH_EVERY": 0.3}
SOON = 15                       # much less than anything that hangs here

LAUNCHER = """\
#!/bin/sh
top={top}; name={name}
what="$name${{1:+ $1}}"
case "$name $1" in
  "tci-run ") mkdir -p "${{TCI_SERVING%/*}}"; echo CAT_DRIVER=pretend > "$TCI_SERVING" ;;
  "varanny-run ") mkdir -p "$VARANNY_RUN_DIR"; echo CAT_DRIVER=pretend > "$VARANNY_RUN_DIR/serving" ;;
esac
echo "$what" >> "$top/log"
extra="$top/$name${{1:+-$1}}.sh"
[ ! -f "$extra" ] || . "$extra"
"""

# Serves until TERM, on which it says so and ends as the launchers do. It
# counts aloud: see goes_on.
SERVE = """\
trap 'echo "$name ended" >> "$top/log"; exit 143' TERM
echo "$name" > "$top/ready"
n=0
while :; do n=$((n + 1)); echo $n; sleep 0.05; done
"""

DEAF = """\
trap '' TERM
echo "$name" > "$top/ready"
while :; do sleep 0.05; done
"""

# As the modem below Varanny: in a group of its own, and deaf to TERM.
MODEM = """\
import os, signal, sys, time
os.setpgid(0, 0)
signal.signal(signal.SIGTERM, signal.SIG_IGN)
open(sys.argv[1], "w").write(str(os.getpid()))
time.sleep(60)
"""


def until(what, seconds=60):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        got = what()
        if got:
            return got
        time.sleep(0.02)
    raise AssertionError(f"not within {seconds} s")


def running(text):
    """The processes whose command has the text."""
    out = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True,
                         text=True, check=True).stdout
    return [line for line in out.splitlines() if text in line]


def alive(pid):
    return pid in (procs.look() or {})


# Faults for the runner's process. While the file "blind" is there the
# processes cannot be listed; while "stuck" is there KILL ends nothing.
FAULTS = """
import signal
from link705station import procs
look, killpg = procs.look, os.killpg
def faulty(name):
    if not os.path.exists(TOP + "/" + name):
        return False
    with open(TOP + "/tries", "a") as f:
        f.write(name + "\\n")
    return True
def faulty_look(*args, **kwargs):
    return None if faulty("blind") else look(*args, **kwargs)
def faulty_killpg(pgid, number):
    if number != signal.SIGKILL or not faulty("stuck"):
        killpg(pgid, number)
procs.look, os.killpg = faulty_look, faulty_killpg
"""


class Shack:
    """A pretend HOME, and the runners started in it."""

    def __init__(self, home, tmp_path):
        self.home, self.top = home, tmp_path
        self.started = []
        self.times = dict(TIMES)
        for name in LAUNCHERS:
            (home / "lib" / name).write_text(
                LAUNCHER.format(top=shlex.quote(str(tmp_path)), name=name))
        self.does("tci-run", SERVE)
        self.does("varanny-run", SERVE)
        (tmp_path / "log").write_text("")
        (tmp_path / "modem.py").write_text(MODEM)
        self.paths = P.open_paths(home, tmp_path / "settings", tmp_path / "run")

    def does(self, name, lines):
        new = self.top / f"{name}.new"
        new.write_text(lines)
        os.replace(new, self.top / f"{name}.sh")

    def kind(self, kind):
        (self.home / "share" / "kind").write_text(kind + "\n")
        self.paths = self.paths._replace(kind=kind)

    def mac(self, tool=""):
        self.kind("mac")
        (self.home / "tools").mkdir()
        program = self.home / "tools" / "link705-mac"
        program.write_text(f'#!/bin/sh\ntop={shlex.quote(str(self.top))}\n'
                           f'[ "$1" != sounds ] || echo refresh >> "$top/log"\n{tool}\n')
        program.chmod(0o755)

    def modem_below(self, name="tci-run", then=SERVE):
        python, top = shlex.quote(sys.executable), shlex.quote(str(self.top))
        self.does(name, f'{python} {top}/modem.py {top}/modem.pid &\n'
                        f'while [ ! -s {top}/modem.pid ]; do sleep 0.02; done\n'
                        f'echo modem >> {top}/log\n{then}')

    def modem(self):
        return int((self.top / "modem.pid").read_text())

    def command(self):
        """The runner with these times, and nothing of this computer asked."""
        return (sys.executable, "-c", f"""
import os, sys
from link705station import procs, runner, sound, system
TOP = {str(self.top)!r}
{FAULTS}
procs.PS_LIMIT = 30
for name, value in {self.times!r}.items():
    setattr(runner, name, value)
system.host_name = lambda: "shack"
runner.DNS_SD = {str(self.top / 'bin' / 'dns-sd')!r}
runner.REFRESH = (sys.executable, "-c", '''
import sys
from link705station import system
system.IFCONFIG = "/usr/bin/false"
system.REFRESH_LIMIT = 60
system.main()
''')
def put_back(paths):
    with open({str(self.top / 'log')!r}, "a") as f:
        f.write("put_back\\n")
sound.put_back = put_back
sys.exit(runner.main())
""")

    def start(self, service="tci", lifeline=None):
        """A runner as the station starts it; its lifeline is held here."""
        read_end, write_end = os.pipe() if lifeline is None else lifeline
        (self.top / "ready").unlink(missing_ok=True)
        with open(self.top / "said", "a") as said:
            process = subprocess.Popen(
                [*self.command(), service, "--home", str(self.home), "--settings",
                 str(self.top / "settings"), "--run", str(self.top / "run"),
                 "--lifeline", str(read_end)],
                env={**os.environ, "PYTHONPATH": str(ROOT / "station")},
                pass_fds=(read_end,), stdin=subprocess.DEVNULL, stdout=said,
                stderr=said, start_new_session=True)
        os.close(read_end)
        process.lifeline = write_end
        self.started.append(process)
        return process

    def log(self):
        return (self.top / "log").read_text().splitlines()

    def said(self):
        return (self.top / "said").read_text()

    def record(self):
        try:
            return json.loads((self.top / "run" / "runner.json").read_text())
        except (OSError, ValueError):
            return {}

    def serving(self, service="tci"):
        return self.top / "run" / service / "serving"

    def on_record(self, service="tci"):
        """A radio served earlier."""
        self.serving(service).parent.mkdir(parents=True, exist_ok=True)
        self.serving(service).write_text("CAT_DRIVER=pretend\n")

    def close(self):
        for process in self.started:
            if process.lifeline is not None:
                os.close(process.lifeline)
            try:
                process.wait(60)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


def served(shack, name="tci-run"):
    """Once the launcher serves and is on record."""
    ready = shack.top / "ready"
    until(lambda: shack.record().get("phase") == "running"
          and ready.exists() and ready.read_text().strip() == name)


def goes_on(shack):
    """Once the runner has gone round its loop for some time from now: what
    it was about to do before, it has done."""
    def count():
        return max((int(n) for n in shack.record().get("lines", []) if n.isdigit()), default=0)
    first = until(count)
    until(lambda: count() >= first + 5)


def tries_on(shack, rounds=30):
    """Once the runner has met its fault that many more times."""
    def count():
        tries = shack.top / "tries"
        return tries.read_text().count("\n") if tries.exists() else 0
    first = count()
    until(lambda: count() >= first + rounds)


def unnamed(shack):
    """The launchers and modems that run in a group the record does not name."""
    named = [group["pgid"] for group in shack.record().get("groups", ())]
    table = procs.look()
    ours = [int(line.split()[0]) for text in (shack.home / "lib", shack.top / "modem.py")
            for line in running(str(text))]
    return [table[pid] for pid in ours if pid in table and table[pid].pgid not in named]


def tells_of(pid):
    """Lines of a launcher: it says when it runs beside that process."""
    return f'! kill -0 {pid} 2>/dev/null || echo "beside" >> "$top/log"\n'


@contextlib.contextmanager
def unwritable(folder):
    """In the folder nothing can be made or removed meanwhile."""
    if os.geteuid() == 0:
        pytest.skip("root may write everywhere")
    folder.chmod(0o500)
    try:
        yield
    finally:
        folder.chmod(0o700)


def stop(process):
    process.send_signal(signal.SIGTERM)
    return process.wait(60)


def abandoned(shack):
    """A runner killed while its launcher, deaf to TERM, serves: the
    launcher's pid. One that is started or called beside it says so in the log."""
    shack.does("tci-run", DEAF)
    process = shack.start()
    served(shack)
    old = shack.record()["groups"][0]["pgid"]
    process.kill()
    process.wait()
    for name in ("tci-precheck", "tci-run-rx"):
        shack.does(name, f'! kill -0 {old} 2>/dev/null || echo "beside" >> "$top/log"\n')
    shack.does("tci-run", SERVE)
    return old


@pytest.fixture
def shack(home, tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "me"))    # the Mac's log is there
    shack = Shack(home, tmp_path)
    for name, value in TIMES.items():
        monkeypatch.setattr(runner, name, value)
    monkeypatch.setattr(procs, "PS_LIMIT", 30)
    monkeypatch.setattr("link705station.system.host_name", lambda: "shack")
    yield shack
    for fault in ("blind", "stuck"):
        (tmp_path / fault).unlink(missing_ok=True)
    shack.close()
    # No process of any test outlives it.
    try:
        until(lambda: not running(str(tmp_path)), 20)
    except AssertionError:
        left = running(str(tmp_path))
        for line in left:
            os.kill(int(line.split()[0]), signal.SIGKILL)
        raise AssertionError(f"left behind: {left}") from None


@pytest.fixture
def station(shack, monkeypatch):
    """The station's side, its runners as shack has them."""
    monkeypatch.setattr(runner, "COMMAND", shack.command())
    station = runner.Runner(shack.paths)
    yield station
    station.stop()


def test_order_of_steps(shack):
    shack.mac()
    shack.times["REFRESH_EVERY"] = 60
    shack.on_record()
    process = shack.start()
    served(shack)
    assert shack.log() == ["tci-precheck", "refresh", "tci-run rx", "put_back", "tci-run"]
    record = shack.record()
    assert record["service"] == "tci" and record["restarts"] == 0
    assert record["groups"][0].keys() >= {"pgid", "started"}
    assert stop(process) == 0


def test_inputs_are_refreshed_while_a_service_is_on(shack):
    shack.mac()
    shack.does("tci-run", "echo 'no radio: waiting for one'\n" + SERVE)
    process = shack.start()
    until(lambda: shack.log().count("refresh") >= 3)
    # Also while it waits to start again.
    shack.times["RESTART"] = 60
    assert stop(process) == 0
    shack.does("tci-run", "exit 1\n")
    process = shack.start()
    until(lambda: shack.record().get("phase") == "waiting")
    before = shack.log().count("refresh")
    until(lambda: shack.log().count("refresh") >= before + 2)
    assert stop(process) == 0
    assert not running(str(shack.home / "tools"))


def test_a_refresh_that_hangs_does_not_delay_a_stop(shack):
    shack.times["REFRESH_EVERY"] = 0.1
    shack.mac(tool='[ ! -f "$top/hang" ] || { echo hanging >> "$top/log"; sleep 60; }')
    process = shack.start()
    served(shack)
    (shack.top / "hang").write_text("")
    until(lambda: "hanging" in shack.log())
    before = shack.log().count("refresh")
    goes_on(shack)
    assert shack.log().count("refresh") == before       # no second one beside it
    began = time.monotonic()
    assert stop(process) == 0
    assert time.monotonic() - began < SOON
    assert shack.log()[-1] == "tci-run rx"


def test_a_stop_while_the_first_refresh_hangs(shack):
    shack.mac(tool="exec sleep 60")
    process = shack.start()
    until(lambda: "refresh" in shack.log())
    began = time.monotonic()
    assert stop(process) == 0
    assert time.monotonic() - began < SOON
    assert "tci-run" not in shack.log()


def test_no_refresh_on_linux(shack):
    shack.times["REFRESH_EVERY"] = 0.1
    shack.mac()
    shack.kind("deb")
    process = shack.start()
    served(shack)
    goes_on(shack)
    assert stop(process) == 0
    assert "refresh" not in shack.log()


def test_nothing_on_record_opens_no_port(shack):
    process = shack.start()
    served(shack)
    assert "tci-run rx" not in shack.log()
    assert stop(process) == 0
    assert runner.return_to_receive(shack.paths) is True
    assert shack.log().count("tci-run rx") == 1         # the stop's


@pytest.mark.parametrize("code", [0, 1, 143])
def test_the_launcher_ending_is_started_again(shack, station, monkeypatch, code):
    shack.does("tci-run", f"echo 'the reason'; exit {code}\n")
    station.start("tci")
    until(lambda: shack.log().count("tci-run") >= 2)
    steps = ["tci-precheck", "put_back", "tci-run", "tci-run rx"]
    assert shack.log()[:7] == (steps * 2)[:7]
    for _ in range(20):
        assert station.status().word == "failed"        # in every step
        time.sleep(0.02)
    assert "the reason" in station.status().error
    shack.does("tci-run", SERVE)
    served(shack)
    assert station.status().word == "failed"            # for 120 s
    monkeypatch.setattr(runner, "RESTART_GRACE", 0)
    assert station.status() == ("tci", "active", "")


def test_a_service_that_never_restarted_is_active(shack, station):
    assert station.status() == ("", "inactive", "")
    station.start("tci")
    assert station.status() == ("tci", "active", "")
    served(shack)
    assert station.status() == ("tci", "active", "")
    station.start("tci")                                # on already
    station.start("varanny")
    served(shack, "varanny-run")
    log = shack.log()
    assert log.count("tci-run") == 1
    assert log.index("tci-run rx") < log.index("varanny-precheck")
    station.stop()
    assert station.status() == ("", "inactive", "")
    assert shack.log()[-2:] == ["varanny-run ended", "varanny-run rx"]
    with pytest.raises(ValueError):
        station.start("bridge")


def test_after_a_close_nothing_starts(shack, station):
    station.start("tci")
    served(shack)
    station.close()
    done = ["tci-precheck", "put_back", "tci-run", "tci-run ended", "tci-run rx"]
    assert shack.log() == done
    station.start("varanny")
    assert station._keeper is None
    assert station.status() == ("", "inactive", "")
    assert shack.log() == done


def test_a_close_while_a_start_stops_the_other_service(shack, station):
    """The start has its turn first; the service it is for never begins."""
    shack.does("tci-run", SERVE.replace("exit 143", 'touch "$top/ending"; while [ ! -e "$top/go" ]; '
                                                    "do sleep 0.02; done; exit 143"))
    station.start("tci")
    served(shack)
    start = threading.Thread(target=station.start, args=("varanny",))
    start.start()
    until((shack.top / "ending").exists)
    close = threading.Thread(target=station.close)
    close.start()
    until(lambda: station._closed)
    (shack.top / "go").write_text("")
    for thread in (start, close):
        thread.join(60)
        assert not thread.is_alive()
    assert station._keeper is None
    assert shack.log()[-1] == "tci-run rx"
    assert "varanny-precheck" not in shack.log()


def test_a_return_to_receive_with_a_time_to_be_done(shack, monkeypatch):
    """It ends by then, whatever hangs."""
    monkeypatch.setattr(runner, "KILL_WAIT", 0.2)
    shack.on_record()
    shack.does("tci-run-rx", "sleep 60\n")
    began = time.monotonic()
    assert runner.return_to_receive(shack.paths, began + 1) is False
    assert 0.5 < time.monotonic() - began < SOON / 2
    assert shack.serving().exists()
    held, done = threading.Event(), threading.Event()

    def hold():
        with runner.lock(shack.paths):
            held.set()
            done.wait(60)
    other = threading.Thread(target=hold)
    other.start()
    held.wait(60)
    began = time.monotonic()
    assert runner.return_to_receive(shack.paths, began + 0.5) is False
    assert time.monotonic() - began < SOON / 2
    done.set()
    other.join()
    assert shack.log() == ["tci-run rx"]


def test_a_failing_precheck_is_a_failure_with_its_words(shack, station):
    shack.does("tci-precheck", "echo 'tci-precheck: rigctld is not installed' >&2; exit 1\n")
    station.start("tci")
    until(lambda: station.status().word == "failed")
    assert station.status().error.startswith("tci-precheck: rigctld is not installed")
    until(lambda: shack.log().count("tci-precheck") >= 2)
    assert "tci-run" not in shack.log()


def test_stop(shack):
    process = shack.start()
    served(shack)
    assert stop(process) == 0
    assert shack.log()[-3:] == ["tci-run", "tci-run ended", "tci-run rx"]
    assert not shack.serving().exists()
    assert not (shack.top / "run" / "runner.json").exists()


def test_a_stop_in_the_precheck_starts_nothing(shack):
    shack.does("tci-precheck", SERVE)
    process = shack.start()
    until(lambda: shack.record().get("groups"))
    assert stop(process) == 0
    assert "tci-run" not in shack.log()


def test_a_launcher_that_ignores_term_is_killed(shack):
    shack.times["STOP_LIMIT"] = 0.6
    shack.modem_below(then=DEAF)
    shack.does("tci-run-rx", f'kill -0 $(cat "$top/modem.pid") 2>/dev/null '
                             f'&& echo "still there" >> "$top/log"\nexit 0\n')
    process = shack.start()
    until(lambda: "modem" in shack.log())
    modem = shack.modem()
    began = time.monotonic()
    assert stop(process) == 0
    assert time.monotonic() - began >= 0.6
    assert not alive(modem)
    assert shack.log()[-1] == "tci-run rx"


def test_what_a_launcher_leaves_behind_is_ended(shack):
    """It ended by itself; the modem still holds the radio."""
    shack.times["STOP_LIMIT"] = 0.6
    shack.modem_below(then="sleep 0.4; exit 1\n")
    process = shack.start()
    until(lambda: "modem" in shack.log())
    modem = shack.modem()
    until(lambda: "tci-run rx" in shack.log())
    assert not alive(modem)
    assert stop(process) == 0


def test_stop_while_waiting_to_start_again(shack):
    shack.times["RESTART"] = 60
    shack.does("tci-run", "exit 1\n")
    process = shack.start()
    until(lambda: shack.record().get("phase") == "waiting" and "tci-run rx" in shack.log())
    began = time.monotonic()
    assert stop(process) == 0
    assert time.monotonic() - began < SOON
    assert shack.log() == ["tci-precheck", "put_back", "tci-run", "tci-run rx"]


def test_the_lifeline_closing_is_a_stop(shack):
    read_end, write_end = os.pipe()
    holder = subprocess.Popen(["sleep", "60"], pass_fds=(write_end,))
    process = shack.start(lifeline=(read_end, None))
    os.close(write_end)
    served(shack)
    assert process.poll() is None
    holder.send_signal(signal.SIGKILL)
    holder.wait()
    assert process.wait(60) == 0
    assert shack.log()[-2:] == ["tci-run ended", "tci-run rx"]
    assert not shack.serving().exists()


def test_what_comes_through_the_lifeline_is_no_stop(shack):
    process = shack.start()
    served(shack)
    os.write(process.lifeline, b"hello")
    goes_on(shack)
    assert process.poll() is None
    assert stop(process) == 0


def test_a_second_runner_waits_for_the_first(shack):
    shack.does("tci-run-rx", 'sleep 0.4; echo "rx done" >> "$top/log"\n')
    first = shack.start()
    served(shack)
    first.send_signal(signal.SIGTERM)
    until(lambda: "tci-run rx" in shack.log())
    second = shack.start("varanny")
    served(shack, "varanny-run")
    log = shack.log()
    assert log.index("rx done") < log.index("varanny-precheck")
    assert first.wait(60) == 0
    assert stop(second) == 0


def test_a_lock_that_stays_held_is_exit_1(shack):
    shack.times["LOCK_WAIT"] = 0.3
    with runner.lock(shack.paths) as mine:
        assert mine
        assert shack.start().wait(60) == 1
        # A stop does not wait for the lock.
        shack.times["LOCK_WAIT"] = 60
        waiting = shack.start()
        os.close(waiting.lifeline)
        waiting.lifeline = None
        assert waiting.wait(60) == 0
    assert shack.log() == []


def test_a_folder_that_cannot_be_written_is_exit_1(shack):
    (shack.top / "run" / "runner.lock").mkdir()
    assert shack.start().wait(60) == 1
    assert shack.log() == []


def test_wrong_use_is_exit_2(shack):
    assert shack.start("bridge").wait(60) == 2
    wrong = subprocess.run(
        [*shack.command(), "tci", "--home", "x", "--settings", "x", "--run", "x",
         "--lifeline", "250"], env={**os.environ, "PYTHONPATH": str(ROOT / "station")},
        capture_output=True)
    assert wrong.returncode == 2
    assert shack.log() == []


def test_a_killed_runner(shack, station, monkeypatch):
    shack.times["STOP_LIMIT"] = 0.5
    monkeypatch.setattr(runner, "STOP_LIMIT", 0.5)
    monkeypatch.setattr(runner, "COMMAND", shack.command())
    shack.modem_below()
    shack.does("tci-run-rx", f'! ps -axww -o command= | grep -v grep | grep -q '
                             f'"{shack.home}/lib/tci-run$" || echo "both at once" >> "$top/log"\n')
    station.start("tci")
    until(lambda: "modem" in shack.log())
    record = until(lambda: len(shack.record().get("groups", ())) == 2 and shack.record())
    modem, launcher = shack.modem(), record["groups"][0]["pgid"]
    os.kill(record["runner"], signal.SIGKILL)
    until(lambda: station.status().word == "failed")
    until(lambda: shack.log().count("tci-run") == 2)
    assert station.status().word == "failed"            # it restarted
    log = shack.log()
    assert not alive(launcher)
    assert "both at once" not in log
    assert log.index("tci-run rx") < len(log) - 1 - log[::-1].index("tci-precheck")
    assert shack.record()["runner"] != record["runner"]


def test_a_stop_right_after_the_runner_was_killed(shack, station):
    """The stop returns once the launcher is gone and the radio returned."""
    station.start("tci")
    served(shack)
    os.kill(shack.record()["runner"], signal.SIGKILL)
    station.stop()
    assert not running(str(shack.home / "lib"))
    assert shack.log()[-1] == "tci-run rx"
    assert shack.log().count("tci-run") == 1
    assert not shack.serving().exists()
    assert station.status() == ("", "inactive", "")


def test_leftovers_of_a_killed_runner_are_ended_by_hand(shack, monkeypatch):
    monkeypatch.setattr(runner, "STOP_LIMIT", 0.5)
    shack.modem_below(then=DEAF)
    process = shack.start()
    until(lambda: len(shack.record().get("groups", ())) == 2)
    process.kill()
    process.wait()
    modem = shack.modem()
    assert alive(modem)
    runner.end_leftovers(shack.paths)
    assert not alive(modem)
    assert not running(str(shack.home / "lib"))
    assert not (shack.top / "run" / "runner.json").exists()
    assert shack.serving().exists()
    assert runner.return_to_receive(shack.paths) is True
    assert not shack.serving().exists()
    assert not (shack.top / "run" / "runner.json").exists()
    assert shack.log()[-1] == "tci-run rx"


def test_the_leftovers_of_a_living_runner_are_left_alone(shack, monkeypatch):
    process = shack.start()
    served(shack)
    monkeypatch.setattr(runner, "LOCK_WAIT", 0.3)
    runner.end_leftovers(shack.paths)
    assert runner.return_to_receive(shack.paths) is False
    assert process.poll() is None
    assert shack.log()[-1] == "tci-run"
    assert stop(process) == 0


def test_a_stop_while_leftovers_are_ended_returns_the_radio(shack):
    shack.times["STOP_LIMIT"] = 1
    abandoned(shack)
    process = shack.start()
    until(lambda: "ending what the last one left behind" in shack.said())
    assert stop(process) == 0
    assert shack.log() == ["tci-precheck", "put_back", "tci-run", "tci-run rx"]
    assert not shack.serving().exists()
    assert not (shack.top / "run" / "runner.json").exists()


def test_nothing_starts_beside_leftovers_that_cannot_be_ended(shack):
    """The processes cannot be listed when the next runner starts."""
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    old = abandoned(shack)
    kept = (shack.top / "run" / "runner.json").read_bytes()
    (shack.top / "blind").write_text("")
    process = shack.start()
    until(lambda: "cannot be listed" in shack.said())
    tries_on(shack)
    assert alive(old) and process.poll() is None
    assert (shack.top / "run" / "runner.json").read_bytes() == kept
    assert shack.said().count("cannot be listed") == 1
    (shack.top / "blind").unlink()
    served(shack)
    assert not alive(old)
    assert "beside" not in shack.log()
    assert shack.log()[-4:] == ["tci-precheck", "tci-run rx", "put_back", "tci-run"]
    assert stop(process) == 0


def test_a_stop_with_leftovers_that_cannot_be_ended(shack, monkeypatch):
    """The radio is returned all the same. What may still run stays on
    record, and so does its radio, for a return after its end."""
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    old = abandoned(shack)
    kept = (shack.top / "run" / "runner.json").read_bytes()
    (shack.top / "blind").write_text("")
    process = shack.start()
    until(lambda: "cannot be listed" in shack.said())
    assert stop(process) == 1
    assert alive(old)
    assert shack.log()[-2:] == ["tci-run rx", "beside"]
    assert (shack.top / "run" / "runner.json").read_bytes() == kept
    assert shack.serving().exists()
    (shack.top / "blind").unlink()
    monkeypatch.setattr(runner, "STOP_LIMIT", 0.3)
    assert runner.return_to_receive(shack.paths) is True
    assert not alive(old)
    assert shack.log()[-1] == "tci-run rx"
    assert not shack.serving().exists()


def test_one_failed_listing_does_not_end_the_ending(shack, monkeypatch):
    old = abandoned(shack)
    monkeypatch.setattr(runner, "STOP_LIMIT", 0.5)
    real, calls = procs.look, []

    def look(*limit):
        calls.append(1)
        return None if len(calls) in (1, 3) else real(*limit)
    monkeypatch.setattr(procs, "look", look)
    assert runner.end_leftovers(shack.paths) is True
    assert not alive(old)
    assert not (shack.top / "run" / "runner.json").exists()


def test_the_station_waits_for_leftovers_that_cannot_be_ended(shack, station, monkeypatch):
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    for name in ("STOP_LIMIT", "KILL_WAIT"):
        monkeypatch.setattr(runner, name, 0.3)
    monkeypatch.setattr(runner, "COMMAND", shack.command())
    real = procs.look
    monkeypatch.setattr(procs, "look", lambda *limit: None if (shack.top / "blind").exists()
                        else real(*limit))
    shack.does("tci-run", DEAF)
    station.start("tci")
    served(shack)
    first = shack.record()
    old = first["groups"][0]["pgid"]
    shack.does("tci-precheck", f'! kill -0 {old} 2>/dev/null || echo "beside" >> "$top/log"\n')
    (shack.top / "blind").write_text("")
    os.kill(first["runner"], signal.SIGKILL)
    until(lambda: station.status().word == "failed")
    second = until(lambda: station._keeper.again and station._keeper.proc)
    tries_on(shack)
    assert second.poll() is None and station._keeper.again == 1     # one, and it waits
    assert shack.log() == ["tci-precheck", "put_back", "tci-run"]
    (shack.top / "blind").unlink()
    until(lambda: shack.log().count("tci-run") == 2)
    assert "beside" not in shack.log() and not alive(old)
    # The same at a stop: it returns, and says nothing is over.
    served(shack)
    now = shack.record()
    (shack.top / "blind").write_text("")
    os.kill(now["runner"], signal.SIGKILL)
    station.stop()
    assert shack.log()[-1] == "tci-run rx"
    assert shack.record()["groups"] == now["groups"]
    assert shack.serving().exists()
    (shack.top / "blind").unlink()
    monkeypatch.setattr(runner, "KILL_WAIT", 10)
    assert runner.return_to_receive(shack.paths) is True


def test_a_stop_while_the_station_waits_to_start_a_runner(shack, station, monkeypatch):
    """What was left behind could not be ended, and the next runner, whose
    work the return to receive would be, never comes."""
    shack.does("tci-run", DEAF)
    station.start("tci")
    served(shack)
    before = shack.record()
    for name, value in (("STOP_LIMIT", 0.3), ("KILL_WAIT", 0.3), ("RESTART", 60)):
        monkeypatch.setattr(runner, name, value)
    real = procs.look
    monkeypatch.setattr(procs, "look", lambda *limit: None if (shack.top / "blind").exists()
                        else real(*limit))
    keeper, pausing = station._keeper, threading.Event()
    wait = keeper.off.wait

    def pause(seconds):
        pausing.set()
        return wait(seconds)
    monkeypatch.setattr(keeper.off, "wait", pause)
    (shack.top / "blind").write_text("")
    os.kill(before["runner"], signal.SIGKILL)
    assert pausing.wait(60)
    assert "tci-run rx" not in shack.log()
    station.stop()
    assert shack.log() == ["tci-precheck", "put_back", "tci-run", "tci-run rx"]
    assert shack.serving().exists()
    assert shack.record() == before                     # it names what still runs
    (shack.top / "blind").unlink()
    assert alive(before["groups"][0]["pgid"]) and unnamed(shack) == []
    monkeypatch.setattr(runner, "KILL_WAIT", 10)
    assert runner.return_to_receive(shack.paths) is True


def test_a_stop_while_another_runner_is_at_work(shack, station):
    """Ours only waited for it. The stop ends with the radio returned."""
    with runner.lock(shack.paths) as mine:
        assert mine
        shack.on_record()
        station.start("tci")
        keeper = station._keeper
        until(lambda: keeper.proc)
        stopping = threading.Thread(target=station.stop, daemon=True)
        stopping.start()
        assert until(lambda: keeper.proc.poll() is not None)
    stopping.join(60)
    assert not stopping.is_alive()
    assert shack.log() == ["tci-run rx"]
    assert not shack.serving().exists()


def test_no_launcher_runs_beside_an_rx_that_outlives_kill(shack):
    """As one does that is stuck in a serial driver."""
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3, RX_LIMIT=0.5)
    shack.on_record()
    shack.does("tci-run-rx", 'echo $$ > "$top/rx.pid"\n' + DEAF)
    shack.modem_below()
    (shack.top / "stuck").write_text("")
    process = shack.start()
    until(lambda: "tci-run rx" in shack.log())
    rx = int(until(lambda: (shack.top / "rx.pid").read_text()
                   if (shack.top / "rx.pid").exists() else ""))
    until(lambda: shack.record().get("phase") == "waiting" or "tci-run" in shack.log())
    assert shack.log() == ["tci-precheck", "tci-run rx"]
    tries_on(shack, 10)
    assert shack.log() == ["tci-precheck", "tci-run rx"]
    assert alive(rx) and rx in [group["pgid"] for group in shack.record()["groups"]]
    assert shack.record()["phase"] == "waiting" and unnamed(shack) == []

    shack.does("tci-run-rx", tells_of(rx))
    shack.does("tci-precheck", tells_of(rx))
    (shack.top / "stuck").unlink()
    served(shack)
    until(lambda: len(shack.record()["groups"]) == 2)
    assert shack.record()["phase"] == "running" and unnamed(shack) == []
    assert not alive(rx) and "beside" not in shack.log()
    assert stop(process) == 0
    assert not running(str(shack.top / "modem.py"))


def test_no_launcher_runs_beside_what_a_precheck_left(shack):
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3, REFRESH_EVERY=0.1)
    shack.mac()
    shack.modem_below("tci-precheck", then="sleep 0.5; exit 0\n")
    (shack.top / "stuck").write_text("")
    process = shack.start()
    until(lambda: "modem" in shack.log())
    modem = shack.modem()
    until(lambda: shack.record().get("phase") == "waiting" or "tci-run" in shack.log())
    assert shack.log() == ["tci-precheck", "modem"]     # and no refresh
    tries_on(shack, 10)
    assert shack.log() == ["tci-precheck", "modem"]     # and no refresh
    assert alive(modem) and unnamed(shack) == []
    assert shack.record()["phase"] == "waiting"

    shack.does("tci-precheck", tells_of(modem))
    (shack.top / "stuck").unlink()
    served(shack)
    assert shack.record()["phase"] == "running" and unnamed(shack) == []
    assert not alive(modem) and "beside" not in shack.log()
    assert stop(process) == 0


def test_no_refresh_beside_what_a_launcher_left(shack):
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3, REFRESH_EVERY=0.1)
    shack.mac()
    shack.modem_below(then="sleep 0.5; exit 1\n")
    (shack.top / "stuck").write_text("")
    process = shack.start()
    until(lambda: runner.STILL_THERE in shack.said())
    until(lambda: not running(f"refresh --home {shack.home}"))
    before = shack.log()
    tries_on(shack, 10)
    assert shack.log() == before
    (shack.top / "stuck").unlink()
    shack.does("tci-run", SERVE)
    served(shack)
    until(lambda: shack.log().count("refresh") > before.count("refresh") + 1)
    assert stop(process) == 0


def test_an_rx_at_a_stop_is_named_beside_older_leftovers(shack):
    """While it runs; after it the record is again as it was."""
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    old = abandoned(shack)
    file = shack.top / "run" / "runner.json"
    kept = file.read_bytes()
    shack.does("tci-run-rx", 'echo $$ > "$top/rx.pid"\n'
               'while [ ! -f "$top/go" ]; do sleep 0.05; done\n')
    (shack.top / "stuck").write_text("")
    process = shack.start()
    until(lambda: runner.STILL_THERE in shack.said())
    assert file.read_bytes() == kept
    process.send_signal(signal.SIGTERM)
    until(lambda: (shack.top / "rx.pid").exists())
    assert alive(old) and unnamed(shack) == []
    (shack.top / "go").write_text("")
    assert process.wait(60) == 1
    assert file.read_bytes() == kept
    (shack.top / "stuck").unlink()
    assert runner.end_leftovers(shack.paths, 0) is True


def test_a_stop_that_cannot_list_the_processes_keeps_their_record(shack):
    shack.times.update(STOP_LIMIT=0.5, KILL_WAIT=0.3)
    shack.modem_below(then=DEAF)
    process = shack.start()
    until(lambda: len(shack.record().get("groups", ())) == 2)
    launcher, modem = shack.record()["groups"][0]["pgid"], shack.modem()
    (shack.top / "blind").write_text("")
    assert stop(process) == 1
    assert not alive(launcher)                          # its own child
    assert alive(modem)
    assert modem in [group["pgid"] for group in shack.record()["groups"]]
    assert shack.log()[-1] == "tci-run rx" and shack.serving().exists()
    (shack.top / "blind").unlink()
    assert runner.end_leftovers(shack.paths, 0) is True
    assert not alive(modem)


def test_what_outlives_kill_stays_on_record_until_it_has_ended(shack):
    """As a process does that waits in a driver."""
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    shack.modem_below(then="sleep 0.3; exit 1\n")
    (shack.top / "stuck").write_text("")
    process = shack.start()
    until(lambda: "modem" in shack.log())
    modem = shack.modem()
    shack.does("tci-precheck", f'! kill -0 {modem} 2>/dev/null || echo "beside" >> "$top/log"\n')
    until(lambda: "may still run" in shack.said())
    tries_on(shack, 10)
    assert modem in [group["pgid"] for group in shack.record()["groups"]]
    assert shack.said().count("may still run") == 1
    assert shack.log() == ["tci-precheck", "put_back", "tci-run", "modem"]
    shack.does("tci-run", SERVE)
    (shack.top / "stuck").unlink()
    served(shack)
    assert "beside" not in shack.log() and not alive(modem)
    assert shack.log()[4:] == ["tci-precheck", "tci-run rx", "put_back", "tci-run"]
    assert stop(process) == 0


def test_a_stop_with_a_launcher_that_outlives_kill(shack):
    shack.times.update(STOP_LIMIT=0.3, KILL_WAIT=0.3)
    shack.does("tci-run", DEAF)
    process = shack.start()
    served(shack)
    launcher = shack.record()["groups"][0]["pgid"]
    (shack.top / "stuck").write_text("")
    assert stop(process) == 1
    assert [group["pgid"] for group in shack.record()["groups"]] == [launcher]
    (shack.top / "stuck").unlink()
    assert runner.end_leftovers(shack.paths, 0) is True
    assert not alive(launcher)


def test_what_was_started_since_the_last_look_is_ended_too(shack):
    """The launcher dies of TERM at once, and its modem is an orphan."""
    shack.times.update(LOOK_EVERY=60, STOP_LIMIT=0.5)
    shack.modem_below(then="while :; do sleep 0.05; done\n")
    process = shack.start()
    until(lambda: "modem" in shack.log())
    modem = shack.modem()
    shack.does("tci-run-rx", f'! kill -0 {modem} 2>/dev/null || echo "beside" >> "$top/log"\n')
    assert stop(process) == 0
    assert not alive(modem)
    assert shack.log()[-1] == "tci-run rx"


def test_rx_without_a_temporary_folder(shack, monkeypatch):
    def none(*args, **kwargs):
        raise FileNotFoundError("No usable temporary directory found")
    monkeypatch.setattr(runner.tempfile, "TemporaryFile", none)
    shack.on_record()
    assert runner.return_to_receive(shack.paths) is True
    assert shack.log() == ["tci-run rx"]
    assert not shack.serving().exists()


def test_a_group_number_used_again_is_left_alone(shack):
    stranger = subprocess.Popen(["sleep", "60"], start_new_session=True)
    # Its end is taken note of at once, as init does for a real leftover.
    threading.Thread(target=stranger.wait, daemon=True).start()
    try:
        started = procs.look()[stranger.pid].started
        for groups, still_there in (
                ([{"pgid": stranger.pid, "started": "Mon Dec 28 17:29:00 2026"}], True),
                ([{"pgid": stranger.pid, "started": started}], False)):
            runner._write_record(shack.paths, {"runner": 1, "groups": groups})
            runner.end_leftovers(shack.paths)
            assert alive(stranger.pid) is still_there
            assert not (shack.top / "run" / "runner.json").exists()
    finally:
        stranger.kill()
        stranger.wait()


def test_a_list_that_cannot_be_had_keeps_the_record(shack, monkeypatch):
    runner._write_record(shack.paths, {"runner": 1, "groups": [{"pgid": 5, "started": "x"}]})
    monkeypatch.setattr(procs, "look", lambda *limit: None)
    monkeypatch.setattr(runner, "KILL_WAIT", 0.1)
    runner.end_leftovers(shack.paths, 0.2)
    assert shack.record()["groups"][0]["pgid"] == 5


def test_rx_that_fails_keeps_the_record_and_the_stop_succeeds(shack):
    shack.does("tci-run-rx", "echo 'the port is not there'; exit 1\n")
    process = shack.start()
    served(shack)
    assert stop(process) == 0
    assert shack.log()[-1] == "tci-run rx"
    assert shack.serving().exists()
    assert not (shack.top / "run" / "runner.json").exists()
    assert "the port is not there" in shack.said()


def test_a_runner_whose_own_record_stays_is_exit_1(shack):
    process = shack.start()
    served(shack)
    with unwritable(shack.paths.run):
        assert stop(process) == 1
    assert shack.log()[-1] == "tci-run rx" and not shack.serving().exists()
    assert (shack.paths.run / "runner.json").exists()
    assert "runner: the record cannot be removed: " in shack.said()


@pytest.mark.parametrize("record", ["garbage", "gone", "a folder"])
def test_a_record_that_cannot_be_removed_is_no_clean_end(shack, capfd, record):
    """Nobody knows whether what it names still runs. The radio is returned
    all the same."""
    shack.on_record()
    name = shack.paths.run / "runner.json"
    if record == "garbage":
        name.write_text("garbage")
    elif record == "gone":
        runner._write_record(shack.paths, {"runner": 1, "groups": [{"pgid": 999999, "started": "x"}]})
    else:
        name.mkdir()
    with runner.lock(shack.paths):
        pass
    with unwritable(shack.paths.run):
        assert runner.end_leftovers(shack.paths) is False
        said = capfd.readouterr().out
        assert "runner: the record cannot be removed: " in said and str(name) in said
        assert said.endswith("; what it names may still run\n")
        assert runner.return_to_receive(shack.paths) is False
    assert shack.log() == ["tci-run rx"]
    assert shack.serving().exists() and name.exists()
    if record != "a folder":
        assert runner.return_to_receive(shack.paths) is True
        assert not shack.serving().exists() and not name.exists()


def test_a_serving_file_that_cannot_be_removed_does_not_keep_the_other_radio(shack, capfd):
    shack.on_record("varanny")
    os.utime(shack.serving("varanny"), (1, 1))
    shack.on_record("tci")
    with unwritable(shack.serving("tci").parent):
        assert runner.return_to_receive(shack.paths) is False
    assert shack.log() == ["tci-run rx", "varanny-run rx"]
    assert shack.serving("tci").exists() and not shack.serving("varanny").exists()
    said = capfd.readouterr().out
    assert "runner: the serving file cannot be removed: " in said and str(shack.serving("tci")) in said


def test_every_radio_on_record_is_returned_once_the_last_one_first(shack, monkeypatch):
    shack.on_record("varanny")
    os.utime(shack.serving("varanny"), (1, 1))
    shack.on_record("tci")
    shack.does("tci-run-rx", "exit 1\n")
    assert runner.return_to_receive(shack.paths) is False
    assert shack.log() == ["tci-run rx", "varanny-run rx"]
    assert shack.serving("tci").exists() and not shack.serving("varanny").exists()


def test_rx_is_cut_after_10_seconds(shack, monkeypatch):
    assert runner.RX_LIMIT == 10
    monkeypatch.setattr(runner, "RX_LIMIT", 0.5)
    shack.does("tci-run-rx", "sleep 60\n")
    shack.on_record()
    began = time.monotonic()
    assert runner.return_to_receive(shack.paths) is False
    assert time.monotonic() - began < SOON
    assert shack.serving().exists()
    assert not running(str(shack.home / "lib"))


def test_an_rx_is_on_record_while_it_runs(shack):
    """A runner killed in it leaves nothing that holds the port."""
    shack.does("tci-run-rx", "sleep 60\n")
    process = shack.start()
    served(shack)
    process.send_signal(signal.SIGTERM)
    until(lambda: "tci-run rx" in shack.log())
    process.kill()
    process.wait()
    runner.end_leftovers(shack.paths, 1)
    assert not running(str(shack.home / "lib"))


def test_the_whole_stop_fits_in_42_seconds():
    assert (runner.STOP_LIMIT, runner.RX_LIMIT) == (30, 10)
    assert runner.WHOLE_STOP == (runner.STOP_LIMIT + runner.KILL_WAIT + runner.RX_LIMIT
                                 + runner.KILL_WAIT + runner.REFRESH_LAST)
    assert runner.WHOLE_STOP <= 42
    assert (runner.LOCK_WAIT, runner.RESTART, runner.RESTART_GRACE, runner.REFRESH_EVERY,
            runner.LOOK_EVERY) == (45, 2, 120, 5, 1)


def test_no_launcher_inherits_the_lifeline(shack):
    """Beyond its input and output a launcher has no open file."""
    (shack.top / "files.py").write_text(FILES)
    for name in ("tci-precheck", "tci-run", "tci-run-rx"):
        shack.does(name, f'{shlex.quote(sys.executable)} "$top/files.py" > "$top/{name}.files"\n'
                   + (SERVE if name == "tci-run" else ""))
    process = shack.start()
    served(shack)
    assert stop(process) == 0
    for name in ("tci-precheck", "tci-run", "tci-run-rx"):
        assert (shack.top / f"{name}.files").read_text() == "[]\n"


FILES = """\
import os
found = []
for fd in range(3, 1024):
    try:
        os.fstat(fd)
        found.append(fd)
    except OSError:
        pass
print(found)
"""


def test_passwords_are_not_shown_in_the_error(shack, station):
    shack.does("tci-run", "echo first; echo 'the Password is abc'; echo last; exit 1\n")
    station.start("tci")
    until(lambda: station.status().word == "failed" and "last" in station.status().error)
    error = station.status().error
    assert "first" in error and "abc" not in error


def test_the_error_is_cut(shack, station):
    shack.does("tci-run", "printf '%05000d\\n' 7 8 9; exit 1\n")
    station.start("tci")
    until(lambda: station.status().word == "failed" and station.status().error)
    assert len(station.status().error) == 2000


@pytest.mark.parametrize("system", ["deb", "mac"])
def test_announcement(shack, system, monkeypatch):
    if system == "mac":
        shack.mac()
    program = shack.top / "bin" / {"deb": "avahi-publish-service", "mac": "dns-sd"}[system]
    program.parent.mkdir()
    program.write_text(f'#!/bin/sh\nprintf "[%s]" "$@" >> {shlex.quote(str(shack.top / "announced"))}\n'
                       'while :; do sleep 0.05; done\n')
    program.chmod(0o755)
    monkeypatch.setenv("PATH", f"{program.parent}:/usr/bin:/bin")
    announced = shack.top / "announced"
    (shack.top / "settings" / "tci.env").write_text("TCI_PORT=40123\n")
    process = shack.start()
    text = until(lambda: announced.exists() and announced.read_text())
    assert text == {"deb": "[Link705 on shack][_tci._tcp][40123]",
                    "mac": "[-R][Link705 on shack][_tci._tcp][local][40123]"}[system]
    assert running(str(program))
    assert stop(process) == 0
    assert not running(str(program))

    announced.unlink()
    for bind in ("127.0.0.1", "::1", '"localhost"'):
        (shack.top / "settings" / "tci.env").write_text(f"TCI_BIND={bind}\n")
        (shack.top / "log").write_text("")
        process = shack.start()
        served(shack)
        goes_on(shack)
        assert len(shack.record()["groups"]) == 1
        assert stop(process) == 0
        assert not announced.exists()

    (shack.top / "settings" / "tci.env").write_text("TCI_PORT=\n")      # the default
    program.unlink()
    (shack.top / "log").write_text("")
    process = shack.start()
    served(shack)
    assert stop(process) == 0


def test_varanny_is_not_announced(shack, monkeypatch):
    program = shack.top / "bin" / "avahi-publish-service"
    program.parent.mkdir()
    program.write_text(f'#!/bin/sh\ntouch {shlex.quote(str(shack.top / "announced"))}\n')
    program.chmod(0o755)
    monkeypatch.setenv("PATH", f"{program.parent}:/usr/bin:/bin")
    process = shack.start("varanny")
    served(shack, "varanny-run")
    goes_on(shack)
    assert len(shack.record()["groups"]) == 1
    assert stop(process) == 0
    assert not (shack.top / "announced").exists()
