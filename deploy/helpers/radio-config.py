#!/usr/bin/python3 -I
"""radio-config: the card's saved radio, its rules and its conversions.

The radio the card serves is kept in /etc/link705/radio.json, set on the Radio
tab or on TCIBridge's own page. TCIBridge keeps its settings in config.json in
a folder of the user it runs as (/run/link705-tci/tcibridge). Both are read
here as untrusted input. Nothing here opens a port or writes a file: every
answer goes to standard output.

  check FILE [--tcibridge]
                     FILE as the card keeps it: the known keys, sorted as
                     below, indented by two spaces. With --tcibridge
                     TCIBridge's file, which may have rigctld_port too.
  get FILE KEY       The value of one key of either file, on one line. Exit 1
                     too when the file has no such key.
  device FILE        The device its serial_port means: in a folder "ports"
                     (tcibridge-ports) Digirig_Zero-Radio_A is /dev/ttySC0,
                     Digirig_Zero-Radio_B /dev/ttySC1 and any other name
                     /dev/serial/by-id/<name> (the places tcibridge-ports
                     links them to: TCIBRIDGE_HAT_A, TCIBRIDGE_HAT_B and
                     TCIBRIDGE_BY_ID name others); anything else is itself.
                     An empty line when no port is set.
  env FILE --radios DIR [--root R]
                     The saved radio as the KEY=VALUE lines the launchers
                     export: TCI_RADIO (the profile in DIR, <id>.model, with
                     this HAMLIB_MODEL; else empty), CAT_DRIVER (lab599 for
                     model 2060, else hamlib), CAT_DEVICE, CAT_BAUD,
                     HAMLIB_MODEL, HAMLIB_DIGU and HAMLIB_DIGL (the
                     profile's), TCI_AUDIO_DEVICE, TCI_AUDIO_CHANNEL,
                     TCI_DEVICE_NAME, CAT_PTT (always RIG for a Lab599
                     radio). Exit 3, with the reason alone on standard error,
                     when no radio is saved or it cannot be served. A port
                     that is not there is no such reason: the launcher waits
                     for it.
  choices FILE [--skip PORT]... [--root R] [--serial-dir D] [--ports-dir P]
                     What the Radio tab shows, as JSON: saved (the radio, or
                     {}), ports and sounds (value and label each) and problem
                     (why a saved radio cannot be served, else empty; a sound
                     card that is gone together with the port is no problem:
                     the radio is unplugged, and waited for). Ports
                     are those of /dev/serial/by-id and the Digirig Zero's
                     two, without any PORT to skip (the GPS's) and any known
                     GPS receiver. The saved port and sound card are listed
                     even when they are gone. D: a folder to list in place of
                     /dev/serial/by-id, under its own name. A label is the
                     whole of what TCIBridge's page shows for the same
                     choice: a port's path (with P, its name in the folder P,
                     where TCIBridge on a card lists the ports), a sound card
                     as "<name> (plughw:<id>,0)".
  make MODEL PORT BAUD PTT AUDIO --models LIST [--saved FILE]
       [--skip PORT]... [--root R] [--serial-dir D]
                     The text of a new radio.json. LIST has a line
                     <number><TAB><name> for each Hamlib model. Exit 1 with
                     one word on standard error when the radio is refused:
                     model, port or sound (not on its list; the lists are
                     those of choices for the FILE saved now), hat (the
                     Digirig Zero's sound card with another port). A BAUD or
                     PTT that is not on the tab is wrong use.
  from-env --radios DIR
                     radio.json from the detector's KEY=VALUE lines (or a
                     tci.env that has them) on standard input, PTT by CAT.
                     Exit 3 when they name no radio.
  to-tcibridge FILE PORTS
                     TCIBridge's config.json for the radio saved in FILE: its
                     port by its name in the folder PORTS, its sound card as
                     TCIBridge names it, from the text of "arecord -l" on
                     standard input. With no radio saved: the rigctld port
                     only.
  from-tcibridge FILE
                     radio.json from TCIBridge's config.json. What the Radio
                     tab cannot make (no port, another sound device) is kept
                     as it is.

FILE is a whole path. No link is followed, at the file or at any folder on
the way to it; the file is a plain file of at most 4096 bytes and is never
waited for. Acceptable: one JSON object with keys among
  rig_model     1 to 99999
  rig_name      at most 100 printable characters, no ; or ,
  serial_port   empty, or / and up to 254 more of ASCII ! to ~
  baud_rate     300 to 4000000
  ptt_type      1 to 16 of A-Z a-z 0-9 _
  audio_device  at most 200 printable characters
  rigctld_port  1024 to 65535 (TCIBridge's file only)
each at most once. For env, choices, make and to-tcibridge a file that is not
there, is not acceptable or has no rig_model or baud_rate is no radio saved.
R stands before every path looked at (tests), never in one that is printed.

The sound cards are those of R/proc/asound, each one the device
plughw:CARD=<id>,DEV=0. LINK705_SOUNDS, when set (a computer, never a card),
names a file that takes their place, a line a device:
<id><TAB><device><TAB><label>, the id of A-Z a-z 0-9 _ -, the device and the
label 1 to 255 printable characters. env then prints the file's device;
radio.json holds the id all the same. The file is read as the settings are,
at most 65536 bytes of it; a line of another form, or with an id already
there, is skipped; a file that cannot be read means no sound card.

Exit 0 done, 1 refused with a line on standard error, 2 wrong use, 3 no such
file, or as said above.
"""
import argparse
import errno
import json
import os
import re
import stat
import sys

