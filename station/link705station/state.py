"""What the pages show, in the shape card-state.py prints on a card.

What a package does not have (the bridge, the Wi-Fi, updates, GPS and more) is
in the form a card has it when there is none. Nothing here opens a port, and
what cannot be read is empty: read() always gives the whole shape.
"""
import contextlib
import copy
import ipaddress
import json
import os
import re
import shutil
import signal
import subprocess
from typing import NamedTuple

from . import paths as folders
from . import runner, system

LIMIT = 5                       # seconds for radio-config, as card-state has it
NOT_RUN = "%s: cannot be run: %s"
AVAHI_SOCKET = "/run/avahi-daemon/socket"

# The Digirig Zero hat's two radio ports, and where a radio on them is said to
# be. No package carries the hat's driver, but a Pi may have it from elsewhere:
# neither they nor its sound card are offered, saved or asked.
HAT_PORTS = {"/dev/ttySC0": "radio A", "/dev/ttySC1": "radio B"}
HAT_SOUND = "DigirigZero"

TCI_EMPTY = {"name": "", "cat_device": "", "cat_baud": None, "chosen": False, "place": "usb"}
NO_RADIO_TAB = {"saved": {}, "ports": [], "sounds": [], "problem": ""}
NO_RIG_STATUS = {"text": "", "word": "", "name": "", "service": ""}
VARANNY_EMPTY = {"call": "", "modem": "link705 HF", "port": 8273, "vara_port": 8300,
                 "rig_port": 4532, "ui_port": 8085, "installed": True, "waiting": "",
                 "radio": TCI_EMPTY}

# The parts that are the same in every package.
EMPTY = {
    "card": "rw",
    "radio": {"model": "", "cat_device": "", "cat_baud": 9600, "gps_device": "", "check": ""},
    "models": [],
    "ports": [],
    "bridge": {"name": "link705", "name_own": "link705", "name_set": False,
               "has_password": False, "tx_volume": None},
    "qft8": {"installed": False, "fetch": "", "fetch_reason": "", "version": "", "previous": "",
             "tested": "", "latest": "", "latest_age": None, "unpacked": True,
             "fetch_bytes": None, "fetch_total": None, "present": False},
    "default_login": False,
    "default_login_user": None,
    "ssh": {"offered": False, "user": "", "on": False, "generated": False},
    "tcibridge": {"installed": False, "version": "", "pinned": "", "chosen": False, "fetch": "",
                  "fetch_reason": "", "fetch_bytes": None, "fetch_total": None, "rig": "",
                  "port": "", "present": False},
    "hamlib": {"installed": False, "version": "", "port": 4532, "bind": "", "tailscale": "",
               "max_tx": 180, "radio": TCI_EMPTY},
    "update": {"version": "", "latest": "", "tag": "", "has_file": False, "latest_age": None,
               "notes": "", "newer": False, "installer_card": False, "fetch": "",
               "fetch_reason": "", "fetch_bytes": None, "fetch_total": None, "pending": False,
               "switch": False, "betas": False},
    "tailscale": {"switch": False, "installed": False, "version": "", "tested": "", "latest": "",
                  "latest_age": None, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                  "fetch_total": None, "joined": False, "state": "off", "auth_url": "",
                  "network": "", "name": "", "address": "", "in_force": False,
                  "bridge_bind": "", "ssh_only": "", "qft8_binds": False, "join_reason": "",
                  "key_expiry": "", "dns_name": "", "web_only": False},
    "gps": {"switch": False, "answered": False, "sources": [], "best": None, "grid": "",
            "lat": None, "lon": None, "port": "", "boot_ready": False, "radio_ports": []},
    "timeserver": {"switch": False, "tracking": {"synced": False}},
}

# As varanny-save accepts a call sign, and varanny-run a name.
CALL = re.compile(r"(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{3,7}(?:-(?:[1-9]|1[0-5]))?")
MODEM_NAME = re.compile(r"[A-Za-z0-9-]{1,32}")
VARANNY_PORTS = (("port", "VARANNY_PORT"), ("vara_port", "VARA_PORT"),
                 ("rig_port", "VARANNY_RIG_PORT"), ("ui_port", "XARA_UI_PORT"))


