"""The sound levels of the radio's own device, on Linux.

Only the sound device of the saved radio is read or changed, and only a USB
one. With no radio saved, and on the Mac, there is none and no program is run.
SETTINGS/sound-saved holds the ids of the devices whose levels the owner has
saved, SETTINGS/sound.state those levels. A device that is not among them gets
the default levels before each start of a service.

The rules are the card's: what a control is comes from sound_roles in
card-lib.sh, the default levels from qft8-bridge-levels.sh, the shape of the
list, the refusals and their words from the helper sound.

A control's name comes from the device. It is one argument of amixer, never
part of a command for a shell.
"""
import contextlib
import fcntl
import json
import os
import re
import time
import unicodedata
from pathlib import Path
from typing import NamedTuple

from . import paths as folders
from . import state
from .log import Log

ROOT = "/"                      # before proc/asound and sys/class/sound

# Seconds, each for all programs of one action.
PUT_BACK_LIMIT = 5              # a service waits for it
RESTORE_LIMIT = 3               # what alsactl gets of that: the monitor is next
LIST_LIMIT = 10
SET_LIMIT = 30

MAX_LINES = 200
CARD_ID = re.compile(r"[A-Za-z0-9_]{1,15}")
CARD_LINK = re.compile(r"card(0|[1-9][0-9]{0,2})")
LISTED = re.compile(r"Simple mixer control '(.*)',([0-9]+)")
CHANNEL = re.compile(r"  [A-Za-z0-9 ]+: (Playback|Capture)( .*)?")
NAME = re.compile(r"[ -~]{1,44}")
INDEX = re.compile(r"0|[1-9][0-9]{0,3}")
PERCENT = re.compile(r"0|[1-9][0-9]?|100")
CHANGE = re.compile(r"([^\t]+)\t([0-9]+)\t"
                    r"(playback|capture|playback-switch|capture-switch)\t([^\t]+)")
# What a change of a switch is for amixer.
SWITCHED = {"playback-switch": {"on": "unmute", "off": "mute"},
            "capture-switch": {"on": "cap", "off": "nocap"}}
SAID = {"100%": "set to 100 %", "0%": "set to 0 %", "unmute": "switched on",
        "mute": "switched off", "cap": "switched on", "nocap": "switched off"}

# alsactl makes sound.state itself: nobody else may read it, from the start.
CLOSED = 'umask 077 && exec "$@"'

BUSY = "sound: another action is in progress; try again in a moment"
NO_LOCK = "sound: cannot use the lock in %s"
NOT_OURS = "%s is not a USB sound device that is plugged in, nor the Digirig Zero hat"
NOT_LISTED = "sound: amixer could not list the controls of %s"
NOT_KEPT = "sound: the levels are set, but could not be kept for the next start"
NOT_MARKED = ("sound: the levels are kept, but %s could not be marked as saved: "
              "the card's defaults may still be put over them")


class Refusal(Exception):
    """What was given is refused; nothing was changed."""

    def __init__(self, why):
        super().__init__(f"sound: {why}")


class Failure(Exception):
    """Something could not be done."""


class Device(NamedTuple):
    id: str
    number: str                 # of its /proc/asound/card<N>


class Control(NamedTuple):
    name: str
    index: str
    spec: str                   # the control as amixer is given it
    words: frozenset            # of its Capabilities line
    levels: dict                # by "playback" and "capture", each channel's
    switches: dict              # the same
    role: str = "none"


# --- the device ---------------------------------------------------------------

