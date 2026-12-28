#!/usr/bin/python3 -I
"""tcibridge-config check|get|device|seed: TCIBridge's settings (TCIBridge beta).

TCIBridge keeps its settings, saved on its own page, in config.json in a
folder of the user it runs as (/run/link705-tci/tcibridge). The card keeps a
copy in /etc/link705/tcibridge.json. Both are read here as untrusted input.

  check FILE         FILE as the card keeps it: the known keys, sorted as
                     below, indented by two spaces. Exit 1 (and why, on
                     standard error) when it is not acceptable, 3 when there
                     is no such file.
  get FILE KEY       The value of one key, on one line. Exit 1 when the file
                     is not acceptable or has no such key, 3 with no file.
  device FILE        The device its serial_port means: in a folder "ports"
                     (tcibridge-ports) Digirig_Zero-Radio_A is /dev/ttySC0,
                     Digirig_Zero-Radio_B /dev/ttySC1 and any other name
                     /dev/serial/by-id/<name> (the places tcibridge-ports
                     links them to: TCIBRIDGE_HAT_A, TCIBRIDGE_HAT_B and
                     TCIBRIDGE_BY_ID name others); anything else is itself.
                     An empty line when no port is set.
  seed PORTS NAME AUDIO
                     The settings of a first start, from the radio the card
                     found (the environment of link705-tci.service: TCI_RADIO,
                     CAT_DRIVER, CAT_DEVICE, CAT_BAUD, HAMLIB_MODEL): Hamlib
                     model 2060 for the TX-500MP, HAMLIB_MODEL for a Hamlib
                     radio, its port by its name in the folder PORTS, the PTT
                     by CAT. NAME is the model's name in Hamlib's list and
                     AUDIO the sound device as TCIBridge names it; either may
                     be empty. With no radio it can name: the rigctld port only.

FILE is a whole path. No link is followed, at the file or at any folder on
the way to it; the file is a plain file of at most 4096 bytes and is never
waited for. Acceptable: one JSON object with keys among
  rig_model     1 to 99999
  rig_name      at most 100 printable characters, no ; or ,
  serial_port   empty, or / and up to 254 more of ASCII ! to ~
  baud_rate     300 to 4000000
  ptt_type      1 to 16 of A-Z a-z 0-9 _
  audio_device  at most 200 printable characters
  rigctld_port  1024 to 65535
each at most once. Exit 2: wrong use.
"""
import errno
import json
import os
import re
import stat
import sys

LIMIT = 4096
KEYS = ("rig_model", "rig_name", "serial_port", "baud_rate", "ptt_type", "audio_device", "rigctld_port")
# The places tcibridge-ports links the names to, by the same three settings
# it reads (the card sets none; a bench check names its pretend radio so).
HAT = {"Digirig_Zero-Radio_A": os.environ.get("TCIBRIDGE_HAT_A") or "/dev/ttySC0",
       "Digirig_Zero-Radio_B": os.environ.get("TCIBRIDGE_HAT_B") or "/dev/ttySC1"}
BY_ID = (os.environ.get("TCIBRIDGE_BY_ID") or "/dev/serial/by-id").rstrip("/") + "/"
# The card's radios that its own TCI server drives itself, as Hamlib knows them.
PROFILE_MODELS = {"tx500mp": (2060, "Lab599 TX-500MP")}


class Refused(Exception):
    pass


class Missing(Exception):
    pass


def read(path):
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
        while len(data) <= LIMIT:
            more = os.read(f, LIMIT + 1 - len(data))
            if not more:
                break
            data += more
    except OSError as e:
        raise Refused("%s cannot be read (%s)" % (path, e))
    finally:
        os.close(f)
    if len(data) > LIMIT:
        raise Refused("%s is larger than %d bytes" % (path, LIMIT))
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


def accept(data, name):
    """The settings in bytes or a dict, as a dict of the known keys in order."""
    if isinstance(data, bytes):
        try:
            data = json.loads(data.decode("utf-8"), object_pairs_hook=once)
        except (ValueError, RecursionError):
            raise Refused("%s is not JSON" % name)
    if type(data) is not dict:
        raise Refused("%s is not a JSON object" % name)
    for key in data:
        if key not in RULES:
            raise Refused("%s has a key that is not TCIBridge's: %.40r" % (name, key))
    out = {}
    for key in KEYS:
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


def seed(ports, name, audio):
    env = os.environ.get
    minimal = {"rigctld_port": 4532}
    device, baud = env("CAT_DEVICE", ""), env("CAT_BAUD", "")
    model = None
    if env("CAT_DRIVER") == "lab599" and env("TCI_RADIO") in PROFILE_MODELS:
        model, own_name = PROFILE_MODELS[env("TCI_RADIO")]
    elif env("CAT_DRIVER") == "hamlib" and re.fullmatch(r"[0-9]{1,5}", env("HAMLIB_MODEL", "")):
        model, own_name = int(env("HAMLIB_MODEL")), "Hamlib model %s" % env("HAMLIB_MODEL")
    if model is None or not device or not re.fullmatch(r"[0-9]{1,7}", baud):
        return minimal
    if not (name and RULES["rig_name"](name)):
        name = own_name
    if not RULES["audio_device"](audio):
        audio = ""
    try:
        return accept({"rig_model": model, "rig_name": name, "serial_port": name_in(ports.rstrip("/"), device),
                       "baud_rate": int(baud), "ptt_type": "RIG", "audio_device": audio,
                       "rigctld_port": 4532}, "the radio the card found")
    except Refused:
        return minimal


def usage():
    sys.stderr.write("usage: tcibridge-config check FILE | get FILE KEY | device FILE | seed PORTS NAME AUDIO\n")
    return 2


def main(argv):
    if not argv:
        return usage()
    verb, args = argv[0], argv[1:]
    if verb == "seed":
        if len(args) != 3:
            return usage()
        sys.stdout.write(dumps(seed(*args)))
        return 0
    if (verb, len(args)) not in (("check", 1), ("get", 2), ("device", 1)):
        return usage()
    if verb == "get" and args[1] not in KEYS:
        return usage()
    if not args[0].startswith("/"):
        sys.stderr.write("tcibridge-config: %s is not a whole path\n" % args[0])
        return 2
    try:
        settings = accept(read(args[0]), args[0])
    except Missing:
        return 3
    except Refused as e:
        sys.stderr.write("tcibridge-config: %s\n" % e)
        return 1
    if verb == "check":
        sys.stdout.write(dumps(settings))
    elif verb == "get":
        if args[1] not in settings:
            return 1
        sys.stdout.write("%s\n" % settings[args[1]])
    else:
        sys.stdout.write("%s\n" % device_of(settings.get("serial_port", "")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