class Done(NamedTuple):
    code: int                   # as a shell has it: 128 and the signal
    out: str
    err: str


def run(paths, argv, limit, given="", service="tci", keeps=()):
    """The program to its end, in the launchers' environment. It and what it
    started are a group of their own, killed after `limit` seconds; what it
    said is lost then. keeps: descriptors it has open as long as it lives."""
    name = os.path.basename(str(argv[0]))
    try:
        child = subprocess.Popen(
            [str(a) for a in argv], env=folders.launcher_env(paths, service), cwd="/",
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            start_new_session=True, pass_fds=keeps)
    except (OSError, ValueError) as e:
        return Done(126, "", NOT_RUN % (name, getattr(e, "strerror", None) or e))
    try:
        out, err = child.communicate(given.encode("utf-8", "surrogateescape"), limit)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        # Not read to the end: something that left the group may hold the pipes.
        for pipe in (child.stdin, child.stdout, child.stderr):
            with contextlib.suppress(OSError):
                pipe.close()
        with contextlib.suppress(subprocess.TimeoutExpired):
            child.wait(runner.KILL_WAIT)
        return Done(128 + signal.SIGKILL, "", "")
    code = child.returncode
    return Done(code if code >= 0 else 128 - code,
                out.decode("utf-8", "replace"), err.decode("utf-8", "replace"))


def radio_config(paths, *args, limit=None, given=""):
    return run(paths, [paths.home / "lib" / "radio-config", *args], limit or LIMIT, given)


def port_options(paths):
    """Which ports there are, for radio-config and the detector: on the Mac
    those of its folder, on Linux the card's without the hat's."""
    if paths.kind == "mac":
        return ["--serial-dir", paths.run / "ports"]
    return [word for port in HAT_PORTS for word in ("--skip", port)]


def _safely(fn, empty, *args):
    try:
        return fn(*args)
    except Exception:
        return copy.deepcopy(empty)


def _radio_tab(paths):
    done = radio_config(paths, "choices", paths.settings / "radio.json", *port_options(paths))
    data = json.loads(done.out)
    if any(type(data[key]) is not type(empty) for key, empty in NO_RADIO_TAB.items()):
        raise ValueError("not what the Radio tab shows")
    data["sounds"] = [sound for sound in data["sounds"] if sound["value"] != HAT_SOUND]
    return {key: data[key] for key in NO_RADIO_TAB}


def _number(word):
    return int(word) if word.isascii() and word.isdigit() else None


def _served(paths, service, tab):
    """The radio the service serves, by its launcher's record. Before that is
    written it is the saved one, when that can be served and its port is there;
    a port of the hat is not there."""
    try:
        text = (paths.run / service / "serving").read_text(errors="replace")
    except FileNotFoundError:
        saved = tab["saved"]
        port = saved.get("serial_port", "")
        if not saved or tab["problem"] or port in HAT_PORTS or not os.path.exists(port):
            return dict(TCI_EMPTY)
        name = saved.get("rig_name") or "Hamlib model %s" % saved.get("rig_model")
        device, baud, chosen = port, saved.get("baud_rate"), True
    else:
        values = dict(line.split("=", 1) for line in text.splitlines() if "=" in line)
        name, device = values.get("TCI_DEVICE_NAME", ""), values.get("CAT_DEVICE", "")
        baud = _number(values.get("CAT_BAUD", ""))
        chosen = values.get("CAT_DRIVER", "") in ("lab599", "hamlib") and bool(device)
    return {"name": name, "cat_device": device, "cat_baud": baud, "chosen": chosen,
            "place": HAT_PORTS.get(device, "usb")}