LIMIT = 4096
SOUNDS_LIMIT = 65536
KEYS = ("rig_model", "rig_name", "serial_port", "baud_rate", "ptt_type", "audio_device")
TCIBRIDGE_KEYS = KEYS + ("rigctld_port",)
RIGCTLD_PORT = 4532
# The Radio tab's choices.
BAUDS = ("4800", "9600", "19200", "38400", "57600", "115200")
PTTS = ("RIG", "RTS", "DTR", "NONE")
# The Lab599 radios are keyed by CAT only; the card has its own driver for the TX-500MP.
LAB599 = (2050, 2060)
TX500MP = 2060
# The places tcibridge-ports links the names to, by the same three settings
# it reads (the card sets none; a bench check names its pretend radio so).
HAT = {"Digirig_Zero-Radio_A": os.environ.get("TCIBRIDGE_HAT_A") or "/dev/ttySC0",
       "Digirig_Zero-Radio_B": os.environ.get("TCIBRIDGE_HAT_B") or "/dev/ttySC1"}
BY_ID = (os.environ.get("TCIBRIDGE_BY_ID") or "/dev/serial/by-id").rstrip("/") + "/"
HAT_SOUND = "DigirigZero"
# The hat's two radio ports: the side of its sound card each is on.
HAT_PORTS = {HAT["Digirig_Zero-Radio_A"]: "left", HAT["Digirig_Zero-Radio_B"]: "right"}
CARD_ID = r"[A-Za-z0-9_-]+"


class Refused(Exception):
    pass


class Missing(Exception):
    pass


def read(path, limit=LIMIT):
    """The file's bytes, opened folder by folder from / with no link followed."""
    parts = [p for p in path.split("/") if p]
    if not path.startswith("/") or not parts:
        raise Refused("%s is not a whole path to a file" % path)
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in parts[:-1]:
            try:
                nxt = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            except FileNotFoundError:
                raise Missing(path)
            except OSError as e:
                raise Refused("%s: the folder %s is not a plain folder (%s)" % (path, name, errno.errorcode.get(e.errno, e.errno)))
            os.close(fd)
            fd = nxt
        try:
            f = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        except FileNotFoundError:
            raise Missing(path)
        except OSError as e:
            raise Refused("%s cannot be read as a plain file (%s)" % (path, errno.errorcode.get(e.errno, e.errno)))
    finally:
        os.close(fd)
    try:
        if not stat.S_ISREG(os.fstat(f).st_mode):
            raise Refused("%s is not a plain file" % path)
        data = b""
        while len(data) <= limit:
            more = os.read(f, limit + 1 - len(data))
            if not more:
                break
            data += more
    except OSError as e:
        raise Refused("%s cannot be read (%s)" % (path, e))
    finally:
        os.close(f)
    if len(data) > limit:
        raise Refused("%s is larger than %d bytes" % (path, limit))
    return data


def printable(text):
    return all(c.isprintable() for c in text)


def whole(value, low, high):
    return type(value) is int and low <= value <= high


