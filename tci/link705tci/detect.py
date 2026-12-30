"""Finds the radio the card should serve, by asking the ports.

The candidate ports, in the order of precedence: the USB serial ports in
/dev/serial/by-id (sorted by name), then the Digirig Zero hat's radio A
(/dev/ttySC0, left channel) and radio B (/dev/ttySC1, right channel).

Run by the root helper radio, for the Radio tab's Detect and when TCI or
Varanny is switched on with no radio saved. Every open goes through
serialport.open_port, which clears DTR and RTS at once, and the only bytes
ever written are a radio profile's ID_COMMAND: never a mode, a frequency or
TX.

LINK705_SOUNDS, when set (a computer, never a card), names a file of the sound
devices there are, in place of /proc/asound and /sys: a radio's sound device is
then its one device, and none when it has another number of them.

Command line (stdout: the first radio recognised as KEY=VALUE lines):
  python3 -m link705tci.detect ask --radios DIR [--skip PORT]... [--root R]
  [--serial-dir D]
Exit 0 found, 3 no radio, 1 an error, 2 wrong use.
"""
import argparse
import errno
import os
import re
import stat
import sys
import time
from dataclasses import dataclass

from . import serialport

SERIAL_DIR = "/dev/serial/by-id"
HAT_SOUND = "DigirigZero"
CARD_ID = r"[A-Za-z0-9_-]+"
SOUNDS_LIMIT = 65536
MAX_READ = 256
MAX_DRAIN = 1024
ENV_OK = re.compile(r"^[A-Za-z0-9 ._+/:,=@-]*$")
PORT_OK = re.compile(r"^[A-Za-z0-9._+/:,=@-]+$")       # no space in a port path
UNKNOWN_REPLY = re.compile(r"ID\d{3};")


@dataclass
class Profile:
    id: str
    name: str
    bauds: list
    default_baud: int
    usb_name: str
    id_command: str
    id_replies: list
    hat: bool
    tci_driver: str
    hamlib_model: str
    hamlib_digu: str
    hamlib_digl: str
    sound_card: str


@dataclass
class Candidate:
    port: str
    place: str          # "usb", "radio A", "radio B"
    label: str


@dataclass
class Found:
    port: str
    place: str
    label: str
    profile: str = ""   # "" when none
    how: str = "no answer"
    detail: str = ""
    baud: int = 0
    sound: str = ""
    channel: str = ""


def _ints(text):
    out = []
    for w in text.replace(",", " ").split():
        if w.isdigit():
            out.append(int(w))
    return out


def load_profiles(radios_dir):
    """Profiles with a TCI_DRIVER, sorted by id. KEY=VALUE lines, as card-state.py reads them."""
    profiles = []
    for fn in sorted(os.listdir(radios_dir)):
        if not fn.endswith(".model"):
            continue
        kv = {}
        with open(os.path.join(radios_dir, fn)) as f:
            for line in f.read().splitlines():
                key, sep, value = line.partition("=")
                if sep:
                    kv[key] = value
        if not kv.get("TCI_DRIVER"):
            continue
        mid = fn[:-len(".model")]
        bauds = _ints(kv.get("BAUDS", ""))
        default = _ints(kv.get("DEFAULT_BAUD", ""))
        profiles.append(Profile(
            id=mid, name=kv.get("NAME", mid), bauds=bauds,
            default_baud=default[0] if default else 9600,
            usb_name=kv.get("USB_NAME", ""), id_command=kv.get("ID_COMMAND", ""),
            id_replies=[r for r in kv.get("ID_REPLY", "").split("|") if r],
            hat=kv.get("HAT", "") == "yes", tci_driver=kv["TCI_DRIVER"],
            hamlib_model=kv.get("HAMLIB_MODEL", ""), hamlib_digu=kv.get("HAMLIB_DIGU", ""),
            hamlib_digl=kv.get("HAMLIB_DIGL", ""), sound_card=kv.get("SOUND_CARD", "")))
    return sorted(profiles, key=lambda p: p.id)


def _usb_label(name):
    label = name[4:] if name.startswith("usb-") else name
    return re.sub(r"-if\d+$", "", label)


def _read_plain(path, limit):
    """Up to limit + 1 bytes of the plain file at the whole path, opened folder
    by folder from / with no link followed and never waited for."""
    parts = [p for p in path.split("/") if p]
    if not path.startswith("/") or not parts:
        raise OSError("not a whole path to a file")
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in parts[:-1]:
            nxt = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = nxt
        f = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    finally:
        os.close(fd)
    try:
        if not stat.S_ISREG(os.fstat(f).st_mode):
            raise OSError("not a plain file")
        data = b""
        while len(data) <= limit:
            more = os.read(f, limit + 1 - len(data))
            if not more:
                break
            data += more
        return data
    finally:
        os.close(f)


