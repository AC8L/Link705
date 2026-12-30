"""What the AppImage does when it is started:

  (no command)  the station, and its pages in the browser
  serve         the station, without a browser
  stop          the running one stopped
  --version     the version

The station runs until Ctrl-C, `stop`, the end of the terminal or a logout.
This process holds the other end of the station's lifeline, so the station
stops also when this process is killed. RUN/appimage.lock is held for as long
as it runs and has its process number.

Beside it runs the keeper. The runtime takes the AppImage's files away once
every process that inherited its pipe has ended. The keeper is one more of
those, so that the runner still has the programs that return the radio to
receive when this process and the station are both killed. A mounted
AppImage's files come from a process of the runtime, which SIGINT, SIGTERM and
SIGHUP do not end, so that they stay also when everything is signalled at
once. A kill -9 of that one takes them away; nothing here prevents it.

Exits 0 when done or after a clean end, 1 when it failed or was refused, also
when the radio may not be in receive after a stop, 2 when used wrongly.
"""
import contextlib
import fcntl
import http.client
import io
import json
import os
import re
import select
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
HOME = os.path.join(HERE, "usr", "lib", "link705")
CARD_MARKER = "/usr/local/share/link705/version"
STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
TAKEN = 3                       # the station's exit when its port is taken
OTHER = "other"
SILENT = "silent"
NOT_WELL = "not well"           # in the lock file, where the number was

# Seconds.
START_LIMIT = 90                # a station may first end what an older one left
STOP_LIMIT = 50                 # the station itself takes at most 42
KILL_WAIT = 1                   # for a killed station to be gone
STOP_WAIT = 55                  # `stop`, for all of that
GONE_LIMIT = 45                 # for a station without its launch.py to end
KEEPER_LIMIT = 60               # for the runner to return the radio
ANSWER_LIMIT = 2                # for whoever has the port to answer
ASK_LIMIT = 2                   # for a program of the system to answer
BROWSER_LIMIT = 3               # for xdg-open to fail
CHECK_EVERY = 5                 # the session and the running folder
PAUSE = 0.2


# --- what is said -----------------------------------------------------------

def say(text, to=1):
    """Never raises: the terminal may be gone. Not through sys.stdout, which
    complains at the end of what it could not write."""
    with contextlib.suppress(OSError):
        os.write(to, (text + "\n").encode("utf-8", "surrogateescape"))


def notify(text):
    """The text on the desktop too, when nobody sees standard error."""
    if not os.isatty(2) and shutil.which("notify-send"):
        spawn("notify-send", "Link705", text)


def complain(text):
    say(text, 2)
    notify(text)


def hung(settings):
    return ("Link705 did not stop within 50 seconds. The radio may not be in receive: "
            f"check it. See {log_file(settings)}")


def not_well(settings):
    return ("Link705 stopped, but the radio may not be in receive: "
            f"check it. See {log_file(settings)}")


def this_file():
    """The AppImage as a shell takes it. The runtime names it in APPIMAGE and
    its folder in APPDIR; both may also be another AppImage's."""
    name = os.environ.get("APPIMAGE")
    if not name or os.path.realpath(os.environ.get("APPDIR", "")) != HERE:
        name = os.path.join(HERE, "AppRun")
    return shlex.quote(name)


# --- the system's programs --------------------------------------------------

def _environment():
    """The caller's, without what AppRun set for our own Python."""
    return {k: v for k, v in os.environ.items() if not k.startswith("PYTHON")}


def spawn(*argv):
    """A program that may outlive us, with no file of ours: one that held the
    runtime's pipe would keep the AppImage mounted. None when it cannot be
    started."""
    try:
        return subprocess.Popen(argv, env=_environment(), stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                start_new_session=True)
    except OSError:
        return None