RULES = {
    "rig_model": lambda v: whole(v, 1, 99999),
    "rig_name": lambda v: type(v) is str and len(v) <= 100 and printable(v) and ";" not in v and "," not in v,
    "serial_port": lambda v: type(v) is str and (v == "" or re.fullmatch(r"/[!-~]{0,254}", v) is not None),
    "baud_rate": lambda v: whole(v, 300, 4000000),
    "ptt_type": lambda v: type(v) is str and re.fullmatch(r"[A-Za-z0-9_]{1,16}", v) is not None,
    "audio_device": lambda v: type(v) is str and len(v) <= 200 and printable(v),
    "rigctld_port": lambda v: whole(v, 1024, 65535),
}


def once(pairs):
    seen = {}
    for key, value in pairs:
        if key in seen:
            raise Refused("the key %s is there twice" % key)
        seen[key] = value
    return seen


def accept(data, name, keys=TCIBRIDGE_KEYS):
    """The settings in bytes or a dict, as a dict of the known keys in order."""
    if isinstance(data, bytes):
        try:
            data = json.loads(data.decode("utf-8"), object_pairs_hook=once)
        except (ValueError, RecursionError):
            raise Refused("%s is not JSON" % name)
    if type(data) is not dict:
        raise Refused("%s is not a JSON object" % name)
    for key in data:
        if key not in keys:
            raise Refused("%s has a key that does not belong there: %.40r" % (name, key))
    out = {}
    for key in keys:
        if key in data:
            if not RULES[key](data[key]):
                raise Refused("%s: the value of %s is not acceptable" % (name, key))
            out[key] = data[key]
    return out


def dumps(settings):
    return json.dumps(settings, indent=2, ensure_ascii=False) + "\n"


def device_of(port):
    folder, _, name = port.rpartition("/")
    if name and folder.rpartition("/")[2] == "ports":
        return HAT.get(name, BY_ID + name)
    return port


def name_in(ports, device):
    """The card's device as TCIBridge's page lists it: its name in PORTS."""
    for name, dev in HAT.items():
        if device == dev:
            return "%s/%s" % (ports, name)
    if device.startswith(BY_ID) and "/" not in device[len(BY_ID):] and device[len(BY_ID):]:
        return "%s/%s" % (ports, device[len(BY_ID):])
    return device


def saved_radio(path):
    """The radio saved in this file, or {} when there is none to use."""
    try:
        radio = accept(read(path), path, KEYS)
    except (Missing, Refused):
        return {}
    return radio if "rig_model" in radio and "baud_rate" in radio else {}


def profiles(folder):
    """The card's radio profiles, <id>.model: each one's KEY=VALUE lines by its id."""
    out = {}
    for name in sorted(os.listdir(folder)):
        if name.endswith(".model"):
            with open(os.path.join(folder, name), encoding="utf-8") as f:
                out[name[:-len(".model")]] = key_values(f.read())
    return out


def key_values(text):
    return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


def sound_cards(root):
    """The sound cards there are: each one's id to (device, label)."""
    path = os.environ.get("LINK705_SOUNDS")
    if path is not None:
        return file_sounds(path)
    folder = root + "/proc/asound"
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return {}
    # Each card is a link in /proc/asound to its cardN.
    called = card_names(folder)
    return {n: ("plughw:CARD=%s,DEV=0" % n, sound_label(n, called.get(n)))
            for n in names if re.fullmatch(CARD_ID, n) and os.path.islink(os.path.join(folder, n))
            and re.fullmatch(r"card[0-9]+", os.path.basename(os.readlink(os.path.join(folder, n))))}


def card_names(folder):
    """Each sound card's name by its id, from the list "cards" of this
    folder (/proc/asound): the name arecord -l gives in brackets."""
    try:
        text = read(os.path.join(folder, "cards"), SOUNDS_LIMIT).decode("utf-8", "replace")
    except (Missing, Refused, OSError):
        return {}
    lines = re.findall(r"^ *[0-9]+ \[(%s) *\]: .*? - (.+)$" % CARD_ID, text, re.M)
    return {card: name.strip() for card, name in lines if printable(name.strip())}


def sound_label(card, name=None):
    """A sound card as TCIBridge's page lists it: "<name> (plughw:<id>,0)"."""
    return "%s (plughw:%s,0)" % (name or card, card)