def listed_sounds():
    """The sound devices of the file LINK705_SOUNDS names, each one's id to
    (device, label); None when it is not set. file_sounds in
    deploy/helpers/radio-config.py reads it the same way: change both."""
    path = os.environ.get("LINK705_SOUNDS")
    if path is None:
        return None
    try:
        data = _read_plain(path, SOUNDS_LIMIT)
    except (OSError, ValueError):
        return {}
    if len(data) > SOUNDS_LIMIT:
        return {}
    out = {}
    for line in data.split(b"\n"):
        try:
            fields = line.decode("utf-8").split("\t")
        except UnicodeDecodeError:
            continue
        if (len(fields) == 3 and re.fullmatch(CARD_ID, fields[0]) and fields[0] not in out
                and all(0 < len(text) <= 255 and text.isprintable() for text in fields[1:])):
            out[fields[0]] = (fields[1], fields[2])
    return out


def candidates(root="", serial_dir=SERIAL_DIR):
    """The ports a radio can be on, in precedence order. The hat's count only with its sound card."""
    cands = []
    try:
        names = sorted(os.listdir(serial_dir))
    except OSError:
        names = []
    for n in names:
        cands.append(Candidate(os.path.join(serial_dir, n), "usb", _usb_label(n)))
    hat_ports = [(f"{root}/dev/ttySC{i}", place)
                 for i, place in ((0, "radio A"), (1, "radio B"))
                 if os.path.exists(f"{root}/dev/ttySC{i}")]
    sounds = listed_sounds()
    if (os.path.exists(f"{root}/proc/asound/{HAT_SOUND}") if sounds is None else HAT_SOUND in sounds):
        for port, place in hat_ports:
            cands.append(Candidate(port, place, f"Digirig Zero · Radio {place[-1]}"))
    return cands


USB_DEV = re.compile(r"^\d+-[\d.]+$")


def _usb_device(path):
    """The nearest ancestor (or the path itself) that is a USB device, e.g. .../1-1.1; else None."""
    while path and path != "/":
        if USB_DEV.match(os.path.basename(path)):
            return path
        path = os.path.dirname(path)
    return None


# GPS receivers known without opening their port, by the same rules as the
# GPS tab: a u-blox by its USB maker's id, and every QMX+ port but its CAT
# port (-if00).
UBLOX_VENDOR = "1546"
QMX_PREFIX = "usb-QRP_Labs_QMX"


def _usb_vendor(port, root=""):
    """The USB maker's id (idVendor) of the device behind this port, or ""."""
    tty = os.path.basename(os.path.realpath(port))
    dev = f"{root}/sys/class/tty/{tty}/device"
    usb = _usb_device(os.path.realpath(dev)) if os.path.exists(dev) else None
    if not usb:
        return ""
    try:
        with open(os.path.join(usb, "idVendor")) as f:
            return f.read(16).strip()
    except OSError:
        return ""


def known_gps(port, root=""):
    """Why this port is a known GPS, or "" when it is not one."""
    base = os.path.basename(port)
    if base.startswith(QMX_PREFIX) and not base.endswith("-if00"):
        return "the QMX+'s second port"
    if _usb_vendor(port, root) == UBLOX_VENDOR:
        return "a u-blox, known by its USB maker"
    return ""


def pair_sound(tty, root=""):
    """The ALSA card id on the same USB device as this tty, else on the same hub, else "".
    With LINK705_SOUNDS: the file's one id, "" when it has another number."""
    sounds = listed_sounds()
    if sounds is not None:
        return next(iter(sounds)) if len(sounds) == 1 else ""
    name = os.path.basename(tty)
    tty_dev = f"{root}/sys/class/tty/{name}/device"
    if not os.path.exists(tty_dev):
        return ""
    usb = _usb_device(os.path.realpath(tty_dev))
    if not usb:
        return ""
    hub = os.path.dirname(usb)
    cards = []
    sound_dir = f"{root}/sys/class/sound"
    try:
        entries = sorted(os.listdir(sound_dir))
    except OSError:
        return ""
    for e in entries:
        if not re.fullmatch(r"card\d+", e):
            continue
        try:
            with open(f"{sound_dir}/{e}/id") as f:
                cid = f.read().strip()
        except OSError:
            continue
        dev = os.path.realpath(f"{sound_dir}/{e}/device")
        cusb = _usb_device(dev) if os.path.exists(dev) else None
        if cid and cusb:
            cards.append((cid, cusb))
    for cid, cusb in cards:
        if cusb == usb:
            return cid
    for cid, cusb in cards:
        if os.path.dirname(cusb) == hub:
            return cid
    return ""


def _drain(port):
    data, total = b"", 0
    while total < MAX_DRAIN:
        chunk = port.read(MAX_READ)
        if not chunk:
            break
        data += chunk
        total += len(chunk)
    return data


def _is_gps(data):
    return b"$GP" in data or b"$GN" in data


def _open_failure(e):
    cause = e.__cause__ if e.__cause__ is not None else e
    if getattr(cause, "errno", None) == errno.EBUSY or getattr(e, "errno", None) == errno.EBUSY \
            or "busy" in str(e).lower():
        return "busy", str(e)
    return "could not open", str(e)