def ask(*argv):
    """What the program prints, or None when it fails or is not there."""
    try:
        done = subprocess.run(argv, env=_environment(), stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=ASK_LIMIT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return done.stdout.decode("utf-8", "replace").strip() if done.returncode == 0 else None


def user():
    return ask("id", "-un") or str(os.geteuid())


def desktop():
    return bool(os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY"))


# --- names and places -------------------------------------------------------

PORT = int(os.environ.get("LINK705_STATION_PORT") or 8705)      # set only by the tests
ADDRESS = f"http://localhost:{PORT}"


def version():
    try:
        with open(os.path.join(HOME, "share", "version"), encoding="utf-8") as f:
            return f.readline().strip()
    except OSError:
        return ""


def folders():
    """SETTINGS and RUN. Nothing is made here."""
    config = os.environ.get("XDG_CONFIG_HOME", "")
    if not os.path.isabs(config):
        config = os.path.expanduser("~/.config")
    settings = os.path.join(config, "link705")
    running = os.environ.get("XDG_RUNTIME_DIR", "")
    with contextlib.suppress(OSError):
        # After su it is another user's.
        if (os.path.isabs(running) and os.path.isdir(running)
                and os.stat(running).st_uid == os.geteuid()):
            return settings, os.path.join(running, "link705")
    return settings, os.path.join(settings, "run")


def log_file(settings):
    return os.path.join(settings, "link705.log")


def make_folders(*names):
    for name in names:
        os.makedirs(name, mode=0o700, exist_ok=True)
        if os.stat(name).st_mode & 0o777 != 0o700:
            os.chmod(name, 0o700)


# --- who runs ---------------------------------------------------------------

class _Received:
    """Bytes that are all here already, as http.client reads a socket."""

    def __init__(self, data):
        self._data = data

    def makefile(self, *args, **kwargs):
        return io.BytesIO(self._data)


def find_station():
    """Who has the port: None for nobody, ("link705", kind, version), OTHER
    for another answer, or SILENT for none in full within ANSWER_LIMIT: that
    may also be Link705's, which starts, ends or hangs."""
    until = time.monotonic() + ANSWER_LIMIT
    asking = http.client.HTTPConnection("127.0.0.1", PORT, timeout=ANSWER_LIMIT)
    try:
        try:
            asking.connect()
        except ConnectionRefusedError:
            return None
        data = b""
        asking.request("GET", "/station", headers={"Connection": "close"})
        while len(data) < 65536:
            left = until - time.monotonic()
            if left <= 0:
                return SILENT
            asking.sock.settimeout(left)
            part = asking.sock.recv(4096)
            if not part:
                break
            data += part
        answer = http.client.HTTPResponse(_Received(data))
        answer.begin()
        told = json.loads(answer.read()) if answer.status == 200 else None
    except OSError:
        return SILENT
    except (ValueError, RecursionError, http.client.HTTPException):
        # Nothing at all is what a station that has just ended says.
        return OTHER if data else SILENT
    finally:
        asking.close()
    if not isinstance(told, dict) or told.get("name") != "link705":
        return OTHER
    kind, its = told.get("kind"), told.get("version")
    if kind not in ("appimage", "deb"):
        return OTHER
    if not isinstance(its, str) or not re.fullmatch(r"[A-Za-z0-9._+-]{1,24}", its):
        its = ""
    return "link705", kind, its


def is_kind(found, kind):
    return isinstance(found, tuple) and found[1] == kind


def take_lock(run):
    """RUN/appimage.lock with our number in it, or None when it is taken."""
    fd = os.open(os.path.join(run, "appimage.lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return None
    os.ftruncate(fd, 0)
    os.write(fd, f"{os.getpid()}\n".encode())
    return fd


def holder(run):
    """What RUN/appimage.lock says while a launch.py holds it, else None. A
    start that finds the lock taken by this look tries again."""
    try:
        fd = os.open(os.path.join(run, "appimage.lock"), os.O_RDONLY)
    except OSError:
        return None
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        return None
    except BlockingIOError:
        return os.read(fd, 32).decode("ascii", "replace").strip()
    finally:
        os.close(fd)


def look(run, wait=time.sleep):
    """find_station, asked twice before a port that no launch.py of this user
    holds counts as another program's: a station that is just ending drops
    its last request."""
    found = find_station()
    if found in (OTHER, SILENT) and holder(run) is None:
        wait(PAUSE)
        found = find_station()
    return found


def went_wrong(settings, run):
    """What to say of the last holder's stop, or None when it went well. The
    holder has taken its number out when its station hung, and put NOT_WELL in
    its place when the station ended with anything but 0."""
    try:
        with open(os.path.join(run, "appimage.lock"), encoding="ascii", errors="replace") as f:
            left = f.read(32).strip()
    except OSError:
        return None
    return {"": hung(settings), NOT_WELL: not_well(settings)}.get(left)


def until_gone(found, run, wait=time.sleep):
    """Whom find_station finds once an AppImage's station that no launch.py of
    this user holds has gone away. After GONE_LIMIT it is another user's."""
    until = time.monotonic() + GONE_LIMIT
    while (found in (OTHER, SILENT) or is_kind(found, "appimage")) and time.monotonic() < until:
        if holder(run) is not None or wait(PAUSE):
            break
        found = find_station()
    return found


# --- what ends a run --------------------------------------------------------

class Stop:
    """`asked` once SIGINT, SIGTERM or SIGHUP has come."""

    def __init__(self):
        self.asked = False
        # Python writes a signal's number there, which ends a wait at once.
        self._wake, wake_in = os.pipe()
        os.set_blocking(self._wake, False)
        os.set_blocking(wake_in, False)
        signal.set_wakeup_fd(wake_in, warn_on_full_buffer=False)
        for number in STOPS:
            signal.signal(number, self._ask)
        signal.signal(signal.SIGCHLD, lambda number, frame: None)
        # The runtime hands on what its caller had blocked.
        signal.pthread_sigmask(signal.SIG_UNBLOCK, (*STOPS, signal.SIGCHLD))

    def _ask(self, number, frame):
        self.asked = True

    def wait(self, seconds):
        """Until a signal, also that of a child's end, or for that long.
        Whether a stop is asked for."""
        if select.select([self._wake], [], [], max(0, seconds))[0]:
            with contextlib.suppress(BlockingIOError):
                os.read(self._wake, 4096)
        return self.asked


class Session:
    """The desktop's session. Not every desktop ends a user's programs when
    he logs out."""

    def __init__(self):
        self._id = os.environ.get("XDG_SESSION_ID") if desktop() else None
        self._failed = 0
        if self._id and self._state() is None:
            self._id = None

    def _state(self):
        return ask("loginctl", "show-session", self._id, "-p", "State", "--value")

    def closing(self):
        if not self._id:
            return False
        state = self._state()
        self._failed = self._failed + 1 if state is None else 0
        return state == "closing" or self._failed >= 2


def start_keeper(pipe, run, not_its):
    """A process that keeps every file this one was started with until `pipe`
    has no writer any more and the runner has let go of RUN/runner.lock."""
    if os.fork():
        return
    try:
        for number in STOPS:
            signal.signal(number, signal.SIG_IGN)
        signal.set_wakeup_fd(-1)
        for fd in not_its:
            os.close(fd)
        os.setsid()
        os.chdir("/")
        null = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2):
            os.dup2(null, fd)
        # Opened now: after a logout the folder may be gone.
        lock = None
        with contextlib.suppress(OSError):
            lock = os.open(os.path.join(run, "runner.lock"), os.O_RDWR | os.O_CREAT, 0o600)
        while os.read(pipe, 4096):
            pass
        until = time.monotonic() + KEEPER_LIMIT
        while time.monotonic() < until:
            if lock is None:    # nobody can say when the runner is done
                time.sleep(PAUSE)
                continue
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                time.sleep(PAUSE)
    finally:
        os._exit(0)


# --- the station ------------------------------------------------------------

class Station:
    """Our own station, with its lifeline and its keeper."""

    def __init__(self, settings, run, lock, stop):
        self._settings = settings
        self._log = log_file(settings)
        self._lock = lock
        self._run = run
        self._stop = stop
        self._session = Session()
        lifeline, self._lifeline = os.pipe()
        kept, self._keeper = os.pipe()
        start_keeper(kept, run, (lock, lifeline, self._lifeline, self._keeper))
        os.close(kept)
        env = dict(os.environ, PYTHONPATH=os.path.join(HOME, "lib", "station"))
        # Its standard output is what it also writes to its log itself, and a
        # terminal that is held up would hold up the station.
        log = os.open(self._log, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        self._child = subprocess.Popen(
            [os.path.join(HOME, "python", "bin", "python3"), "-m", "link705station", "serve",
             "--home", HOME, "--settings", settings, "--run", run, "--lifeline", str(lifeline)],
            cwd="/", env=env, pass_fds=(lifeline, self._keeper), start_new_session=True,
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log)
        os.close(log)
        os.close(lifeline)

    def let_go(self):
        os.close(self._lifeline)
        os.close(self._keeper)

    def end(self):
        """The station stopped; the exit code."""
        # First the signal: a terminal that is held up holds up what is said.
        self._child.send_signal(signal.SIGTERM)
        say("Stopping: the radio is returned to receive.")
        until = time.monotonic() + STOP_LIMIT
        while self._child.poll() is None and time.monotonic() < until:
            self._stop.wait(until - time.monotonic())
        code = self._child.poll()
        if code is None:
            # Its end is what makes the runner stop the service and return the
            # radio. Only this process, which is still our child: the runner
            # and the service are to end in their own way.
            self._child.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                self._child.wait(KILL_WAIT)
            os.ftruncate(self._lock, 0)     # says so to `stop`
            complain(hung(self._settings))
        elif code != 0:
            os.ftruncate(self._lock, 0)
            os.pwrite(self._lock, f"{NOT_WELL}\n".encode(), 0)
            complain(not_well(self._settings))
        return 0 if code == 0 else 1

    def _ended(self):
        code = self._child.poll()
        if code != TAKEN:
            complain("Link705 ended unexpectedly. The radio may not be in receive: "
                     f"check it. See {self._log}")
        return TAKEN if code == TAKEN else 1

    def attend(self, command):
        """The station from its start to its end; the exit code, or TAKEN."""
        until = time.monotonic() + START_LIMIT
        while True:
            answers = is_kind(find_station(), "appimage")
            if self._stop.asked:
                return self.end()
            if self._child.poll() is not None:
                return self._ended()
            if answers:
                break
            if time.monotonic() >= until:
                self.end()
                complain(f"Link705 did not start within 90 seconds. See {self._log}")
                return 1
            self._stop.wait(PAUSE)
        self._show(command)
        check = time.monotonic() + CHECK_EVERY
        while not self._stop.asked:
            if self._child.poll() is not None:
                return self._ended()
            if time.monotonic() >= check:
                if not os.path.isdir(self._run) or self._session.closing():
                    break
                check = time.monotonic() + CHECK_EVERY
            self._stop.wait(check - time.monotonic())
        return self.end()

    def _show(self, command):
        text = (f"Link705 is running: {ADDRESS}\n"
                f'To stop it: Ctrl-C here, or "{this_file()} stop".')
        if not desktop():
            text += (f"\nFrom another computer: ssh -L 8705:127.0.0.1:8705 {user()}"
                     f"@{socket.gethostname()}, then open the same address there.")
        say(text)
        if command is None and desktop() and not open_browser(self._stop):
            notify(text)


def open_browser(stop):
    """False when it is seen to fail. xdg-open may run for as long as the
    browser does."""
    browser = spawn("xdg-open", ADDRESS)
    if browser is None:
        return False
    until = time.monotonic() + BROWSER_LIMIT
    while browser.poll() is None and time.monotonic() < until and not stop.asked:
        stop.wait(until - time.monotonic())
    return browser.returncode in (None, 0)


# --- the commands -----------------------------------------------------------

def check_group():
    """Whether the user may open a serial port. The command is only said."""
    for group in ("dialout", "uucp"):
        if ask("getent", "group", group):
            mine = ask("id", "-nG")
            if mine is not None and group not in mine.split():
                complain(f"Your user is not in the group {group}, which may open the radio's "
                         "serial port. Run this once, then log out and in again: "
                         f"sudo usermod -aG {group} {user()}")
            return


def meet(found, command, stop):
    """Beside an AppImage's station that runs already."""
    text = f"Link705 is already running: {ADDRESS}"
    old, new = found[2], version()
    differs = bool(old and new and old != new)
    if differs:
        text += (f"\nIt is version {old}, and this file is {new}. "
                 f'To change over: "{this_file()} stop", then start this file.')
    say(text, 2 if command else 1)
    opened = command is None and desktop() and open_browser(stop)
    if differs or not opened:
        notify(text)
    return 1 if command else 0


def is_root():
    if os.geteuid() != 0 and ask("id", "-u") != "0":
        return False
    complain("Link705 does not run as root. Start it as your own user, without sudo.")
    return True


def start(command):
    if is_root():
        return 1
    if os.path.lexists(os.environ.get("LINK705_APPIMAGE_ROOT", "") + CARD_MARKER):
        complain("This computer is a Link705 card, or was set up by install.sh. "
                 "It has all of this already: open its own pages.")
        return 1
    settings, run = folders()
    stop = Stop()
    taken = False
    until = time.monotonic() + START_LIMIT
    while not stop.asked:
        found = look(run, stop.wait)
        if is_kind(found, "appimage"):
            taken = False
            if holder(run) is None:
                found = until_gone(found, run, stop.wait)
            if stop.asked:
                break
            if is_kind(found, "appimage"):
                return meet(found, command, stop)
        if is_kind(found, "deb"):
            complain("Link705 is already running on this computer, from its deb package: "
                     f"{ADDRESS}. To use this file, remove the package first: "
                     "sudo apt remove link705")
            return 1
        if (found in (OTHER, SILENT) or taken) and holder(run) is None:
            complain(f"Port {PORT} is used by another program. Link705 needs it.")
            return 1
        if found is None:
            make_folders(settings, run)
            lock = take_lock(run)
            if lock is not None:
                check_group()
                if stop.asked:
                    break
                station = Station(settings, run, lock, stop)
                code = station.attend(command)
                if code != TAKEN:
                    return code
                station.let_go()
                os.close(lock)
                taken = True
                until = time.monotonic() + START_LIMIT
                continue
        # Another start of this user is on its way.
        if time.monotonic() >= until:
            complain("Link705 did not start within 90 seconds. "
                     f"See {log_file(settings)}")
            return 1
        stop.wait(PAUSE)
    return 0


def end_holder(run):
    """The launch.py that holds the lock ended; whether it has."""
    until = time.monotonic() + STOP_WAIT
    told = None
    while time.monotonic() < until:
        number = holder(run)
        if number is None or (told and number not in ("", NOT_WELL, told)):
            return True
        time.sleep(0.1)
        # A new holder's lock has the last one's number for a moment, so a
        # number counts when it is there twice.
        if told is None and number.isdigit() and int(number) > 1 and holder(run) == number:
            with contextlib.suppress(ProcessLookupError):
                os.kill(int(number), signal.SIGTERM)
                # One that Ctrl-Z suspended does nothing before this.
                if holder(run) == number:
                    os.kill(int(number), signal.SIGCONT)
            told = number
    return False


def runner_done(run):
    """Whether RUN/runner.lock is free, or gets free within GONE_LIMIT. The
    runner holds it until the radio is returned, also after its station has
    ended. False also when it cannot be known. The lock is only tried."""
    until = time.monotonic() + GONE_LIMIT
    while True:
        try:
            fd = os.open(os.path.join(run, "runner.lock"), os.O_RDWR)
        except FileNotFoundError:
            return True         # there was never a runner
        except OSError:
            return False
        try:
            fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            if time.monotonic() >= until:
                return False
        except OSError:
            return False
        finally:
            os.close(fd)
        time.sleep(PAUSE)


def stopped(settings, run, text=None):
    """The end of a `stop` that found nothing running any more; its exit code."""
    if not runner_done(run):
        complain(hung(settings))
        return 1
    if text:
        say(text)
        notify(text)
    return 0


def stop_running():
    if is_root():
        return 1
    settings, run = folders()
    ours = False
    while True:
        if holder(run) is not None:
            if ours:
                # Started again since. The runner before may still be at work.
                return stopped(settings, run)
            if not end_holder(run):
                complain("Link705 did not stop within 55 seconds.")
                return 1
            ours = True
            continue
        wrong = went_wrong(settings, run) if ours else None
        if wrong:
            complain(wrong)
            return 1
        # A free lock does not say that the station has ended.
        found = look(run)
        if not ours and found in (None, OTHER):
            return stopped(settings, run, "Link705 is not running.")
        found = until_gone(found, run)
        if found is None:
            return stopped(settings, run)
        if holder(run) is not None:
            continue
        if isinstance(found, tuple) and not ours:
            complain("Link705 is running, but this user did not start it from an AppImage. "
                     "Nothing was stopped.")
        else:
            complain(hung(settings))
        return 1


def main(args):
    if args == ["--version"]:
        say(f"Link705 {version()}")
        return 0
    if args == ["stop"]:
        return stop_running()
    if args in ([], ["serve"]):
        return start(args[0] if args else None)
    say(f"Usage: {this_file()} [serve | stop | --version]", 2)
    return 2


if __name__ == "__main__":
    # A standard file that is closed would be the number of the next one opened.
    while True:
        null = os.open(os.devnull, os.O_RDWR)
        if null > 2:
            os.close(null)
            break
    try:
        result = main(sys.argv[1:])
    except KeyboardInterrupt:
        result = 1
    except OSError as e:
        complain(f"Link705: {e}")
        result = 1
    os._exit(result)