def file_sounds(path):
    """sound_cards from the file LINK705_SOUNDS names. listed_sounds in
    tci/link705tci/detect.py reads it the same way: change both."""
    try:
        data = read(path, SOUNDS_LIMIT)
    except (Missing, Refused, OSError, ValueError):
        return {}
    out = {}
    for line in data.split(b"\n"):
        try:
            fields = line.decode("utf-8").split("\t")
        except UnicodeDecodeError:
            continue
        if (len(fields) == 3 and re.fullmatch(CARD_ID, fields[0]) and fields[0] not in out
                and all(0 < len(text) <= 255 and printable(text) for text in fields[1:])):
            out[fields[0]] = (fields[1], fields[2])
    return out


def sound_gone(sound):
    return "the sound card %s is not there" % sound


def problem(radio, cards):
    """Why this saved radio cannot be served with these sound cards, or "". The
    pages show these words."""
    port, sound = radio.get("serial_port", ""), radio.get("audio_device", "")
    if not port:
        return "no CAT port is set"
    if not sound:
        return "no sound card is set"
    if sound not in cards:
        return sound_gone(sound)
    if sound == HAT_SOUND and port not in HAT_PORTS:
        return "the Digirig Zero's sound card goes with Radio A or Radio B"
    return ""


def env_lines(radio, radios, cards):
    """The launchers' lines for a radio without a problem."""
    model, port, sound = radio["rig_model"], radio["serial_port"], radio["audio_device"]
    pid, profile = next(((i, p) for i, p in profiles(radios).items() if p.get("HAMLIB_MODEL") == str(model)), ("", {}))
    ptt = radio.get("ptt_type")
    if model in LAB599 or ptt not in PTTS:
        ptt = "RIG"
    return (("TCI_RADIO", pid),
            ("CAT_DRIVER", "lab599" if model == TX500MP else "hamlib"),
            ("CAT_DEVICE", port),
            ("CAT_BAUD", radio["baud_rate"]),
            ("HAMLIB_MODEL", model),
            ("HAMLIB_DIGU", profile.get("HAMLIB_DIGU", "")),
            ("HAMLIB_DIGL", profile.get("HAMLIB_DIGL", "")),
            ("TCI_AUDIO_DEVICE", cards[sound][0]),
            ("TCI_AUDIO_CHANNEL", HAT_PORTS[port] if sound == HAT_SOUND else "mono"),
            ("TCI_DEVICE_NAME", radio.get("rig_name") or "Hamlib model %d" % model),
            ("CAT_PTT", ptt))


# ---- the Radio tab's lists ----

# GPS receivers known without opening their port, by the same two rules as
# link705tci.detect.known_gps: a u-blox by its USB maker's id, and every QMX+
# port but its CAT port (-if00).
UBLOX_VENDOR = "1546"
QMX_PREFIX = "usb-QRP_Labs_QMX"


def usb_vendor(path, root):
    """The USB maker's id (idVendor) of the device behind this port, or ""."""
    device = os.path.realpath("%s/sys/class/tty/%s/device" % (root, os.path.basename(os.path.realpath(path))))
    while device != "/":
        if re.fullmatch(r"[0-9]+-[0-9.]+", os.path.basename(device)):
            try:
                with open(os.path.join(device, "idVendor")) as f:
                    return f.read(16).strip()
            except (OSError, ValueError):
                return ""
        device = os.path.dirname(device)
    return ""


def known_gps(path, root):
    name = os.path.basename(path)
    if name.startswith(QMX_PREFIX) and not name.endswith("-if00"):
        return True
    return usb_vendor(path, root) == UBLOX_VENDOR


def is_gps(port, path, root, skip):
    """This port, looked at by this path, is one to skip or a known GPS's."""
    if port in skip or os.path.realpath(path) in {os.path.realpath(root + s) for s in skip}:
        return True
    return port not in HAT_PORTS and known_gps(path, root)


def port_label(port, ports_dir):
    """A port as TCIBridge's page lists it: its whole path, on a card the
    path of its name in the folder TCIBridge lists there."""
    return name_in(ports_dir.rstrip("/"), port) if ports_dir else port


