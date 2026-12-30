"""One service of the card, run as the card's systemd unit runs it.

  python3 -m link705station.runner tci|varanny --home DIR --settings DIR
      --run DIR --lifeline FD

The process does the unit's steps around the card's own launchers: the check
before a start, the radio returned to receive, the launcher, what is left of
its processes ended, the radio returned to receive, and all of it again after
2 seconds. SIGTERM or the end of the lifeline (the read end of a pipe whose
other end only the station holds) stops it, in any step. It exits 0 after a
stop, 1 when it could not start or when a process may still run or its record
stays after a stop, 2 when used wrongly.

It is one loop without threads. RUN/runner.lock is held by whoever runs a
launcher, so there is never a second one beside it. RUN/runner.json names the
process groups, before anything in them runs: when this process is killed,
end_leftovers finds and ends them. While a recorded group has not been seen to
be gone, nothing is started and its record stays.

Runner is the station's side of it.
"""
import argparse
import collections
import contextlib
import fcntl
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from pathlib import Path
from typing import NamedTuple

from . import paths as folders
from . import procs, sound, system
from .log import Log

SERVICES = ("tci", "varanny")

# Seconds.
LOCK_WAIT = 45                  # for the runner before to finish
PRECHECK_LIMIT = 90             # as systemd limits a unit's start
STOP_LIMIT = 30                 # from the stop to KILL, as the units have it
KILL_WAIT = 0.5                 # for processes to be gone after KILL
RX_LIMIT = 10                   # for all records of one return to receive
REFRESH_END = 5                 # for a refresh to end after TERM
REFRESH_LAST = 0.5              # what it gets of that when a stop took long
RESTART = 2                     # before the service is started again
RESTART_GRACE = 120             # a service that restarted counts as failed
REFRESH_EVERY = 5               # the Mac's inputs
LOOK_EVERY = 1                  # for new processes of the launcher
LOOK_ENDING = 0.2               # the same while they are being ended
WHOLE_STOP = STOP_LIMIT + KILL_WAIT + RX_LIMIT + KILL_WAIT + REFRESH_LAST

LINES = 5                       # of a failed service, shown on the pages
ERROR_LIMIT = 2000              # characters
LINE_LIMIT = 4096               # bytes; a longer line is cut in pieces

COMMAND = (sys.executable, "-m", "link705station.runner")
REFRESH = (sys.executable, "-m", "link705station.system")
AVAHI = "avahi-publish-service"
DNS_SD = "/usr/bin/dns-sd"

# What is left of a dead runner.
NOTHING = "nothing"
RECORD = "its record"           # all it names is seen to be gone, but it stays
UNKNOWN = "unknown"             # something may still run

STILL_THERE = "runner: what was left behind may still run"

# The launcher takes this shell's place only once it is told to, so that its
# process group is on record first. The end of its input is a no.
GATE = 'read -r go && exec "$@" </dev/null'


def _own_env():
    """The environment for another program of this package."""
    return {**os.environ, "PYTHONPATH": str(Path(__file__).resolve().parents[1])}


# --- the lock ---------------------------------------------------------------

_inside = threading.RLock()
_held = set()


@contextlib.contextmanager
def lock(paths, wait=None, pause=None):
    """RUN/runner.lock: True inside when it is held, False when it was not
    free within `wait` seconds. A thread that holds it may take it again.

    pause(seconds), when given, waits between two tries and says True to give
    up.
    """
    until = time.monotonic() + (LOCK_WAIT if wait is None else wait)
    if not _inside.acquire(timeout=max(0, until - time.monotonic())):
        yield False
        return
    try:
        name = str(paths.run / "runner.lock")
        if name in _held:
            yield True
            return
        with open(name, "a") as file:
            while True:
                try:
                    fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= until or (pause or time.sleep)(0.1):
                        yield False
                        return
            _held.add(name)
            try:
                yield True
            finally:
                _held.discard(name)
    finally:
        _inside.release()


# --- the record, RUN/runner.json --------------------------------------------

