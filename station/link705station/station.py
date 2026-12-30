"""What the pages talk to in a package, in the place of link705web.card.Card.

It has Card's methods, with Card's results, and does the work itself: it reads
the state, writes the settings files and has the runner start and stop the
card's launchers. Nothing here needs root. The steps of an action, and its
words when it fails, are those of the card's helpers set-mode, radio and
varanny-save, but for one step: switching on looks for no radio.

One action at a time: another one meanwhile is told so and changes nothing. An
action that stops a service returns once the radio has been returned to
receive, as on a card. state() waits for no action.
"""
import contextlib
import fcntl
import json
import os
import re
import sys
import threading
import time

from link705web.card import NothingFound, Refused, Result

from . import paths as folders
from . import procs, runner, sound, state, system
from .log import Log

MODES = ("tci", "varanny", "standby")

# Seconds.
CHECK_LIMIT = 30                # for radio-config, in an action
DETECT_LIMIT = 120              # for the detector to ask every port
PORTS_WAIT = 2                  # for another program of ours at the radio
LEFT_LIMIT = 5                  # for what a stop has left behind to end
END_LIMIT = 2                   # for an action's program to end after TERM

# The words of the card's helpers.
BUSY = "%s: another action is in progress; try again in a moment"
NO_LOCK = "radio: cannot use the lock in %s"
CANNOT_START = "set-mode: %s cannot be started; nothing was changed"
NAMES = {"tci": "the TCI server", "varanny": "Varanny"}
NOT_CHECKED = "radio: the values could not be checked (exit %s); nothing was changed: %s"
NOT_STOPPED = "radio: %s could not be stopped"
DETECTOR_FAILED = "radio: the detector failed (exit %s); nothing was written"
NOT_SAVED = "radio: the radio found could not be saved (radio-config: exit %s); nothing was written"
NOT_WRITTEN = "tci: could not write %s"
CALL_CHARACTERS = "not a callsign: use letters and digits, and an optional -1 to -15"
CALL_FORM = "not a callsign: 3 to 7 letters and digits, and an optional -1 to -15"
CALL_MIX = "not a callsign: it needs a letter and a digit"
CALL_NONE = "N0CALL is not a callsign"

DONE = Result(True, "", "")

# The detector, as the card's helper runs it: only the standard library and
# the server's own folder, which is not written to.
DETECT = """import sys
sys.path.insert(0, sys.argv.pop(1))
from link705tci.detect import main
sys.exit(main(sys.argv[1:]))"""


def saved_mode(paths):
    """The mode that was chosen last; standby when none can be read."""
    try:
        mode = (paths.settings / "mode").read_text().strip()
    except (OSError, ValueError):
        return "standby"
    return mode if mode in MODES else "standby"


def _absent(method):
    return Refused(False, "", f"{method}: not in this package")


def _failed(*said):
    """What the programs said, then what the action says of it."""
    return Result(False, "", "\n".join(s.strip() for s in said if s.strip()))


def _write(path, text):
    """None, or the result when the file could not be written."""
    try:
        folders.write_whole(path, text)
    except OSError:
        return _failed(NOT_WRITTEN % path)
    return None


def _call_refused(call):
    """Why this is no callsign, by varanny-save's rule; "" when it is one."""
    base = call.partition("-")[0]
    if not re.fullmatch(r"[A-Z0-9-]*", call):
        return CALL_CHARACTERS
    if not re.fullmatch(r"[A-Z0-9]{3,7}(-([1-9]|1[0-5]))?", call):
        return CALL_FORM
    if not (re.search("[A-Z]", base) and re.search("[0-9]", base)):
        return CALL_MIX
    return CALL_NONE if base == "N0CALL" else ""