def ports_there(root, serial_dir, skip, cards):
    """The ports a radio can be on, as they are saved, without the GPS's."""
    # Each port with the path it is looked at by.
    folder, prefix = (serial_dir, serial_dir.rstrip("/") + "/") if serial_dir else (root + BY_ID, BY_ID)
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        names = []
    found = [(prefix + n, os.path.join(folder, n)) for n in names]
    # The hat's ports count only with its sound card.
    if os.environ.get("LINK705_SOUNDS") is None:
        hat = os.path.exists("%s/proc/asound/%s" % (root, HAT_SOUND))
    else:
        hat = HAT_SOUND in cards
    if hat:
        found += [(port, root + port) for port in HAT_PORTS if os.path.exists(root + port)]
    return [port for port, path in found if RULES["serial_port"](port) and not is_gps(port, path, root, skip)]


def gone_label(card):
    """A saved sound card that is not there: named as one of ALSA's where the
    cards are ALSA's, by its id where a file lists them."""
    return sound_label(card) if os.environ.get("LINK705_SOUNDS") is None else card


def choices(radio, root, serial_dir, skip, ports_dir=""):
    cards = sound_cards(root)
    ports, sounds = ports_there(root, serial_dir, skip, cards), list(cards)
    port, sound = radio.get("serial_port", ""), radio.get("audio_device", "")
    if port and port not in ports and not is_gps(port, root + port, root, skip):
        ports.append(port)
    why = problem(radio, cards) if radio else ""
    if sound and sound not in sounds:
        sounds.append(sound)
        # Unplugged with its port, a radio's own sound card is waited for with it.
        if port and not os.path.exists(root + port) and why == sound_gone(sound):
            why = ""
    return {"saved": radio,
            "ports": [{"value": p, "label": port_label(p, ports_dir)} for p in ports],
            "sounds": [{"value": s, "label": cards[s][1] if s in cards else gone_label(s)} for s in sounds],
            "problem": why}


def model_names(path):
    """Hamlib's models, number to name, from the list's <number><TAB><name> lines."""
    with open(path, encoding="utf-8", errors="replace") as f:
        pairs = (line.rstrip("\n").split("\t") for line in f)
        return {p[0]: p[1] for p in pairs
                if len(p) == 2 and re.fullmatch(r"[1-9][0-9]{0,4}", p[0]) and p[1] and RULES["rig_name"](p[1])}


def make(args):
    names = model_names(args.models)
    if args.model not in names:
        raise Refused("model")
    listed = choices(saved_radio(args.saved) if args.saved else {}, args.root, args.serial_dir, args.skip)
    if args.port not in [p["value"] for p in listed["ports"]]:
        raise Refused("port")
    if args.audio not in [s["value"] for s in listed["sounds"]]:
        raise Refused("sound")
    if args.audio == HAT_SOUND and args.port not in HAT_PORTS:
        raise Refused("hat")
    return {"rig_model": int(args.model), "rig_name": names[args.model], "serial_port": args.port,
            "baud_rate": int(args.baud), "ptt_type": args.ptt, "audio_device": args.audio}


# ---- from the detector, and to and from TCIBridge ----

def from_env(text, radios):
    """The radio the detector's lines name, or None."""
    env = key_values(text)
    profile = profiles(radios).get(env.get("TCI_RADIO", ""), {})
    model, port, baud = profile.get("HAMLIB_MODEL", ""), env.get("CAT_DEVICE", ""), env.get("CAT_BAUD", "")
    if not (re.fullmatch(r"[0-9]{1,5}", model) and port and re.fullmatch(r"[0-9]{1,7}", baud)):
        return None
    sound = re.match(r"(?:plug)?hw:(?:CARD=)?(%s)" % CARD_ID, env.get("TCI_AUDIO_DEVICE", ""))
    return accept({"rig_model": int(model), "rig_name": env.get("TCI_DEVICE_NAME") or profile.get("NAME", ""),
                   "serial_port": port, "baud_rate": int(baud), "ptt_type": "RIG",
                   "audio_device": sound.group(1) if sound else ""}, "the radio named", KEYS)


def tcibridge_sound(card, listing):
    """A sound card's id as TCIBridge names it, "<name> (plughw:<id>,0)", with
    its name in the text of arecord -l; anything but an id is left as it is."""
    if not re.fullmatch(CARD_ID, card):
        return card
    line = re.search(r"^card\s+[0-9]+:\s*%s\s+\[([^\]\n]+)\],\s*device\s+0:" % re.escape(card), listing, re.M)
    for name in (line.group(1) if line else card, card):
        sound = "%s (plughw:%s,0)" % (name, card)
        if RULES["audio_device"](sound):
            return sound
    return card