def _device(paths, root):
    """The saved radio's sound device, or None."""
    if paths.kind == "mac":
        return None
    try:
        name = json.loads((paths.settings / "radio.json").read_text())["audio_device"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if not isinstance(name, str) or not CARD_ID.fullmatch(name) or name == state.HAT_SOUND:
        return None
    asound = Path(root) / "proc" / "asound"
    try:
        card = CARD_LINK.fullmatch(os.path.basename(os.readlink(asound / name)))
    except OSError:
        return None
    # A card that is no USB device has no usbid.
    return Device(name, card[1]) if card and (asound / card[0] / "usbid").exists() else None


class _Programs:
    """amixer for the device, and alsactl: all of it within `limit` seconds."""

    def __init__(self, paths, device, limit):
        self.paths, self.device = paths, device
        self.until = time.monotonic() + limit

    def _run(self, argv, limit):
        left = min(limit, self.until - time.monotonic())
        return state.run(self.paths, argv, left) if left > 0 else state.Done(1, "", "")

    def amixer(self, *args):
        return self._run(["amixer", "-c", self.device.number, *args], SET_LIMIT)

    def alsactl(self, verb, limit=SET_LIMIT):
        return self._run(["/bin/sh", "-c", CLOSED, "sh", "alsactl", "-f", self.paths.settings / "sound.state",
                          verb, self.device.id], limit)

    def store(self):
        """alsactl's store. A file that is there may keep its mode, so that is
        made 600 first; when it cannot be, nothing is stored."""
        try:
            os.chmod(self.paths.settings / "sound.state", 0o600)
        except FileNotFoundError:
            pass
        except OSError:
            return state.Done(1, "", "")
        return self.alsactl("store")


@contextlib.contextmanager
def lock(paths, until):
    """RUN/sound.lock: True inside when it is held, False when it was not free
    until then. Held while levels are set and marked as saved, so that a start
    does not put the defaults between the two. Failure when there can be none."""
    try:
        file = open(paths.run / "sound.lock", "a")
    except OSError:
        raise Failure(NO_LOCK % paths.run) from None
    with file:
        while True:
            try:
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= until:
                    yield False
                    return
            time.sleep(0.05)
        yield True


# --- its controls -------------------------------------------------------------

def _spec(name, index):
    """The control in amixer's quoting, which knows no escapes: None for a
    name with both quotes."""
    quote = '"' if "'" in name else "'"
    return None if quote in name else f"{quote}{name}{quote},{index}"


def roles(controls, full):
    """What each control is, from (its Capabilities, its name): output, input,
    monitor, both, unsure, agc or none, as sound_roles in card-lib.sh has it,
    where the words are explained. full: every control of the device was read.
    """
    found = []
    for caps, name in controls:
        words = set(caps.split(" "))
        playback, capture = words & {"pvolume", "pswitch"}, words & {"cvolume", "cswitch"}
        if name.lower() in ("auto gain control", "agc"):
            found.append("agc")
        elif not words & {"pvolume", "cvolume"}:
            found.append("none")
        elif playback and capture:
            found.append("pair")
        else:
            found.append("output" if playback else "input")
    pair = "unsure" if not full else "monitor" if "output" in found else "both"
    return [pair if role == "pair" else role for role in found]


def _read(shown):
    """(Capabilities, levels, switches) of what amixer's sget printed. The
    heading, which holds the name, is not read."""
    caps = ""
    levels, switches = {"playback": [], "capture": []}, {"playback": [], "capture": []}
    for line in shown.split("\n"):
        if line.startswith("  Capabilities:"):
            caps = line.partition(":")[2].strip(" ")
        elif CHANNEL.fullmatch(line) and not line.startswith("  Limits:"):
            # "  Mono: Playback 0 [0%] [0.00dB] [off] Capture 16 [100%] [on]"
            playback, _, capture = line.partition(": ")[2].partition("Capture")
            for side, part in (("playback", playback), ("capture", capture)):
                level = re.search(r"\[([0-9]{1,3})%\]", part)
                switch = re.search(r"\[(on|off)\]", part)
                if level:
                    levels[side].append(int(level[1]))
                if switch:
                    switches[side].append(switch[1] == "on")
    return caps, levels, switches


def _controls(programs):
    """The device's controls that can be read, and whether that is all of
    them. (None, False) when amixer cannot list them."""
    listed = programs.amixer("scontrols")
    if listed.code:
        return None, False
    found, caps_of, seen, full = [], [], set(), True
    for line in filter(None, listed.out.split("\n")):
        match = LISTED.fullmatch(line)
        spec = _spec(*match.groups()) if match else None
        # Listed twice: only a name made to look like two lines could do that.
        if spec is None or spec in seen:
            full = False
            continue
        seen.add(spec)
        shown = programs.amixer("sget", spec)
        caps, levels, switches = _read(shown.out)
        if shown.code or not caps:
            full = False
            continue
        caps_of.append((caps, match[1]))
        found.append(Control(*match.groups(), spec, frozenset(caps.split(" ")), levels, switches))
    return [c._replace(role=role) for c, role in zip(found, roles(caps_of, full))], full


def _on_page(control):
    return bool(NAME.fullmatch(control.name) and INDEX.fullmatch(control.index))


# --- before a start of a service ----------------------------------------------

def _wanted(control, saved):
    """The changes that bring the control to its default level: (direction,
    value) each. Of a device the owner saved, only the monitor is kept off."""
    out = []

    def level(side, value):
        now = control.levels[side]
        if f"{side[0]}volume" in control.words and not (now and set(now) == {value}):
            out.append((side, f"{value}%"))

    def switch(side, on):
        now = control.switches[side]
        # A switch of a group (one source at a time) is not a plain on and off.
        if (f"{side[0]}switch" in control.words and not (now and set(now) == {on})
                and not (side == "capture" and "cswitch-exclusive" in control.words)):
            out.append((side, SWITCHED[f"{side}-switch"]["on" if on else "off"]))

    if control.role == "monitor":
        level("playback", 0)
        switch("playback", False)
    if saved:
        return out
    if control.role == "agc":
        switch("playback", False)
        switch("capture", False)
    if control.role in ("output", "both"):
        level("playback", 100)
        switch("playback", True)
    if control.role in ("input", "monitor", "both", "unsure"):
        level("capture", 100)
        switch("capture", True)
    return out


def _saved(paths):
    """The text of sound-saved, "" when there is none."""
    try:
        return (paths.settings / "sound-saved").read_text("utf-8", "surrogateescape")
    except FileNotFoundError:
        return ""


def put_back(paths, root=None):
    """The levels the owner saved, or the defaults until he does, before a
    service starts. What amixer or alsactl cannot do is logged."""
    device = _device(paths, root or ROOT)
    if device is None:
        return
    log, programs = Log(paths), _Programs(paths, device, PUT_BACK_LIMIT)
    with lock(paths, programs.until) as mine:
        if not mine:
            log.line(f"sound: the levels are being saved: those of {device.id} were not looked at")
            return
        try:
            saved = device.id in _saved(paths).split("\n")
        except OSError:
            # It may be the one whose levels the owner saved.
            log.line(f"sound: {paths.settings}/sound-saved cannot be read: "
                     "no sound levels were changed")
            return
        if saved:
            restored = programs.alsactl("restore", RESTORE_LIMIT)
            if restored.code:
                _say(log, restored, f"the saved levels of {device.id} could not be put back")
        controls, full = _controls(programs)
        if controls is None:
            log.line(NOT_LISTED % device.id)
            return
        if not full:
            log.line(f"sound: a control of {device.id} could not be read; one with both sides "
                     "keeps its playback side as it is")
        for control in controls:
            called = control.name + ("" if control.index == "0" else f",{control.index}")
            for side, value in _wanted(control, saved):
                done = programs.amixer("-q", "sset", control.spec, side, value)
                if done.code:
                    _say(log, done, f"{device.id}, control {called}: {side} could not be "
                         + SAID[value])
                else:
                    log.line(f"sound: {device.id}, control {called}: {side} {SAID[value]}")


def _say(log, done, what):
    said = done.err.strip()
    log.line(f"sound: {what}" + (f": {said}" if said else ""))


# --- the Sound page -----------------------------------------------------------

def _line(path, limit=-1):
    """The first line of a file, "" when it cannot be read."""
    try:
        with open(path, "rb") as file:
            return file.read(limit).split(b"\n")[0].decode("utf-8", "replace")
    except OSError:
        return ""


def _described(device, root):
    """The device's name, USB id and USB port, each "" when not known."""
    usbid = _line(Path(root) / "proc" / "asound" / f"card{device.number}" / "usbid")
    # Its USB interface (1-1.2:1.0); the device above that has the name.
    interface = os.path.realpath(Path(root) / "sys/class/sound" / f"card{device.number}" / "device")
    port = os.path.basename(interface).partition(":")[0]
    product = _line(os.path.join(os.path.dirname(interface), "product"), 512)
    name = "".join(c for c in product if unicodedata.category(c) != "Cc").strip()[:64]
    return (name or device.id,
            usbid if re.fullmatch(r"[0-9a-f]{4}:[0-9a-f]{4}", usbid) else "",
            port if re.fullmatch(r"[0-9]+-[0-9]+(\.[0-9]+)*", port) else "")


def _shown(control):
    def first(kind, readings, side):
        now = readings[side]
        return now[0] if f"{side[0]}{kind}" in control.words and now else None

    def level(side):
        value = first("volume", control.levels, side)
        return value if value is None or value <= 100 else None

    return {"name": control.name, "index": int(control.index),
            "playback": level("playback"), "capture": level("capture"),
            "playback_switch": first("switch", control.switches, "playback"),
            "capture_switch": first("switch", control.switches, "capture"),
            "monitor": control.role == "monitor"}


def listed(paths, root=None):
    """The device with its controls, in a list, as the helper's list has them;
    an empty list when there is none."""
    root = root or ROOT
    device = _device(paths, root)
    if device is None:
        return []
    name, usbid, port = _described(device, root)
    controls, _ = _controls(_Programs(paths, device, LIST_LIMIT))
    return [{"card": device.id, "name": name, "usbid": usbid, "port": port,
             "controls": [_shown(c) for c in controls or () if _on_page(c)]}]


ESCAPES = {"\a": r"\a", "\b": r"\b", "\t": r"\t", "\n": r"\n", "\v": r"\v", "\f": r"\f",
           "\r": r"\r", "\x1b": r"\E", "\\": r"\\", "'": r"\'"}


def _quoted(text):
    """The text as bash's printf %q writes it, which the helper's refusals use."""
    if re.fullmatch(r"[ -~]*", text):
        return re.sub(r"[ !\"$&'()*,;<>?\[\\\]^`{|}]|^[#~]|(?<=[:=])~", r"\\\g<0>", text) or "''"
    return "$'%s'" % "".join(
        ESCAPES.get(c) or (c if " " <= c <= "~" else "".join(
            f"\\{b:03o}" for b in c.encode("utf-8", "surrogateescape"))) for c in text)


def _percent(value):
    if not PERCENT.fullmatch(value):
        raise Refusal(f"a level is a whole number from 0 to 100, not {_quoted(value)}")
    return f"{value}%"


def _change(device, controls, line):
    """A line of the page as (what it is called, amixer's arguments)."""
    match = CHANGE.fullmatch(line)
    if not match:
        raise Refusal(f"not a change: {_quoted(line)}")
    name, index, what, value = match.groups()
    control = next((c for c in controls if (c.name, c.index) == (name, index)), None)
    if control is None:
        raise Refusal(f"{device.id} has no control {_quoted(name)},{index}")
    side, _, switch = what.partition("-")
    if switch:
        value = SWITCHED[what].get(value)
        if value is None:
            raise Refusal("a switch is on or off")
    else:
        value = _percent(value)
    if side[0] + (switch or "volume") not in control.words:
        raise Refusal(f"{name},{index} has no {what}")
    return f"{name},{index} {what}", (control.spec, side, value)


def change(paths, card, lines, root=None):
    """Sets the levels of the page's lines (control, index, what and value,
    with tabs between), keeps them and marks the device as saved. Every line
    is checked before one is set. Raises Refusal, or Failure."""
    if not CARD_ID.fullmatch(card):
        raise Refusal(f"not a sound card's id: {card}")
    device = _device(paths, root or ROOT)
    if device is None or device.id != card:
        raise Refusal(NOT_OURS % card)
    if len(lines) > MAX_LINES:
        raise Refusal(f"more than {MAX_LINES} changes")
    if not lines:
        raise Refusal("no change was given")
    programs = _Programs(paths, device, SET_LIMIT)
    with lock(paths, programs.until) as mine:
        if not mine:
            raise Failure(BUSY)
        controls, _ = _controls(programs)
        if controls is None:
            raise Failure(NOT_LISTED % card)
        controls = [c for c in controls if _on_page(c)]
        _set(programs, [_change(device, controls, line) for line in lines])


def _set(programs, changes):
    paths, card = programs.paths, programs.device.id
    said, failed = [], []
    for called, args in changes:
        done = programs.amixer("-q", "sset", *args)
        if done.code:
            said.append(done.err)
            failed.append(called)
    if failed:
        said.append("sound: could not set: " + "; ".join(failed))
    kept = programs.store()
    if kept.code:
        said += [kept.err, NOT_KEPT]
    else:
        try:
            text = _saved(paths)
            if card not in text.split("\n"):
                text += "\n" if text and not text.endswith("\n") else ""
                folders.write_whole(paths.settings / "sound-saved", f"{text}{card}\n")
        except OSError:
            said.append(NOT_MARKED % card)
    if said:
        raise Failure("\n".join(s.strip() for s in said if s.strip()))
