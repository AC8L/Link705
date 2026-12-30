"""The card's helpers, as the web program runs them.

The web program changes nothing itself. Everything that needs root is done by
a helper in /usr/local/lib/link705, run through sudo, never through a shell.
A password goes to the helper's standard input, never into its arguments or
its environment; so do the Sound page's changes, one a line, and the
bridge's name.

A helper that does not finish in time is not stopped: one stopped half way
would leave its work half done, and the helpers hold their own locks. It is
left to finish, and reaped in the background so that no zombie is left.
"""
import json
import subprocess
import threading
from typing import NamedTuple

HELPER_DIR = "/usr/local/lib/link705"

# The verbs of the tailscale helper the pages may run (the sudoers file lists
# the same five). "reset" and "save" are not among them: no page runs them.
TAILSCALE_VERBS = ("on", "off", "connect", "check", "start-install")
# The verbs of the gps helper the pages may run (the sudoers file lists each);
# "port" is a method of its own, and the helper checks the path itself.
GPS_VERBS = ("on", "off", "timeserver-on", "timeserver-off")


# The verbs of the tcibridge helper the pages may run (the sudoers file lists
# the same four). "run-install" is its unit's, "save" its path unit's and
# "reset" the factory reset's: no page runs them.
TCIBRIDGE_VERBS = ("start-install", "remove", "use-link705", "use-tcibridge")


class Result(NamedTuple):
    ok: bool
    out: str
    err: str


class Refused(Result):
    """A helper's exit 2: it refused what it was given and did nothing. Its
    message (err) is one line for the page to show."""
    __slots__ = ()


class NothingFound(Result):
    """A helper's exit 3 where that is no failure: "radio detect" recognised
    no radio, and nothing was changed."""
    __slots__ = ()


TIMED_OUT = Result(False, "", "timed out")


class CardError(Exception):
    """The card's state could not be read."""


def _decode(data):
    return (data or b"").decode("utf-8", "replace")


def _reap(proc):
    """Wait for a helper that was left running, reading what it still writes."""
    try:
        proc.communicate()
    except Exception:
        pass