def rig_status(paths, status):
    """The Radio tab's status line, as card-state gives the part: the word
    (connected or disconnected) the program that holds the radio keeps in
    rig-status beside its launcher's serving file while it runs, the radio's
    name in that serving file, and the service. Empty while none is on."""
    service = status.service
    if service not in ("tci", "varanny"):
        return dict(NO_RIG_STATUS)
    folder = paths.run / service
    served = _safely(_served, TCI_EMPTY, paths, service, NO_RADIO_TAB)
    word = _safely(_small, "", folder / "rig-status").strip()
    word = word if word in ("connected", "disconnected") else ""
    if not word and not served["chosen"]:
        return dict(NO_RIG_STATUS)
    name = "".join(c for c in served["name"] if c.isprintable())[:100]
    return {"text": "", "word": word, "name": name, "service": service}


def _small(path, limit=64):
    """The text of a plain file of at most limit bytes; a link is not followed."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        data = os.read(fd, limit + 1)
    finally:
        os.close(fd)
    if len(data) > limit:
        raise ValueError("too large")
    return data.decode("utf-8")


def _varanny(paths, tab, on, name):
    values = folders.in_effect(paths, "varanny.env")
    call = values["VARANNY_CALL"].strip()
    out = {"call": call if CALL.fullmatch(call) and call.split("-")[0] != "N0CALL" else "",
           "modem": (name if MODEM_NAME.fullmatch(name) else "link705") + " HF"}
    for key, setting in VARANNY_PORTS:
        port = _number(values[setting].strip())
        out[key] = port if port and port <= 65535 else VARANNY_EMPTY[key]
    waiting = ""
    if on:                      # the file of an earlier run may be there
        waiting = _safely(lambda: (paths.run / "varanny" / "waiting").read_text().strip(), "")
    return {**out, "installed": True,
            "waiting": waiting if waiting in ("callsign", "radio") else "",
            "radio": _safely(_served, TCI_EMPTY, paths, "varanny", tab)}


def _modes(status):
    out = {mode: "inactive" for mode in ("bridge", "emulator", "tci", "varanny", "hamlib")}
    out.update({f"{mode}_error": "" for mode in list(out)})
    if status.service:
        out[status.service] = status.word
        out[f"{status.service}_error"] = status.error
    return out


def _hosts(paths, name, addresses):
    """The names the pages answer under."""
    hosts = ["localhost", "127.0.0.1"]
    if folders.in_effect(paths, "station.conf")["PAGES_LISTEN"] == "network":
        hosts += [h for h in (name, f"{name}.local", *addresses) if h not in hosts]
    return hosts


def _address(paths, name, addresses):
    """Where programs reach the services: the .local name when this computer
    announces it, else its first private IPv4 address."""
    if paths.kind == "mac" or (
            shutil.which(runner.AVAHI) and os.path.exists(AVAHI_SOCKET)):
        return f"{name}.local"
    found = map(ipaddress.ip_address, addresses)
    return next((str(a) for a in found if a.version == 4 and a.is_private), "localhost")


def read(paths, status):
    """The state, with the runner's status of now. Refreshes no inputs."""
    name = _safely(system.host_name, "localhost")
    addresses = _safely(system.addresses, [])
    tab = _safely(_radio_tab, NO_RADIO_TAB, paths)
    state = copy.deepcopy(EMPTY)
    state.update(
        hosts=_safely(_hosts, ["localhost", "127.0.0.1"], paths, name.lower(), addresses),
        modes=_modes(status),
        tci=_safely(_served, TCI_EMPTY, paths, "tci", tab),
        radio_tab=tab,
        rig_status=_safely(rig_status, NO_RIG_STATUS, paths, status),
        varanny=_safely(_varanny, VARANNY_EMPTY, paths, tab, status.service == "varanny", name),
        network={"on": "none", "name": "", "mode": "ap", "ap_name": "", "ap_password": "",
                 "ap_default_password": False, "saved": [], "nearby": [],
                 "mdns": _safely(_address, "localhost", paths, name.lower(), addresses)})
    return state