def ask(port, profiles, opener=None, wait=0.5):
    """Ask one port which radio is on it: (profile_id, how, detail, baud).

    Opens once per baud rate; writes only a profile's ID_COMMAND.
    """
    opener = opener or serialport.open_port
    askable = [p for p in profiles if p.id_command]
    bauds = []
    for p in askable:
        for b in p.bauds:
            if b not in bauds:
                bauds.append(b)
    replies = [(p, r) for p in askable for r in p.id_replies]
    for baud in bauds:
        try:
            handle = opener(port, baud)
        except OSError as e:
            how, detail = _open_failure(e)
            return "", how, detail, 0
        try:
            for p in askable:
                if baud not in p.bauds:
                    continue
                drained = _drain(handle)
                if _is_gps(drained):
                    return "", "gps", f"NMEA at {baud}", baud
                cmd = p.id_command.encode()
                handle.write(cmd)
                data = b""
                deadline = time.monotonic() + wait
                while len(data) < MAX_READ and time.monotonic() < deadline:
                    chunk = handle.read(MAX_READ - len(data))
                    if not chunk:
                        continue
                    data += chunk
                    if _is_gps(data):
                        return "", "gps", f"NMEA at {baud}", baud
                    rest = data[len(cmd):] if data.startswith(cmd) else data
                    text = rest.decode("ascii", "replace")
                    for q, r in replies:
                        if r in text:
                            return q.id, "answered", f"{r} at {baud}", baud
                rest = data[len(cmd):] if data.startswith(cmd) else data
                m = UNKNOWN_REPLY.search(rest.decode("ascii", "replace"))
                if m:
                    return "", "unknown radio", f"{m.group(0)} at {baud}", baud
        except OSError as e:
            return "", "could not open", f"error at {baud}: {e}", 0
        finally:
            handle.close()
    return "", "no answer", "", 0


def _port_ok(port):
    return bool(PORT_OK.fullmatch(port))


def detect(profiles, cands, root="", opener=None, skip=frozenset()):
    """One Found per candidate, in order."""
    out = []
    skip_real = {os.path.realpath(s) for s in skip}
    for c in cands:
        f = Found(port=c.port, place=c.place, label=c.label)
        out.append(f)
        if not _port_ok(c.port):
            f.how, f.detail = "name not usable", "the port name has characters the settings cannot hold"
            continue
        if c.port in skip or os.path.realpath(c.port) in skip_real:
            f.how, f.detail = "gps", "the GPS port chosen on the card"
            continue
        gps = "" if c.place != "usb" else known_gps(c.port, root)
        if gps:
            f.how, f.detail = "gps", gps
            continue
        hat = c.place != "usb"
        pid = ""
        if not hat:
            base = os.path.basename(c.port)
            named = next((p for p in profiles if p.usb_name and p.usb_name in base), None)
            if named:
                f.profile, f.how, f.detail, f.baud = named.id, "usb-name", "", named.default_baud
                pid = named.id
        if not pid:
            asked = [p for p in profiles if p.hat] if hat else profiles
            pid, how, detail, baud = ask(c.port, asked, opener)
            f.profile, f.how, f.detail, f.baud = pid, how, detail, baud
            if not pid:
                continue
        if hat:
            f.sound = HAT_SOUND
            f.channel = "left" if c.place == "radio A" else "right"
        else:
            f.sound = pair_sound(os.path.realpath(c.port), root)
            f.channel = "mono"
            if not f.sound:
                f.how, f.detail = "no sound card", "no sound card found next to it"
    return out


def pick(found):
    """The first radio recognised, or None."""
    return next((f for f in found if f.how in ("usb-name", "answered") and f.profile), None)


def env_for(f, p):
    env = {
        "TCI_RADIO": p.id, "CAT_DRIVER": p.tci_driver, "CAT_DEVICE": f.port,
        "CAT_BAUD": str(f.baud or p.default_baud),
        "HAMLIB_MODEL": p.hamlib_model, "HAMLIB_DIGU": p.hamlib_digu,
        "HAMLIB_DIGL": p.hamlib_digl,
        "TCI_AUDIO_DEVICE": f"plughw:CARD={f.sound},DEV=0" if f.sound else "",
        "TCI_AUDIO_CHANNEL": f.channel or "mono", "TCI_DEVICE_NAME": p.name,
    }
    for k, v in env.items():
        if not ENV_OK.fullmatch(v):
            raise ValueError(f"{k} has characters the settings cannot hold: {v!r}")
    return env


# --- command line ------------------------------------------------------------------

def _emit(env):
    if env is None:
        return 3
    for k, v in env.items():
        print(f"{k}={v}")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="link705tci.detect", allow_abbrev=False)
    ap.add_argument("cmd", choices=["ask"])
    ap.add_argument("--radios", required=True)
    ap.add_argument("--root", default="")
    ap.add_argument("--serial-dir", default=SERIAL_DIR)
    ap.add_argument("--skip", action="append", default=[])
    args = ap.parse_args(argv)
    try:
        profiles = load_profiles(args.radios)
        cands = candidates(args.root, args.serial_dir)
        f = pick(detect(profiles, cands, args.root, skip=frozenset(args.skip)))
        return _emit(env_for(f, next(p for p in profiles if p.id == f.profile)) if f else None)
    except (OSError, ValueError, KeyError, TypeError) as e:
        print(f"detect: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