def to_tcibridge(radio, ports, listing):
    out = dict(radio)
    if radio.get("serial_port"):
        out["serial_port"] = name_in(ports.rstrip("/"), radio["serial_port"])
    if radio.get("audio_device"):
        out["audio_device"] = tcibridge_sound(radio["audio_device"], listing)
    return accept(dict(out, rigctld_port=RIGCTLD_PORT), "the saved radio")


def from_tcibridge(settings):
    out = {key: value for key, value in settings.items() if key in KEYS}
    if "serial_port" in out:
        out["serial_port"] = device_of(out["serial_port"])
    sound = re.fullmatch(r".* \(plughw:(%s),0\)" % CARD_ID, out.get("audio_device", ""))
    if sound:
        out["audio_device"] = sound.group(1)
    return accept(out, "TCIBridge's radio", KEYS)


# ---- command line ----

def whole_path(text):
    if not text.startswith("/"):
        raise argparse.ArgumentTypeError("%s is not a whole path" % text)
    return text


def arguments(argv):
    ap = argparse.ArgumentParser(prog="radio-config", allow_abbrev=False)
    verbs = ap.add_subparsers(dest="verb", required=True, metavar="VERB")

    def verb(name, *positional):
        p = verbs.add_parser(name, allow_abbrev=False)
        for arg in positional:
            p.add_argument(arg, type=whole_path if arg == "file" else str)
        return p

    def lists(p):
        p.add_argument("--skip", action="append", default=[])
        p.add_argument("--root", default="")
        p.add_argument("--serial-dir", default="")

    verb("check", "file").add_argument("--tcibridge", action="store_true")
    verb("get", "file").add_argument("key", choices=TCIBRIDGE_KEYS)
    verb("device", "file")
    p = verb("env", "file")
    p.add_argument("--radios", required=True)
    p.add_argument("--root", default="")
    p = verb("choices", "file")
    p.add_argument("--ports-dir", default="")
    lists(p)
    p = verb("make", "model", "port")
    p.add_argument("baud", choices=BAUDS)
    p.add_argument("ptt", choices=PTTS)
    p.add_argument("audio")
    p.add_argument("--models", required=True)
    p.add_argument("--saved", type=whole_path)
    lists(p)
    verb("from-env").add_argument("--radios", required=True)
    verb("to-tcibridge", "file", "ports")
    verb("from-tcibridge", "file")
    return ap.parse_args(argv)


def answer(args):
    """Do what was asked; the exit code."""
    out = sys.stdout.write
    if args.verb == "env":
        radio = saved_radio(args.file)
        cards = sound_cards(args.root)
        why = problem(radio, cards) if radio else "no radio set"
        if why:
            sys.stderr.write(why + "\n")
            return 3
        for key, value in env_lines(radio, args.radios, cards):
            out("%s=%s\n" % (key, value))
    elif args.verb == "choices":
        out(dumps(choices(saved_radio(args.file), args.root, args.serial_dir, args.skip, args.ports_dir)))
    elif args.verb == "make":
        try:
            out(dumps(make(args)))
        except Refused as e:
            sys.stderr.write("%s\n" % e)            # the word alone
            return 1
    elif args.verb == "from-env":
        radio = from_env(sys.stdin.read(), args.radios)
        if radio is None:
            return 3
        out(dumps(radio))
    elif args.verb == "to-tcibridge":
        out(dumps(to_tcibridge(saved_radio(args.file), args.ports, sys.stdin.read())))
    else:
        keys = KEYS if args.verb == "check" and not args.tcibridge else TCIBRIDGE_KEYS
        settings = accept(read(args.file), args.file, keys)
        if args.verb == "check":
            out(dumps(settings))
        elif args.verb == "from-tcibridge":
            out(dumps(from_tcibridge(settings)))
        elif args.verb == "device":
            out("%s\n" % device_of(settings.get("serial_port", "")))
        elif args.key in settings:
            out("%s\n" % settings[args.key])
        else:
            return 1
    return 0


def main(argv):
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")     # whatever the unit's locale is
    args = arguments(argv)
    try:
        return answer(args)
    except Missing:
        return 3
    except (Refused, OSError) as e:
        sys.stderr.write("radio-config: %s\n" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
