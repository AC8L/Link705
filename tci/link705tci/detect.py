"""Finds the radio the TCI server should serve.

The candidate ports, in the order of precedence: the USB serial ports in
/dev/serial/by-id (sorted by name), then the Digirig Zero hat's radio A
(/dev/ttySC0, left channel) and radio B (/dev/ttySC1, right channel).

Ports are opened only by `ask` (run by the root helper tci-detect when TCI is
switched on or Detect again is pressed). `keep` and `choose` open nothing.
Every open goes through serialport.open_port, which clears DTR and RTS at
once, and the only bytes ever written are a radio profile's ID_COMMAND: never
a mode, a frequency or TX.

Command line (stdout: the picked radio as KEY=VALUE lines):
  python3 -m link705tci.detect ask --radios DIR --pin P --found FILE [--skip PORT]...
  python3 -m link705tci.detect keep --radios DIR --saved ENVFILE
  python3 -m link705tci.detect choose --radios DIR --found FILE --pin P|auto
  (each also takes --root R and --serial-dir D). Exit 0 picked, 3 no radio,
  1 an error.
"""
import argparse
import dataclasses
import errno
import json
import os
import re
import sys
import time
from dataclasses import dataclass

from . import serialport

SERIAL_DIR = "/dev/serial/by-id"
HAT_SOUND = "DigirigZero"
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


def candidates(root="", serial_dir=SERIAL_DIR):
    """(candidates in precedence order, notes)."""
    cands, notes = [], []
    try:
        names = sorted(os.listdir(serial_dir))
    except OSError:
        names = []
    for n in names:
        cands.append(Candidate(os.path.join(serial_dir, n), "usb", _usb_label(n)))
    hat_ports = [(f"{root}/dev/ttySC{i}", place)
                 for i, place in ((0, "radio A"), (1, "radio B"))
                 if os.path.exists(f"{root}/dev/ttySC{i}")]
    if hat_ports:
        if os.path.exists(f"{root}/proc/asound/{HAT_SOUND}"):
            for port, place in hat_ports:
                cands.append(Candidate(port, place, f"Digirig Zero · Radio {place[-1]}"))
        else:
            notes.append("Digirig Zero sound card missing")
    return cands, notes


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
    """The ALSA card id on the same USB device as this tty, else on the same hub, else ""."""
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


def detect(profiles, cands, may_open, root="", opener=None,
           skip=frozenset()):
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
            if not may_open:
                f.detail = "not asked"
                continue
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


def pick(found, pin):
    """The first confirmed radio (Automatic: pin ""), or the pinned one; else None."""
    ok = [f for f in found if f.how in ("usb-name", "answered") and f.profile]
    if not pin:
        return ok[0] if ok else None
    prof, sep, port = pin.partition("@")
    if not sep:
        return None
    return next((f for f in ok if f.profile == prof and f.port == port), None)


def env_for(f, p, pin):
    env = {
        "TCI_RADIO": p.id, "CAT_DRIVER": p.tci_driver, "CAT_DEVICE": f.port,
        "CAT_BAUD": str(f.baud or p.default_baud),
        "HAMLIB_MODEL": p.hamlib_model, "HAMLIB_DIGU": p.hamlib_digu,
        "HAMLIB_DIGL": p.hamlib_digl,
        "TCI_AUDIO_DEVICE": f"plughw:CARD={f.sound},DEV=0" if f.sound else "",
        "TCI_AUDIO_CHANNEL": f.channel or "mono", "TCI_DEVICE_NAME": p.name,
        "TCI_PIN": pin, "TCI_FOUND_HOW": f.how,
    }
    for k, v in env.items():
        if not ENV_OK.fullmatch(v):
            raise ValueError(f"{k} has characters the settings cannot hold: {v!r}")
    return env


def keep(saved, profiles, root="", serial_dir=SERIAL_DIR):
    """The radio to serve without opening anything, or None."""
    dev = saved.get("CAT_DEVICE", "")
    if saved.get("TCI_RADIO") and dev and os.path.exists(dev):
        out = dict(saved)
        out["TCI_FOUND_HOW"] = "kept"
        return out
    pin = saved.get("TCI_PIN", "")
    pin_prof, _, pin_port = pin.partition("@")
    by_id = {p.id: p for p in profiles}
    if pin and not (pin_prof in by_id and by_id[pin_prof].usb_name):
        return None
    cands, _ = candidates(root, serial_dir)
    usb = [c for c in cands if c.place == "usb"]
    for f in detect(profiles, usb, False, root):
        if f.how != "usb-name":
            continue
        if pin and not (f.profile == pin_prof and f.port == pin_port):
            continue
        return env_for(f, by_id[f.profile], pin)
    return None


# --- command line ------------------------------------------------------------------

def _read_env(path):
    env = {}
    try:
        with open(path) as f:
            for line in f.read().splitlines():
                if line.startswith("#"):
                    continue
                key, sep, value = line.partition("=")
                if sep:
                    env[key] = value
    except FileNotFoundError:
        pass
    return env


def _emit(env):
    if env is None:
        return 3
    for k, v in env.items():
        print(f"{k}={v}")
    return 0


def _pin(value):
    return "" if value in ("", "auto") else value


def _write_json(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, path)


def main(argv=None):
    ap = argparse.ArgumentParser(prog="link705tci.detect")
    ap.add_argument("cmd", choices=["ask", "keep", "choose"])
    ap.add_argument("--radios", required=True)
    ap.add_argument("--root", default="")
    ap.add_argument("--serial-dir", default=SERIAL_DIR)
    ap.add_argument("--pin", default="")
    ap.add_argument("--found")
    ap.add_argument("--saved")
    ap.add_argument("--skip", action="append", default=[])
    args = ap.parse_args(argv)
    try:
        profiles = load_profiles(args.radios)
        by_id = {p.id: p for p in profiles}
        pin = _pin(args.pin)
        if args.cmd == "ask":
            if not args.found:
                raise ValueError("ask needs --found FILE")
            cands, notes = candidates(args.root, args.serial_dir)
            found = detect(profiles, cands, True, args.root,
                           skip=frozenset(args.skip))
            _write_json(args.found, {"at": int(time.time()),
                                     "found": [dataclasses.asdict(f) for f in found],
                                     "notes": notes})
            f = pick(found, pin)
            return _emit(env_for(f, by_id[f.profile], pin) if f else None)
        if args.cmd == "keep":
            if not args.saved:
                raise ValueError("keep needs --saved ENVFILE")
            return _emit(keep(_read_env(args.saved), profiles, args.root, args.serial_dir))
        if not args.found:
            raise ValueError("choose needs --found FILE")
        with open(args.found) as fh:
            data = json.load(fh)
        found = [Found(**d) for d in data["found"]]
        f = pick(found, pin)
        return _emit(env_for(f, by_id[f.profile], pin) if f else None)
    except (OSError, ValueError, KeyError, TypeError) as e:
        print(f"detect: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