class Station:
    def __init__(self, paths, runner):
        self.paths = paths
        self.runner = runner
        self._action = threading.Lock()
        self._radio_file = paths.settings / "radio.json"
        self._inputs_said = ""

    # What every action has in common.

    @contextlib.contextmanager
    def _alone(self):
        """True inside when no other action is at work."""
        mine = self._action.acquire(blocking=False)
        try:
            yield mine
        finally:
            if mine:
                self._action.release()

    def _refresh(self):
        """The Mac's inputs as they are now; the last ones when they cannot
        be written, which is logged once."""
        said = ""
        try:
            system.refresh_inputs(self.paths)
        except OSError as e:
            said = f"the inputs could not be refreshed: {e}"
        if said and said != self._inputs_said:
            Log(self.paths).line(said)
        self._inputs_said = said

    def _stop(self):
        """Stops the service that is on, also a failed one: its name, or ""."""
        service = self.runner.status().service
        self.runner.stop()
        # What Varanny waited for is not what it will wait for. The file goes
        # with a stop on a card too.
        with contextlib.suppress(OSError):
            (self.paths.run / "varanny" / "waiting").unlink()
        return service

    @contextlib.contextmanager
    def _stopped(self):
        """The service stopped, and on every way out started again."""
        service = self.runner.status().service
        try:
            yield self._stop()
        finally:
            if service:
                self.runner.start(service)

    def close(self, until):
        """The end of the station: the service stopped, none started any more,
        and the program an action has running, such as the detector, ended.
        No action can begin afterwards. The one at work is waited for until
        the time given."""
        self.runner.close()
        if self._action.acquire(blocking=False):
            return
        while time.monotonic() < until:
            self._end_programs(until)
            if self._action.acquire(timeout=0.2):
                return

    def _end_programs(self, until):
        """Ends the programs started here, each in a group of its own, and
        all below them."""
        table = procs.look(max(0.1, until - time.monotonic())) or {}
        groups = procs.Groups()
        for proc in table.values():
            if proc.ppid == os.getpid() and proc.pgid == proc.pid:
                groups.add(proc.pid, table)
        if groups:
            runner._end_groups(groups, min(END_LIMIT, max(0, until - time.monotonic())),
                               lambda line: None)

    # The state and the modes.

    def state(self, clear_failed: bool = False) -> dict:
        """clear_failed changes nothing: as on a card, a service that is being
        started again and again stays failed, and here there is no other."""
        self._refresh()
        return state.read(self.paths, self.runner.status())

    def rig_status(self) -> dict:
        """The state's part rig_status alone, for the Radio tab's status
        line, which is asked for every two seconds: nothing is refreshed
        and no program is run."""
        return state.rig_status(self.paths, self.runner.status())

    def set_mode(self, mode: str) -> Result:
        if mode not in MODES:
            return _absent("set_mode")
        with self._alone() as mine:
            if not mine:
                return _failed(BUSY % "set-mode")
            if mode == "standby":
                self._stop()
                return self._remember(mode) or DONE
            checked = state.run(self.paths, [self.paths.home / "lib" / f"{mode}-precheck"],
                                runner.PRECHECK_LIMIT, service=mode)
            if checked.code:
                return _failed(checked.err, CANNOT_START % NAMES[mode])
            # Unlike the card's set-mode, no radio is looked for when none is
            # saved: on a computer another device may be on a serial port, and
            # opening it can key a radio. The service waits for one to be
            # saved; only Detect asks the ports.
            self._stop()
            failed = self._remember(mode)
            if failed:
                return failed
            self.runner.start(mode)
            return DONE

    def _remember(self, mode):
        return _write(self.paths.settings / "mode", mode + "\n")

    # The radio.

    def radio_set(self, model: str, port: str, baud: str, ptt: str, audio: str) -> Result:
        with self._alone() as mine:
            if not mine:
                return _failed(BUSY % "radio")
            self._refresh()
            made = state.radio_config(
                self.paths, "make", "--models", self.paths.home / "share" / "hamlib-models.txt",
                "--saved", self._radio_file, *state.port_options(self.paths),
                "--", model, port, baud, ptt, audio, limit=CHECK_LIMIT)
            why = made.err.strip()
            if why == "hat":            # its sound card, which is not offered
                why = "sound"
            if made.code == 1 and why in ("model", "port", "sound"):
                return Refused(False, "", f"radio: {why}")
            if made.code == 2:
                return Refused(False, "", "radio: value")
            if made.code:
                return _failed(NOT_CHECKED % (made.code, why))
            with self._stopped():
                return _write(self._radio_file, made.out) or DONE

    def radio_detect(self) -> Result:
        with self._alone() as mine:
            if not mine:
                return _failed(BUSY % "radio")
            self._refresh()
            with self._stopped() as service:
                return self._detect(service)

    def _detect(self, stopped):
        """Asks every port and saves the first radio recognised. No launcher
        runs meanwhile, and none is left of the service that was stopped."""
        try:
            with runner.lock(self.paths, PORTS_WAIT) as mine:
                if not mine:
                    return _failed(BUSY % "radio")
                if not self._none_left():
                    return _failed(NOT_STOPPED % f"link705-{stopped or 'tci'}")
            lock = self._lock_for_detector()
        except OSError:
            return _failed(NO_LOCK % self.paths.run)
        if not lock:
            return _failed(BUSY % "radio")
        with lock:
            asked = state.run(
                self.paths,
                [sys.executable, "-I", "-B", "-c", DETECT, self.paths.home / "lib" / "tci",
                 "ask", "--radios", self.paths.home / "share" / "radios",
                 *state.port_options(self.paths)], DETECT_LIMIT, keeps=(lock.fileno(),))
        if asked.code == 3:
            return NothingFound(True, asked.out, asked.err)
        if asked.code:
            return _failed(asked.err, DETECTOR_FAILED % asked.code)
        made = state.radio_config(self.paths, "from-env", "--radios",
                                  self.paths.home / "share" / "radios",
                                  limit=CHECK_LIMIT, given=asked.out)
        if made.code:
            return _failed(made.err, NOT_SAVED % made.code)
        return _write(self._radio_file, made.out) or DONE

    def _none_left(self):
        try:
            return runner.end_leftovers(self.paths, LEFT_LIMIT)
        except OSError as e:
            Log(self.paths).line(f"radio: {e}")
            return False

    def _lock_for_detector(self):
        """RUN/runner.lock, held by whoever has the file open: the detector
        gets it too, so that no launcher starts beside one that outlives the
        station. None when another program took it just now."""
        file = open(self.paths.run / "runner.lock", "a")
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            file.close()
            return None
        except BaseException:
            file.close()
            raise
        return file

    # Varanny's callsign.

    def varanny_save_call(self, call: str) -> Result:
        call = re.sub("[a-z]", lambda m: m.group().upper(), call.strip(" \t"))
        why = _call_refused(call) if call else ""
        if why:
            return Refused(False, "", f"varanny-save: {why}")
        with self._alone() as mine:
            if not mine:
                return _failed(BUSY % "varanny-save")
            path = self.paths.settings / "varanny.env"
            try:
                folders.merge_settings(path, {"VARANNY_CALL": call})
            except OSError:
                return _failed(NOT_WRITTEN % path)
            if self.runner.status().service == "varanny":
                with self._stopped():
                    pass
            return DONE

    # The sound levels of the radio's device.

    def sound_list(self) -> Result:
        return Result(True, json.dumps(sound.listed(self.paths)) + "\n", "")

    def sound_set(self, card: str, lines: list[str]) -> Result:
        with self._alone() as mine:
            if not mine:
                return _failed(BUSY % "sound")
            try:
                sound.change(self.paths, card, lines)
            except sound.Refusal as e:
                return Refused(False, "", str(e))
            except sound.Failure as e:
                return _failed(str(e))
            return DONE

    # What no package has. Each is written out: a new method of Card is
    # missing here until somebody has decided what it does in a package.

    def bridge_password(self, action: str, password: str | None = None) -> Result:
        return _absent("bridge_password")

    def qft8_fetch(self) -> Result:
        return _absent("qft8_fetch")

    def qft8_check(self) -> Result:
        return _absent("qft8_check")

    def update_check(self) -> Result:
        return _absent("update_check")

    def update_start(self) -> Result:
        return _absent("update_start")

    def update_switch(self, want: str) -> Result:
        return _absent("update_switch")

    def update_betas(self, want: str) -> Result:
        return _absent("update_betas")

    def qft8_back(self) -> Result:
        return _absent("qft8_back")

    def qft8_remove(self) -> Result:
        return _absent("qft8_remove")

    def factory_reset(self) -> Result:
        return _absent("factory_reset")

    def power(self, action: str) -> Result:
        return _absent("power")

    def wifi_save(self, name: str, password: str) -> Result:
        return _absent("wifi_save")

    def wifi_forget(self, connection_uuid: str) -> Result:
        return _absent("wifi_forget")

    def wifi_scan(self) -> Result:
        return _absent("wifi_scan")

    def wifi_mode(self, mode: str) -> Result:
        return _absent("wifi_mode")

    def ssh_login(self, action: str) -> Result:
        return _absent("ssh_login")

    def ap_save(self, name: str, password: str) -> Result:
        return _absent("ap_save")

    def radio_save(self, model: str, radio_port: str, baud: int) -> Result:
        return _absent("radio_save")

    def find_ports(self) -> Result:
        return _absent("find_ports")

    def sound_tx_level(self, level: int) -> Result:
        return _absent("sound_tx_level")

    def bridge_name(self, name: str) -> Result:
        return _absent("bridge_name")

    def tailscale(self, action: str) -> Result:
        return _absent("tailscale")

    def tcibridge(self, action: str) -> Result:
        return _absent("tcibridge")

    def gps(self, action: str) -> Result:
        return _absent("gps")

    def gps_port(self, path: str) -> Result:
        return _absent("gps_port")