def _record(paths):
    try:
        data = json.loads((paths.run / "runner.json").read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _write_record(paths, record):
    folders.write_whole(paths.run / "runner.json", json.dumps(record) + "\n")


def _record_text(paths):
    """The record as it stands, or None when there is none."""
    try:
        return (paths.run / "runner.json").read_bytes().decode("utf-8", "surrogateescape")
    except FileNotFoundError:
        return None


def _write_beside(paths, text, groups):
    """The record `text`, of leftovers, with an rx's groups added while it
    runs; with none, the record as it was."""
    if groups:
        record = json.loads(text)
        record["groups"] = record["groups"] + groups.as_json()
        text = json.dumps(record) + "\n"
    folders.write_whole(paths.run / "runner.json", text)


def _remove_record(paths, say):
    """True when there is no record any more. False when it stays, which
    say(line) is told: one that could not be read either may name anything."""
    try:
        os.unlink(paths.run / "runner.json")
    except FileNotFoundError:
        pass
    except OSError as e:
        say(f"runner: the record cannot be removed: {e}; what it names may still run")
        return False
    return True


# --- starting and ending programs -------------------------------------------

def _spawn(argv, env, output, on_record):
    """The program in a session of its own, started once on_record(pid) has
    put it on record. OSError when it could not be started."""
    child = subprocess.Popen(["/bin/sh", "-c", GATE, "sh", *map(str, argv)], env=env, cwd="/",
                             stdin=subprocess.PIPE, stdout=output, stderr=subprocess.STDOUT,
                             start_new_session=True, bufsize=0)
    try:
        on_record(child.pid)
    except BaseException:
        child.stdin.close()
        child.wait()
        raise
    with contextlib.suppress(BrokenPipeError):
        child.stdin.write(b"\n")
    child.stdin.close()
    return child


def _kill(child):
    """KILL to the group of a child, whose number is its own until its end
    has been taken note of."""
    if child.poll() is None:
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(child.pid, signal.SIGKILL)


def _now_groups(groups, until):
    """groups brought up to date; the table, or None when there is none by
    the time given or shortly after it."""
    table = procs.look(max(KILL_WAIT, until - time.monotonic()))
    if table is not None:
        groups.look(table)
    return table


def _kill_left(groups, children=()):
    """KILL to the groups, for at most KILL_WAIT, until none is seen any
    more. A listing that fails is tried again; when none can be had, only
    children of this process are surely ours. What is in groups afterwards
    may still run."""
    until = time.monotonic() + KILL_WAIT
    killed = False
    while True:
        for child in children:
            child.poll()
        table = _now_groups(groups, until)
        if table is not None and not groups:
            return
        late = time.monotonic() >= until
        if late and killed:
            return
        if table is not None or late:
            for child in children:
                _kill(child)
        if table is not None:
            groups.signal(signal.SIGKILL, table)
            killed = True
        elif late:
            return
        time.sleep(0.05)


def end_leftovers(paths, limit=None, say=None):
    """Ends what a dead runner recorded: TERM, and KILL to what is left after
    `limit` (30) seconds. True when nothing of it is left, nor its record.
    False when some of it may still run, the record cannot be removed, or a
    runner is alive (its end is waited for at most 45 s): then the record
    stays as it is, for the next time.

    say(line) is told what happens; without it that goes to the log.
    """
    return _leftovers(paths, limit, say) == NOTHING


def _leftovers(paths, limit=None, say=None):
    """end_leftovers; what is left then: NOTHING, RECORD or UNKNOWN."""
    limit = STOP_LIMIT if limit is None else limit
    with lock(paths) as mine:
        if not mine:
            return UNKNOWN
        say = say or Log(paths).line
        named = _record(paths).get("groups")
        if not _end_groups(procs.Groups.from_json(named), limit, say):
            return UNKNOWN
        if _remove_record(paths, say):
            return NOTHING
        # An entry that cannot be read may be of anything.
        known = isinstance(named, list) and all(procs.Groups.from_json([one]) for one in named)
        return RECORD if known else UNKNOWN


def _end_groups(groups, limit, say):
    """TERM to the groups, and KILL after `limit` seconds. True when none is
    left; groups has those that may still run."""
    until = time.monotonic() + limit
    listed = told = False
    while groups and time.monotonic() < until:
        table = _now_groups(groups, until)
        if table is not None:
            listed = True
            if groups and not told:
                say("runner: ending what the last one left behind")
                groups.signal(signal.SIGTERM, table)
                told = True
        if groups:
            time.sleep(min(LOOK_ENDING, max(0, until - time.monotonic())))
    if groups:
        _kill_left(groups)
    if groups:
        if not listed:
            say("runner: the processes cannot be listed")
        say(STILL_THERE)
    return not groups


def _serving(paths):
    """The services with a serving file, the one written last first; and
    {service: why} for those where that cannot be known."""
    found, unknown = [], {}
    for service in SERVICES:
        try:
            found.append(((paths.run / service / "serving").stat().st_mtime_ns, service))
        except FileNotFoundError:
            pass
        except OSError as e:
            unknown[service] = e
    return [service for _, service in sorted(found, reverse=True)], unknown


def _within(limit, until, after=0):
    """The limit, cut so that `after` seconds are left before the time given;
    None is no such time."""
    if until is None:
        return limit
    return min(limit, max(0, until - after - time.monotonic()))


def return_to_receive(paths, until=None):
    """Runs the launcher's rx for every serving file, once each, and removes
    the files of those that succeeded. True when none failed and none of
    those files stayed.

    All of it takes at most 10 seconds; the radio served last comes first.
    While a runner is alive it is that one's work: waits for its end, at most
    45 s, and returns False when it has not come.

    What a dead runner left behind is ended first. When it may still run, the
    radio is returned all the same, but the serving files stay for another
    return after its end, and the answer is False.

    until: the time by which all of it is done, whatever it has reached.
    """
    after = RX_LIMIT + 2 * KILL_WAIT
    with lock(paths, _within(LOCK_WAIT, until, after)) as mine:
        if not mine:
            return False
        ended = end_leftovers(paths, _within(STOP_LIMIT, until, after))
        limit = _within(RX_LIMIT, until, KILL_WAIT)
        return _receive_alone(paths, ended, limit) and ended


def _receive_alone(paths, ended, limit):
    """The return to receive without a runner. Its rx is put on record,
    beside what has not ended; not when that record cannot be read."""
    text, readable = None, True
    if not ended:
        try:
            text = _record_text(paths)
        except OSError:
            readable = False

    def on_record(service, groups):
        if not readable:
            return
        if text is not None:
            _write_beside(paths, text, groups)
        elif groups:
            _write_record(paths, {"runner": 0, "service": service, "phase": "stopping",
                                  "restarted_at": 0, "restarts": 0, "lines": [],
                                  "groups": groups.as_json()})
        else:
            _remove_record(paths, Log(paths).line)

    return _receive(paths, {}, on_record, limit, keep=not ended)


def _receive(paths, envs, on_record, limit, keep):
    """The rx of every serving file, and last of a service where it is not
    known whether there is one. True when all is known, none failed and no
    file stayed that should not. `keep` leaves the files in place. on_record(service,
    groups) puts an rx on record, and is given no groups when it has ended; it
    is not when the rx outlives KILL."""
    log, good = Log(paths), True
    until = time.monotonic() + limit
    serving, unknown = _serving(paths)
    for service in [*serving, *unknown]:
        if service in unknown:
            log.line(f"runner: the serving file cannot be looked at: {unknown[service]}; "
                     "the radio may not be in receive")
            good = False
        why = _rx(paths, service, envs.get(service), until, on_record, log)
        if why:
            log.line(f"{service}-run rx: {why}; the radio may not be in receive")
            good = False
        elif not keep and service not in unknown:
            try:
                os.unlink(paths.run / service / "serving")
            except FileNotFoundError:
                pass
            except OSError as e:
                log.line(f"runner: the serving file cannot be removed: {e}")
                good = False
    return good


def _rx(paths, service, env, until, on_record, log):
    """One launcher's rx: "" when it succeeded, else why not."""
    if time.monotonic() >= until:
        return "no time left"

    def record(pid):
        # The radio comes first: without a record it is returned all the same.
        groups = procs.Groups()
        with contextlib.suppress(OSError, KeyError, TypeError, ValueError):
            groups.add(pid, procs.look() or {})
            on_record(service, groups)

    # So does it without a place for what it says.
    out = None
    with contextlib.suppress(OSError):
        out = tempfile.TemporaryFile()
    with out or contextlib.nullcontext():
        try:
            child = _spawn([paths.home / "lib" / f"{service}-run", "rx"],
                           env or folders.launcher_env(paths, service),
                           out or subprocess.DEVNULL, record)
        except (OSError, ValueError) as e:
            return f"not started: {e}"
        try:
            code = child.wait(max(0, until - time.monotonic()))
            why = f"exit {code}" if code else ""
        except subprocess.TimeoutExpired:
            _kill(child)
            with contextlib.suppress(subprocess.TimeoutExpired):
                child.wait(KILL_WAIT)
            why = "no end in time"
        if child.returncode is not None:
            with contextlib.suppress(OSError):
                on_record(service, procs.Groups())
        if out:
            with contextlib.suppress(OSError):
                out.seek(0)
                said = out.read(64 * 1024).decode("utf-8", "replace").strip()
                if said:
                    log.line(said)
    return why


# --- the runner's process ---------------------------------------------------

class _Service:
    """The runner: one service, until it is stopped."""

    def __init__(self, paths, service, lifeline):
        self.paths, self.service, self.lifeline = paths, service, lifeline
        self.log = Log(paths)
        self.stopping = False
        self.phase = "starting"
        self.restarts = 0
        self.restarted_at = 0
        self.lines = collections.deque(maxlen=LINES)
        self.groups = procs.Groups()
        self.rx_groups = procs.Groups()
        self.left = procs.Groups()  # of this runner, not seen to be gone
        self.older = None       # the record of a runner before, not worked off
        self.said_once = set()
        self.envs = {}
        self.child = None       # the precheck or the launcher
        self.announcement = None
        self.out = None         # what the child says; the read end
        self.partial = b""
        self.refresh = None
        self.refresh_term = None    # when it was told to end
        self.refresh_failed = False
        self.next_refresh = None
        self.next_look = 0
        self.dirty = False
        self.unwritten = False
        self.wake, wake_in = os.pipe()
        os.set_blocking(self.wake, False)
        os.set_blocking(wake_in, False)
        signal.set_wakeup_fd(wake_in, warn_on_full_buffer=False)
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(number, self._on_signal)
        signal.signal(signal.SIGCHLD, lambda number, frame: None)   # only wakes

    @property
    def held(self):
        """Something may still run, of a runner before or of this one. Then
        nothing is started but the rx of a stop."""
        return self.older is not None or bool(self.left)

    def _on_signal(self, number, frame):
        self.stopping = True

    # The loop. Every wait of the runner but the rx's is made of turns.

    def turn(self, until):
        """Waits until something happens, at the latest until the time given,
        and does what every step has in common."""
        wake = [until]
        if self.child:
            wake.append(self.next_look)
        due = None if self.held or self.refresh else self.next_refresh
        if due is not None:
            wake.append(due)
        files = [f for f in (self.lifeline, self.wake, self.out) if f is not None]
        ready = select.select(files, [], [], max(0, min(wake) - time.monotonic()))[0]
        if self.wake in ready:
            with contextlib.suppress(BlockingIOError):
                os.read(self.wake, 4096)
        if self.lifeline in ready and not os.read(self.lifeline, 4096):
            self.lifeline = None
            self.stopping = True
        if self.out in ready:
            self._read()
        if self.announcement and self.announcement.poll() is not None:
            self.announcement = None
        if self.refresh and self.refresh.poll() is not None:
            self._refresh_ended()
        now = time.monotonic()
        if self.stopping:
            self.stop_refresh()
            if self.phase != "stopping":
                self.phase = "stopping"
                self.dirty = True
        elif due is not None and now >= due and not self.refresh:
            self.start_refresh()
        if self.child and now >= self.next_look:
            self.next_look = now + LOOK_EVERY
            table = procs.look()
            if table is not None and self.groups.look(table) or self.unwritten:
                self.dirty = True
        if self.dirty:
            self.write()

    def pause(self, seconds):
        self.turn(time.monotonic() + seconds)
        return self.stopping

    def _read(self):
        """What the child said since the last time. False when that was all."""
        try:
            data = os.read(self.out, 65536)
        except BlockingIOError:
            return False
        *whole, self.partial = (self.partial + data).split(b"\n")
        while len(self.partial) > LINE_LIMIT:
            whole.append(self.partial[:LINE_LIMIT])
            self.partial = self.partial[LINE_LIMIT:]
        if not data:
            whole, self.partial = [self.partial] if self.partial else [], b""
            os.close(self.out)
            self.out = None
        for line in whole:
            self.say(line.decode("utf-8", "replace").rstrip("\r"))
        return bool(data)

    def say(self, line):
        """A line of the service: logged, and kept for the pages. The record
        gets it with the next look, not one by one."""
        self.log.line(line)
        self.lines.append(line[:LINE_LIMIT])
        self.unwritten = True

    def say_once(self, line):
        """A line logged once until all that was left behind has ended."""
        if line not in self.said_once:
            self.said_once.add(line)
            self.log.line(line)

    # The record.

    def _json(self):
        return {"runner": os.getpid(), "service": self.service, "phase": self.phase,
                "restarted_at": self.restarted_at, "restarts": self.restarts,
                "lines": list(self.lines),
                "groups": (self.left.as_json() + self.groups.as_json()
                           + self.rx_groups.as_json())}

    def write(self):
        """The record as things are now. Not being able to write it stops
        nothing that runs already. That of a runner before stays as it is."""
        self.dirty = self.unwritten = False
        if self.older is not None:
            return
        try:
            _write_record(self.paths, self._json())
        except OSError as e:
            self.log.line(f"runner: the record cannot be written: {e}")

    def _put_on_record(self, pid):
        if self.held:
            raise OSError(STILL_THERE)
        table = procs.look()
        if table is None or pid not in table:
            raise OSError("its process cannot be found")
        self.groups.look(table)
        self.groups.add(pid, table)
        _write_record(self.paths, self._json())
        self.dirty = self.unwritten = False

    def _rx_on_record(self, service, groups):
        self.rx_groups = groups
        if self.older is not None:
            _write_beside(self.paths, self.older, groups)
        else:
            _write_record(self.paths, self._json())

    # The steps.

    def start_child(self, *argv):
        read_end, write_end = os.pipe()
        os.set_blocking(read_end, False)
        self.partial = b""
        try:
            self.child = _spawn(argv, self.envs[self.service], write_end, self._put_on_record)
        except BaseException:
            os.close(read_end)
            raise
        finally:
            os.close(write_end)
        self.out = read_end
        self.next_look = time.monotonic() + LOOK_EVERY

    def start(self):
        """Steps 2 to 5. True when the launcher was started. Not beside what
        the precheck or the rx left behind."""
        lib = self.paths.home / "lib"
        try:
            self.envs = {self.service: folders.launcher_env(self.paths, self.service)}
            for other in set(SERVICES) - {self.service}:    # for its rx only
                with contextlib.suppress(OSError, ValueError):
                    self.envs[other] = folders.launcher_env(self.paths, other)
            self.start_child(lib / f"{self.service}-precheck")
        except (OSError, ValueError) as e:
            self.say(f"{self.service}-precheck: not started: {e}")
            return False
        until = time.monotonic() + PRECHECK_LIMIT
        while self.child.poll() is None and time.monotonic() < until and not self.stopping:
            self.turn(until)
        code = self.child.poll()
        if self.stopping:
            return False
        if code != 0:
            self.drain()
            if code is None:
                self.say(f"{self.service}-precheck: no end within {PRECHECK_LIMIT} s")
            else:
                self.log.line(f"{self.service}-precheck: exit {code}")
            return False
        self.end_all()
        if self.stopping or self.held:
            return False

        if self.paths.kind == "mac":
            if not self.refresh:
                self.start_refresh()
            while self.refresh and not self.stopping:
                self.turn(time.monotonic() + 1)
            if self.stopping:
                return False
        self.receive()
        if self.pause(0) or self.held:
            return False
        try:
            sound.put_back(self.paths)
        except Exception as e:
            self.log.line(f"the sound levels could not be put back: {e}")
        if self.pause(0):
            return False

        try:
            self.start_child(lib / f"{self.service}-run")
        except (OSError, ValueError) as e:
            self.say(f"{self.service}-run: not started: {e}")
            return False
        self.phase = "running"
        self.restarted_at = time.monotonic()
        self.write()
        if self.service == "tci":
            self.announce()
        return True

    def receive(self):
        """The radio returned to receive. A stop meanwhile waits for it."""
        _receive(self.paths, self.envs, self._rx_on_record, RX_LIMIT, keep=self.held)
        if self.rx_groups:
            self.left.take(self.rx_groups)
            self.say_once(STILL_THERE)

    def announce(self):
        """The TCI server announced on the network while its launcher runs, as
        tci-announce does it on the card."""
        try:
            settings = folders.in_effect(self.paths, "tci.env")
            bind, port = settings.get("TCI_BIND", ""), settings["TCI_PORT"]
            if bind.startswith("127.") or bind in ("::1", "localhost"):
                return
            if not (port.isascii() and port.isdigit() and 1 <= int(port) <= 65535):
                return
            env = self.envs["tci"]
            name = f"Link705 on {env['LINK705_NAME']}"
            if self.paths.kind == "mac":
                program = shutil.which(DNS_SD)
                argv = [program, "-R", name, "_tci._tcp", "local", str(int(port))]
            else:
                program = shutil.which(AVAHI, path=env["PATH"])
                argv = [program, name, "_tci._tcp", str(int(port))]
            if program:
                self.announcement = _spawn(argv, env, subprocess.DEVNULL, self._put_on_record)
        except (OSError, ValueError) as e:
            self.log.line(f"the TCI server is not announced: {e}")

    def drain(self):
        """The rest of what the child said, without waiting for more."""
        for _ in range(64):
            if self.out is None or not self._read():
                break
        if self.out is not None:
            os.close(self.out)
            self.out = None
        if self.partial:
            self.say(self.partial.decode("utf-8", "replace"))
            self.partial = b""

    def end_all(self):
        """Ends the child, the announcement and all below them: TERM to the
        two, then to what is left once the child has ended, and KILL to
        everything 30 seconds from now. What is not seen to be gone then
        stays on record."""
        until = time.monotonic() + STOP_LIMIT
        if self.child and self.child.poll() is None:
            # Once it has ended, what it started since the last look is
            # nobody's child.
            table = _now_groups(self.groups, until)
            if table is not None:
                self.write()
        for child in (self.child, self.announcement):
            if child:
                child.terminate()
        adopted = told = False  # what the child left behind: found, got TERM
        while True:
            ended = self.child is None or self.child.poll() is not None
            table = procs.look(max(KILL_WAIT, until - time.monotonic()))
            if table is not None:
                if ended and self.child and not adopted:
                    self.groups.adopt(self.child.pid, table)
                    adopted = True
                self.groups.look(table)
            if ended and not self.groups and not self.announcement:
                break
            if time.monotonic() >= until:
                self.log.line(f"{self.service}: not ended {STOP_LIMIT} s after TERM: KILL")
                _kill_left(self.groups, [c for c in (self.child, self.announcement) if c])
                self.announcement = None
                break
            if ended and not told and table is not None:
                self.groups.signal(signal.SIGTERM, table)
                told = True
            self.next_look = until      # looked at here
            self.turn(min(until, time.monotonic() + LOOK_ENDING))
        self.drain()
        # A child that outlives KILL is taken note of by subprocess, which
        # collects it when it has ended.
        self.child = None
        if self.groups:
            self.left.take(self.groups)
            self.say_once(STILL_THERE)
        self.write()

    def clear(self):
        """Ends what is left of a runner before and of this one, as often as
        it takes. False when a stop comes first."""
        while self.held:
            if self.older is not None:
                if end_leftovers(self.paths, say=self.say_once):
                    self.older = None
            else:
                _end_groups(self.left, STOP_LIMIT, self.say_once)
            if not self.held:
                self.said_once.clear()
                break
            until = time.monotonic() + RESTART
            while not self.stopping and time.monotonic() < until:
                self.turn(until)
            if self.stopping:
                return False
        return True

    # The Mac's inputs.

    def start_refresh(self):
        """Its output goes where the runner's goes: it writes the log itself."""
        self.next_refresh = time.monotonic() + REFRESH_EVERY
        self.refresh_term = None
        try:
            self.refresh = subprocess.Popen(
                [*REFRESH, "refresh", "--home", str(self.paths.home),
                 "--settings", str(self.paths.settings), "--run", str(self.paths.run)],
                env=_own_env(), cwd="/", stdin=subprocess.DEVNULL)
        except OSError as e:
            self.log.line(f"the inputs could not be refreshed: {e}")

    def _refresh_ended(self):
        code, self.refresh = self.refresh.returncode, None
        if self.refresh_term is None and bool(code) != self.refresh_failed:
            self.refresh_failed = bool(code)
            self.log.line(f"the inputs could not be refreshed: exit {code}" if code
                          else "the inputs are refreshed again")

    def stop_refresh(self):
        """TERM, on which it ends the tool it has started."""
        self.next_refresh = None
        if self.refresh and self.refresh_term is None:
            self.refresh_term = time.monotonic()
            self.refresh.terminate()

    def end_refresh(self):
        self.stop_refresh()
        if not self.refresh:
            return
        until = max(self.refresh_term + REFRESH_END, time.monotonic() + REFRESH_LAST)
        try:
            self.refresh.wait(max(0, until - time.monotonic()))
        except subprocess.TimeoutExpired:
            self.log.line("the refresh of the inputs did not end: KILL")
            self.refresh.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                self.refresh.wait(KILL_WAIT)

    # All of it.

    def run(self):
        """The service until the stop. The lock is held."""
        code = 0
        self.older = _record_text(self.paths)
        try:
            if self.clear():
                try:
                    _write_record(self.paths, self._json())
                except OSError as e:
                    self.log.line(f"runner: {self.paths.run} cannot be written: {e}")
                    code = 1
                else:
                    self.steps()
        except Exception:
            self.log.line(traceback.format_exc())
            code = 1
            self.stopping = True
            self.stop_refresh()
            try:
                self.end_all()
            except Exception:
                self.log.line(traceback.format_exc())
                self.left.take(self.groups)
        try:
            # On every way out, for whatever radio is on record.
            self.receive()
        finally:
            self.end_refresh()
        if self.held:
            self.phase = "stopping"
            self.write()
            return 1
        return code if _remove_record(self.paths, self.log.line) else 1

    def steps(self):
        """Start, run, end, return to receive, and again. Ends at a stop, with
        the return to receive still to do."""
        while not self.pause(0):
            if self.start():
                while self.child.poll() is None and not self.stopping:
                    self.turn(time.monotonic() + LOOK_EVERY)
                if not self.stopping:
                    self.drain()
                    self.log.line(f"{self.service}-run: ended (exit {self.child.returncode})")
            if not self.stopping:
                self.restarts += 1
                self.phase = "waiting"
            self.end_all()
            if self.stopping:
                break
            if not self.held:
                self.receive()
            until = time.monotonic() + RESTART
            while not self.stopping and time.monotonic() < until:
                self.turn(until)
            if not self.clear():
                break
            if self.stopping:
                break
            self.phase = "starting"
            self.write()


def main(argv=None):
    parser = argparse.ArgumentParser(prog="link705station.runner")
    parser.add_argument("service", choices=SERVICES)
    for name in ("--home", "--settings", "--run"):
        parser.add_argument(name, required=True)
    parser.add_argument("--lifeline", type=int, required=True, metavar="FD")
    args = parser.parse_args(argv)
    try:
        os.set_inheritable(args.lifeline, False)
        os.read(args.lifeline, 0)
    except (OSError, OverflowError, ValueError):
        parser.error(f"--lifeline {args.lifeline} is not an open file to read")
    with contextlib.suppress(PermissionError):
        os.setsid()             # it leads a session already
    try:
        paths = folders.open_paths(args.home, args.settings, args.run)
    except (OSError, ValueError) as e:
        print(f"runner: not started: {e}", file=sys.stderr)
        return 1
    service = _Service(paths, args.service, args.lifeline)
    try:
        with lock(paths, pause=service.pause) as mine:
            if mine:
                return service.run()
            if service.stopping:
                return 0
            service.log.line(f"runner: another one has not ended within {LOCK_WAIT} s")
            return 1
    except OSError as e:
        service.log.line(f"runner: not started: {e}")
        return 1


# --- the station's side -----------------------------------------------------

class Status(NamedTuple):
    service: str
    word: str                   # active | inactive | failed
    error: str


class _Keeper(threading.Thread):
    """Keeps a runner for one service, and starts another when it dies."""

    def __init__(self, paths, service):
        super().__init__(name=f"runner-{service}", daemon=True)
        self.paths, self.service = paths, service
        self.off = threading.Event()
        self.guard = threading.Lock()   # between the start of one and the stop
        self.proc = None
        self.lifeline = None
        self.deadline = None    # of a stop
        self.owed = False       # a runner died: its return to receive
        self.again = 0          # starts after a death
        self.waiting = False    # it died and is not started again yet
        self.lines = []         # of those that died

    def _start(self):
        with self.guard:
            if self.off.is_set():
                return
            read_end, self.lifeline = os.pipe()
            try:
                self.proc = subprocess.Popen(
                    [*COMMAND, self.service, "--home", str(self.paths.home),
                     "--settings", str(self.paths.settings), "--run", str(self.paths.run),
                     "--lifeline", str(read_end)],
                    env=_own_env(), cwd="/", stdin=subprocess.DEVNULL,
                    pass_fds=(read_end,), start_new_session=True)
            finally:
                os.close(read_end)
            self.waiting = False

    def _cut(self):
        with self.guard:
            if self.lifeline is not None:
                os.close(self.lifeline)
                self.lifeline = None

    def run(self):
        try:
            while not self.off.is_set():
                if self._one():
                    self.owed = False
                    return
                self.waiting = True
                self.owed = True
                self._cut()
                self._tidy()
                self.off.wait(RESTART)
                self.again += 1
        finally:
            # The next runner would have done it. There is none.
            if self.owed:
                self._tidy()

    def _one(self):
        """One runner, to its end. True when it ended at a stop with nothing
        left to do."""
        self.proc = None
        try:
            self._start()
            if not self.proc:
                return not self.owed
            code = self.proc.wait()
            if code == 0 and self.off.is_set() and self._all_done():
                return True
            how = f"signal {-code}" if code < 0 else f"exit {code}"
        except OSError as e:
            how = str(e)
        self.lines = (self.lines + self.record().get("lines", [])
                      + [f"runner: ended ({how})"])[-LINES:]
        Log(self.paths).line(self.lines[-1])
        return False

    def _all_done(self):
        """No other runner is at work, for whose end ours only waited, and
        none has left a record."""
        with lock(self.paths, 0) as mine:
            return mine and not (self.paths.run / "runner.json").exists()

    def _tidy(self):
        """What a dead runner left behind ended, and the radio returned."""
        try:
            self._end_and_receive()
        except Exception:
            Log(self.paths).line(traceback.format_exc())

    def _end_and_receive(self):
        # Another runner may be at work. The next one of ours waits for it;
        # at a stop there is no next one.
        wait = self._time(LOCK_WAIT, RX_LIMIT + 2 * KILL_WAIT) if self.off.is_set() else 1
        with lock(self.paths, wait) as mine:
            if not mine:
                return
            left = _leftovers(self.paths, self._time(STOP_LIMIT, RX_LIMIT + 2 * KILL_WAIT))
            # Beside what may still run only a stop returns the radio. The
            # next runner starts nothing before all has ended and the record
            # is gone: it would not return the radio before that either.
            if left != UNKNOWN or self.off.is_set():
                _receive_alone(self.paths, left == NOTHING, self._time(RX_LIMIT, 0))
                self.owed = False

    def _time(self, limit, after):
        """The limit, cut so that `after` seconds of a stop's time are left."""
        return _within(limit, self.deadline, after)

    def record(self):
        """The record, when it is that of the runner started here."""
        proc, record = self.proc, _record(self.paths)
        return record if proc and record.get("runner") == proc.pid else {}

    def stop(self):
        self.deadline = time.monotonic() + WHOLE_STOP
        self.off.set()
        self._cut()
        self.join(WHOLE_STOP + 0.5)
        proc = self.proc
        if self.is_alive() and proc and proc.poll() is None:
            Log(self.paths).line("runner: it did not stop: KILL")
            self.deadline = time.monotonic() + RX_LIMIT + 2 * KILL_WAIT
            proc.kill()
        self.join(WHOLE_STOP)

    def status(self):
        record = self.record()
        phase = record.get("phase", "starting")
        restarts = record.get("restarts", 0) + self.again
        age = time.monotonic() - record.get("restarted_at", 0)
        failed = self.waiting or phase == "waiting" or restarts > 0 and (
            phase == "starting" or phase == "running" and 0 <= age < RESTART_GRACE)
        if not failed:
            return Status(self.service, "active", "")
        lines = (self.lines + record.get("lines", []))[-LINES:]
        error = "\n".join(line for line in lines if "password" not in line.lower())
        return Status(self.service, "failed", error.strip()[:ERROR_LIMIT])


class Runner:
    """The one service that is on. Every method may be called from any
    thread; start and stop take turns, and stop returns once the radio has
    been returned to receive or could not be."""

    def __init__(self, paths):
        self.paths = paths
        self._turn = threading.Lock()
        self._keeper = None
        self._closed = False

    def start(self, service):
        """The service on, the other one stopped first. Returns at once: what
        becomes of it is in status(). Does nothing after a close."""
        if service not in SERVICES:
            raise ValueError(f"no such service: {service!r}")
        with self._turn:
            if self._keeper and self._keeper.service == service:
                return
            self._stop()
            if self._closed:
                return
            self._keeper = _Keeper(self.paths, service)
            self._keeper.start()

    def stop(self):
        with self._turn:
            self._stop()

    def close(self):
        """The last stop: no service starts any more, also not one whose start
        waits for its turn now."""
        self._closed = True
        with self._turn:
            self._stop()

    def _stop(self):
        if self._keeper:
            self._keeper.stop()
            self._keeper = None

    def status(self):
        keeper = self._keeper
        return keeper.status() if keeper else Status("", "inactive", "")


if __name__ == "__main__":
    sys.exit(main())