class Card:
    TIMEOUT = 60            # seconds, for most helpers
    PASSWORD_TIMEOUT = 240  # bridge-password stops the bridge; only "new" runs qFT8 once;
                            # qft8-fetch back stops the bridge and runs qFT8 once
    RESET_TIMEOUT = 420     # factory-reset: its steps up to the Wi-Fi step (standby, a stray
                            # qFT8 ended, Tailscale signed out) within 240 seconds, then up to
                            # two fstrim calls of at most 60 seconds each, and room to spare
    STATE_TIMEOUT = 15
    # What stops the TCI server, Varanny or Hamlib Streaming and starts it again: 30 seconds at most
    # (the units' TimeoutStopSec) for the program to end and 30 for the radio's
    # return to receive, and as long again for the rest: every port asked in turn
    # (radio detect) or the settings written, and the start.
    DETECT_TIMEOUT = 120

    def __init__(self, helper_dir=HELPER_DIR, sudo=("sudo", "-n")):
        self.helper_dir = helper_dir
        self.sudo = tuple(sudo)

    def _run(self, name, *args, password=None, lines=None, timeout=None, ok_codes=(0,)):
        """Run one helper. Result(False, "", "timed out") if it does not end in time.
        password: one line on standard input. lines: lines on standard input,
        each refused if it holds a line break of its own. ok_codes: the exit
        codes that count as done (radio detect's 3, "no radio recognised", is
        NothingFound). An exit 2 that is not among them is Refused: the helper
        refused its input."""
        if password is not None and ("\n" in password or "\r" in password):
            return Result(False, "", "a password must be on one line")
        if lines is not None and any("\n" in v or "\r" in v for v in lines):
            return Result(False, "", "a change must be on one line; nothing was done")
        if any("\0" in a for a in (*args, password or "", *(lines or ()))):
            return Result(False, "", "a value holds a NUL byte; nothing was done")
        if password is not None:
            data = (password + "\n").encode("utf-8")
        elif lines is not None:
            data = "".join(v + "\n" for v in lines).encode("utf-8")
        else:
            data = None
        argv = [*self.sudo, f"{self.helper_dir}/{name}", *args]
        try:
            proc = subprocess.Popen(
                argv,
                stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except (OSError, ValueError) as e:
            return Result(False, "", f"{name}: cannot be run: {getattr(e, 'strerror', None) or e}")
        try:
            out, err = proc.communicate(input=data, timeout=timeout or self.TIMEOUT)
        except subprocess.TimeoutExpired:
            threading.Thread(target=_reap, args=(proc,), daemon=True).start()
            return TIMED_OUT
        if proc.returncode == 2 and 2 not in ok_codes:
            return Refused(False, _decode(out), _decode(err))
        if proc.returncode == 3 and 3 in ok_codes:
            return NothingFound(True, _decode(out), _decode(err))
        return Result(proc.returncode in ok_codes, _decode(out), _decode(err))

    def state(self, clear_failed: bool = False) -> dict:
        args = ["--clear-failed"] if clear_failed else []
        r = self._run("card-state", *args, timeout=self.STATE_TIMEOUT)
        if r is TIMED_OUT:
            raise CardError("card-state gave no answer in %s seconds" % self.STATE_TIMEOUT)
        if not r.ok:
            raise CardError(r.err.strip() or "card-state failed")
        try:
            data = json.loads(r.out)
        except ValueError:
            raise CardError("card-state did not print JSON") from None
        if not isinstance(data, dict):
            raise CardError("card-state did not print a JSON object")
        return data

    def rig_status(self) -> dict:
        """card-state's part rig_status alone, for the Radio tab's status
        line; {} when it cannot be had (the line then says no radio)."""
        r = self._run("card-state", "--rig-status", timeout=self.STATE_TIMEOUT)
        try:
            part = json.loads(r.out).get("rig_status") if r.ok else None
        except (ValueError, AttributeError):
            part = None
        return part if isinstance(part, dict) else {}

    def set_mode(self, mode: str) -> Result:
        # set-mode tci, varanny and hamlib stop what is running and, with no
        # radio saved, look for one themselves.
        return self._run("set-mode", mode,
                         timeout=self.DETECT_TIMEOUT if mode in ("tci", "varanny", "hamlib") else None)

    def bridge_password(self, action: str, password: str | None = None) -> Result:
        return self._run("bridge-password", action, password=password,
                         timeout=self.PASSWORD_TIMEOUT)

    def qft8_fetch(self) -> Result:
        return self._run("qft8-fetch", "start")

    def qft8_check(self) -> Result:
        return self._run("qft8-fetch", "check")

    def update_check(self) -> Result:
        return self._run("update", "check")

    def update_start(self) -> Result:
        """Starts the update (its unit) and returns at once; the Update tab
        shows it while it runs."""
        return self._run("update", "start")

    def update_switch(self, want: str) -> Result:
        """The Main page's Updates switch: "on" or "off"; anything else is
        refused here, before a helper is run."""
        if want not in ("on", "off"):
            return Result(False, "", "update: that is not something the pages may ask for")
        return self._run("update", want)

    def update_betas(self, want: str) -> Result:
        """The Update tab's Betas switch: "on" or "off"; anything else is
        refused here, before a helper is run."""
        if want not in ("on", "off"):
            return Result(False, "", "update: that is not something the pages may ask for")
        return self._run("update", "betas-" + want)

    def qft8_back(self) -> Result:
        return self._run("qft8-fetch", "back", timeout=self.PASSWORD_TIMEOUT)

    def qft8_remove(self) -> Result:
        """Starts the removal (its unit) and returns at once; the qFT8 page
        shows it while it runs."""
        return self._run("qft8-fetch", "start-remove")

    def factory_reset(self) -> Result:
        """The helper is given the word RESET itself: the page checks what was
        typed, and nothing of it is passed on."""
        return self._run("factory-reset", "RESET", timeout=self.RESET_TIMEOUT)

    def power(self, action: str) -> Result:
        return self._run("power", action)

    def wifi_save(self, name: str, password: str) -> Result:
        return self._run("wifi", "save", name, password=password)

    def wifi_forget(self, connection_uuid: str) -> Result:
        return self._run("wifi", "forget", connection_uuid)

    def wifi_scan(self) -> Result:
        return self._run("wifi", "scan")

    def wifi_mode(self, mode: str) -> Result:
        return self._run("wifi", "mode", mode)

    def ssh_login(self, action: str) -> Result:
        return self._run("ssh-login", action)

    def ap_save(self, name: str, password: str) -> Result:
        return self._run("wifi", "ap-save", name, password=password)

    def radio_save(self, model: str, radio_port: str, baud: int) -> Result:
        return self._run("radio-save", model, radio_port, str(baud))

    def radio_set(self, model: str, port: str, baud: str, ptt: str, audio: str) -> Result:
        """The Radio tab's five values. The helper checks each against the
        tab's own lists and exits 2 (Refused) with "radio: " and a word."""
        return self._run("radio", "save", model, port, baud, ptt, audio, timeout=self.DETECT_TIMEOUT)

    def radio_detect(self) -> Result:
        """Asks every port and saves the first radio recognised; NothingFound
        when none was, which is not a failure."""
        return self._run("radio", "detect", timeout=self.DETECT_TIMEOUT, ok_codes=(0, 3))

    def varanny_save_call(self, call: str) -> Result:
        """Varanny's callsign, one argument ("" clears it). The page checks it
        first; the helper checks it again, stores it in capitals and exits 2
        (Refused) for what is not a callsign."""
        return self._run("varanny-save", "call", call)

    def find_ports(self) -> Result:
        return self._run("find-ports")

    def sound_list(self) -> Result:
        return self._run("sound", "list")

    def sound_set(self, card: str, lines: list[str]) -> Result:
        """card: an ALSA id, as an argument; lines: the changes, one a line on
        standard input (control, index, what, value, separated by tabs)."""
        return self._run("sound", "set", card, lines=list(lines))

    def sound_tx_level(self, level: int) -> Result:
        return self._run("sound", "tx-level", str(level))

    def bridge_name(self, name: str) -> Result:
        """The bridge's name, one line on standard input (an empty line: the
        card's own name); only "set" is an argument."""
        return self._run("bridge-name", "set", lines=[name])

    def tailscale(self, action: str) -> Result:
        """One of TAILSCALE_VERBS; start-install returns at once (the work
        runs as a unit and the Tailscale page shows it).
        Anything else is refused here, before a helper is run."""
        if action not in TAILSCALE_VERBS:
            return Result(False, "", "tailscale: that is not something the pages may ask for")
        return self._run("tailscale", action)

    def tcibridge(self, action: str) -> Result:
        """One of TCIBRIDGE_VERBS; start-install returns at once (the work
        runs as a unit and the TCI tab shows it); the others stop the TCI
        server and start it again, as set-mode tci does. Anything else is
        refused here, before a helper is run."""
        if action not in TCIBRIDGE_VERBS:
            return Result(False, "", "tcibridge: that is not something the pages may ask for")
        return self._run("tcibridge", action, timeout=self.DETECT_TIMEOUT)

    def gps(self, action: str) -> Result:
        """One of GPS_VERBS; anything else is refused here, before a helper
        is run."""
        if action not in GPS_VERBS:
            return Result(False, "", "gps: that is not something the pages may ask for")
        return self._run("gps", action)

    def gps_port(self, path: str) -> Result:
        """The GPS port the owner chose (a by-id path, or "none"), one
        argument; the helper decides whether it is a GPS port."""
        return self._run("gps", "port", path)
