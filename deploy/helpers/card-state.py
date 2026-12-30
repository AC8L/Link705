#!/usr/bin/python3 -I
"""card-state [--clear-failed]: everything the web pages show, as one JSON object.
card-state --rig-status: the part rig_status alone, {"rig_status": {...}}, for
the Radio tab's status line, which is read again every two seconds: it reads a
few small files, asks TCIBridge's page when TCIBridge runs, and runs nothing.

Run as root before a page is drawn. It reads files and asks systemctl, nmcli,
findmnt, journalctl and hostname; it lists directories and reads symbolic
links, and never opens a serial port. Whatever it cannot read gives that field
its empty value: it always prints the whole shape and exits 0.

A mode's unit is reported failed when systemd says it failed, and also when
it keeps dying and being restarted (Restart=always would otherwise show a
bridge that dies every 30 seconds as running): while it waits to be restarted,
while it starts again after a restart of its own (activating, NRestarts above
0), and while it is active after such a restart for less than RESTART_GRACE
seconds. With --clear-failed, a unit that systemd says
failed is reset after its journal lines are read, so the page shows the error
once; one that keeps restarting is not reset.

Nothing secret is printed except the card's own network's password. Honours
LINK705_ROOT, LINK705_RUN and LINK705_SERIAL_DIRS, and, for the tests,
LINK705_MONOTONIC: the present time in seconds on the clock of systemd's
monotonic timestamps.
"""
import hmac
import ipaddress
import json
import math
import os
import re
import signal
import socket
import stat
import subprocess
import sys
import time

ROOT = os.environ.get("LINK705_ROOT", "")
RUN = os.environ.get("LINK705_RUN", "/run/link705")
SERIAL_DIRS = os.environ.get("LINK705_SERIAL_DIRS",
                             "/dev/serial/by-id /dev/serial/by-path").split()
LIB = os.environ.get("LINK705_LIB", "/usr/local/lib/link705")
AP_UUID = "1f70507a-0705-4a05-8705-a00000000705"
AP_FILE = "/etc/NetworkManager/system-connections/link705-ap.nmconnection"
DEFAULT_AP_PASSWORD = "abcdefgh"
# The Wi-Fi page's switch (wifi mode writes it; net-choose reads it at boot).
WIFI_MODE_FILE = "/etc/link705/wifi-mode"
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
TIMEOUT = 5
# A unit that restarted by itself counts as failed until its present run is
# this many seconds old.
RESTART_GRACE = 120
# The longest error text reported; it is shown to anyone on the network.
LIMIT = 2000

# Programs that timed out or are missing: asked once, never again.
_dead = set()


def run(*argv, timeout=TIMEOUT, code=False):
    """The standard output of a command, or None if it cannot be had. The
    exit status does not matter (systemctl is-active exits 3 for inactive),
    unless code is true: the answer is then (output, exit status), or None."""
    if argv[0] in _dead:
        return None
    try:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        _dead.add(argv[0])
        return None
    try:
        out, _ = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        _dead.add(argv[0])
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.kill()
        try:
            p.communicate(timeout=1)
        except Exception:
            pass
        return None
    except Exception:
        return None
    out = out.decode("utf-8", "replace")
    return (out, p.returncode) if code else out


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def read_small(path, limit):
    """The text of a plain file of at most limit bytes, read without ever
    waiting: a link is not followed, and a FIFO, a device, a directory or a
    larger file gives None, as does a file that cannot be read. For files a
    program that is not root's may be able to replace."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        data = os.read(fd, limit + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    return data.decode("utf-8", "replace") if len(data) <= limit else None


def under_root(path):
    return ROOT + path


def monotonic_now():
    """The present time in seconds on the clock of systemd's monotonic
    timestamps (CLOCK_MONOTONIC), or LINK705_MONOTONIC for the tests."""
    try:
        return float(os.environ["LINK705_MONOTONIC"])
    except (KeyError, ValueError):
        return time.monotonic()


def restarted_lately(props):
    """True when the unit has restarted by itself and its present run began
    less than RESTART_GRACE seconds ago. Missing or unreadable values: False."""
    restarts = plain_int(props.get("NRestarts", ""))
    entered = plain_int(props.get("ActiveEnterTimestampMonotonic", ""))
    if restarts is None or entered is None or restarts <= 0:
        return False
    age = monotonic_now() - entered / 1000000
    return 0 <= age < RESTART_GRACE


def unit_state(unit):
    """(state, systemd_failed): state is failed, active or inactive, and
    systemd_failed is True when systemd itself says the unit failed. No answer
    counts as inactive."""
    props = {}
    for line in (run("systemctl", "show", "-p", "ActiveState", "-p", "SubState", "-p", "NRestarts",
                     "-p", "ActiveEnterTimestampMonotonic", unit) or "").splitlines():
        key, sep, value = line.partition("=")
        if sep:
            props[key.strip()] = value.strip()
    active, sub = props.get("ActiveState", ""), props.get("SubState", "")
    if active == "failed":
        return "failed", True
    if sub == "auto-restart":
        return "failed", False
    if active in ("", "inactive", "unknown"):
        return "inactive", False
    if active == "active" and restarted_lately(props):
        return "failed", False
    # Starting again after it restarted by itself: its start-pre phase (the
    # return to receive waits out its reply timeout) is part of the loop.
    restarts = plain_int(props.get("NRestarts", ""))
    if active == "activating" and restarts is not None and restarts > 0:
        return "failed", False
    return "active", False


def modes(clear_failed):
    out = {}
    for key, unit in (("bridge", "qft8-bridge"), ("emulator", "link705d"), ("tci", "link705-tci"),
                      ("varanny", "link705-varanny"), ("hamlib", "link705-hamlib")):
        state, systemd_failed = unit_state(unit)
        error = ""
        if state == "failed":
            lines = (run("journalctl", "-u", unit, "-n", "5", "-o", "cat", "--no-pager") or "").splitlines()
            error = "\n".join(l for l in lines if "password" not in l.lower()).strip()[:LIMIT]
            if clear_failed and systemd_failed:
                run("systemctl", "reset-failed", unit)
        out[key] = state
        out[key + "_error"] = error
    return {k: out[k] for k in ("bridge", "emulator", "tci", "varanny", "hamlib", "bridge_error",
                                "emulator_error", "tci_error", "varanny_error", "hamlib_error")}


def card_state():
    opts = (run("findmnt", "-no", "OPTIONS", "/") or "").strip().split(",")
    return "ro" if "ro" in opts else "rw"


# The name avahi answers to, as GetHostNameFqdn gives it: a host name of
# letters, digits and - in dot-separated parts, ending in .local.
MDNS_ANSWER = re.compile(r's "([A-Za-z0-9.-]{1,253})"\n?')
MDNS_NAME = re.compile(r"(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+local")
MDNS_TIMEOUT = 3
_mdns = []


def mdns_name():
    """The name avahi really answers to (mdns-name sets it to the bridge's
    name; avahi adds -2 when two cards on a network want one name), in lower
    case; None when avahi does not answer within MDNS_TIMEOUT seconds or the
    answer is not such a name. Asked once per run. The question may start
    avahi (D-Bus activates it when it is not running), and with it the unit
    link705-mdns-name; that is safe since mdns-name waits for avahi to be
    running before it sends a name."""
    if not _mdns:
        out = run("busctl", "--system", "call", "org.freedesktop.Avahi", "/",
                  "org.freedesktop.Avahi.Server", "GetHostNameFqdn", timeout=MDNS_TIMEOUT)
        m = MDNS_ANSWER.fullmatch(out or "")
        name = m.group(1).lower() if m else ""
        _mdns.append(name if MDNS_NAME.fullmatch(name) else None)
    return _mdns[0]


# A bridge name that is also a host name (mdns-name's rule): 1 to 32
# letters, digits or -, the first and the last a letter or a digit.
HOST_NAME_RE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,30}[A-Za-z0-9])?")


def bridge_name_set():
    """QFT8_BRIDGE_NAME from the bridge's settings file, its last line
    counting; "" when it is not there. Line feeds only, as mdns-name reads it
    (newline="": no translation of carriage returns), so the name the pages
    show and the address the card answers at are read the same way: a value
    ending in a carriage return keeps it, and fails the host-name rule."""
    name = ""
    try:
        with open(under_root("/etc/link705/qft8-bridge.env"), encoding="utf-8", errors="replace",
                  newline="") as f:
            text = f.read()
    except OSError:
        text = ""
    for line in text.split("\n"):
        if line.startswith("QFT8_BRIDGE_NAME="):
            name = line[len("QFT8_BRIDGE_NAME="):]
    return name


def intended_name():
    """<the bridge's name in effect>.local in lower case: the name mdns-name
    asks avahi for. None when that name is not a host name."""
    name = bridge_name_set() or own_bridge_name()
    return name.lower() + ".local" if HOST_NAME_RE.fullmatch(name) else None


def hosts():
    """The names the pages answer under: the name avahi answers to, the
    intended name (avahi answers the system's name for a moment after every
    start, before mdns-name has told it the bridge's) and the card's
    addresses. The system's <hostname>.local only while avahi gives no name:
    the card then may still be reached under it (a router's name), but once
    avahi answers another, the card no longer answers it and another machine
    may claim it."""
    out = []
    mdns = safely(mdns_name, None)
    if mdns:
        out.append(mdns)
    intended = safely(intended_name, None)
    if intended and intended not in out:
        out.append(intended)
    if not mdns:
        name = (run("hostname") or "").strip()
        if name and name.lower() + ".local" not in out:
            out.append(name + ".local")
    out.extend((run("hostname", "-I") or "").split())
    out.extend(n for n in safely(tailscale_hosts, []) if n not in out)
    return out


def load_models():
    directory = under_root("/usr/local/share/link705/radios")
    try:
        names = sorted(n for n in os.listdir(directory) if n.endswith(".model"))
    except OSError:
        return []
    models = []
    for fname in names:
        text = read_text(os.path.join(directory, fname))
        if text is None:
            continue
        try:
            models.append(parse_model(fname[:-len(".model")], text))
        except Exception:
            continue
    models.sort(key=lambda m: m["id"])
    return models


def plain_int(word):
    """A whole number of ASCII digits only, else None."""
    return int(word) if word.isascii() and word.isdigit() else None


def parse_model(mid, text):
    kv = {}
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if sep:
            kv[key] = value
    default_baud = plain_int(kv.get("DEFAULT_BAUD", ""))
    if default_baud is None:
        default_baud = 9600
    notes = sorted((int(k[5:]), v) for k, v in kv.items()
                   if k.startswith("NOTE_") and plain_int(k[5:]) is not None)
    return {
        "id": mid,
        "name": kv.get("NAME", mid),
        "default_baud": default_baud,
        "bauds": [b for b in map(plain_int, kv.get("BAUDS", "").split()) if b is not None],
        "qft8_radio_type": kv.get("QFT8_RADIO_TYPE", ""),
        "notes": [v for _, v in notes],
        # The TCI server's driver for this radio ("" when TCI cannot serve it),
        # and whether the emulator's radio-save can use the profile at all.
        "tci_driver": kv.get("TCI_DRIVER", ""),
        "emulator": bool(kv.get("ID_COMMAND")),
        # The name the radio's USB serial shows ("" when none), and whether the
        # radio sits on the HAT's serial ports.
        "usb_name": kv.get("USB_NAME", ""),
        "hat": kv.get("HAT") == "yes",
    }


def load_config():
    text = read_text(under_root("/etc/link705/config.json"))
    try:
        data = json.loads(text) if text is not None else {}
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def bridge_settings():
    """The bridge's settings file as KEY: value, the last line of a key
    counting, as for the bridge. Comment lines are left out."""
    values = {}
    for line in (read_text(under_root("/etc/link705/qft8-bridge.env")) or "").splitlines():
        key, sep, value = line.partition("=")
        if sep and not key.lstrip().startswith("#"):
            values[key] = value
    return values


TCI_EMPTY = {"name": "", "cat_device": "", "cat_baud": None, "chosen": False, "place": "usb"}
RADIO_FILE = "/etc/link705/radio.json"
NO_RADIO_TAB = {"saved": {}, "ports": [], "sounds": [], "problem": ""}


VARANNY_EMPTY = {"call": "", "modem": "link705 HF", "port": 8273, "vara_port": 8300,
                 "rig_port": 4532, "ui_port": 8085, "installed": False, "waiting": "", "radio": TCI_EMPTY}
HAMLIB_EMPTY = {"installed": False, "version": "", "port": 4532, "bind": "", "tailscale": "",
                "max_tx": 180, "radio": TCI_EMPTY}


def env_values(path, text=None):
    """KEY: value of a settings file, or of text already read."""
    values = {}
    if text is None:
        text = read_text(under_root(path)) or ""
    for line in text.splitlines():
        key, sep, value = line.partition("=")
        if sep and not key.lstrip().startswith("#"):
            values[key] = value
    return values


def radio_tab():
    """What the Radio tab shows, as radio-config choices prints it: saved (the
    card's saved radio, or {}), the ports and the sound cards there are, and
    problem (why the saved radio cannot be served). The port chosen on the GPS
    tab is left out, as "radio save" leaves it out."""
    argv = [os.path.join(LIB, "radio-config"), "choices", under_root(RADIO_FILE), "--root", ROOT,
            "--ports-dir", TCIBRIDGE_PORTS]
    gps_name = gps_port().rpartition("/")[2]
    if gps_name:
        argv += ["--skip", "/dev/serial/by-id/" + gps_name]
    data = json.loads(run(*argv) or "null")
    if not isinstance(data, dict) or any(type(data.get(k)) is not type(v) for k, v in NO_RADIO_TAB.items()):
        return dict(NO_RADIO_TAB)
    return {k: data[k] for k in NO_RADIO_TAB}


def tci_settings(tab):
    """The radio the TCI server serves, as served_radio gives it.

    With TCIBridge (beta) chosen on the TCI tab, the card's own server serves
    nothing: the part is the empty form, with the port and baud rate of
    TCIBridge's settings (so that the pages know which port a radio is on)."""
    if tcibridge_chosen():
        settings = tcibridge_settings()
        device = tcibridge_device(settings.get("serial_port", ""))
        return dict(TCI_EMPTY, cat_device=device, cat_baud=settings.get("baud_rate"),
                    place=HAT_PLACES.get(device, "usb"))
    return served_radio("/run/link705-tci/serving", tab)


HAT_PLACES = {"/dev/ttySC0": "radio A", "/dev/ttySC1": "radio B"}
# TCIBridge (beta): the helper tcibridge installs it and writes the drop-in.
TCIBRIDGE_VERSION_RE = re.compile(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,3}-link705\.[0-9]{1,4}")
TCIBRIDGE_ARCHIVE_RE = re.compile(r"link705-tcibridge-.*-arm64\.tar\.gz")
TCIBRIDGE_ROOT = "/opt/link705-tcibridge"
TCIBRIDGE_DROPIN = "/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
TCIBRIDGE_RUNNING = "/run/link705-tci/tcibridge/config.json"
TCIBRIDGE_HAT = {"Digirig_Zero-Radio_A": "/dev/ttySC0", "Digirig_Zero-Radio_B": "/dev/ttySC1"}
# The folder TCIBridge lists the card's ports in (tcibridge-run fills it), and
# the port of its own page on this card (LINK705_TCIBRIDGE_PORT for the tests).
TCIBRIDGE_PORTS = "/run/link705-tci/ports"
try:
    TCIBRIDGE_WEB_PORT = int(os.environ.get("LINK705_TCIBRIDGE_PORT", "58080"))
except ValueError:
    TCIBRIDGE_WEB_PORT = 58080


def tcibridge_version(text):
    return text if isinstance(text, str) and TCIBRIDGE_VERSION_RE.fullmatch(text) else ""


def tcibridge_chosen():
    """The TCI unit starts TCIBridge: its drop-in is there, a plain file."""
    p = under_root(TCIBRIDGE_DROPIN)
    return os.path.isfile(p) and not os.path.islink(p)


def tcibridge_settings():
    """What the pages show of TCIBridge's settings: rig_name, serial_port and
    baud_rate, from the running config.json (in a folder of the user it runs
    as: no link followed, at most 4096 bytes). Only values of the shape
    radio-config accepts; {} without any."""
    full = under_root(TCIBRIDGE_RUNNING)
    if os.path.islink(os.path.dirname(full)):
        return {}
    try:
        data = json.loads(read_small(full, 4096) or "null")
    except ValueError:
        return {}
    if not isinstance(data, dict):
        return {}
    out = {}
    name, port, baud = data.get("rig_name"), data.get("serial_port"), data.get("baud_rate")
    if isinstance(name, str) and len(name) <= 100 and name.isprintable():
        out["rig_name"] = name
    if isinstance(port, str) and re.fullmatch(r"/[!-~]{0,254}", port):
        out["serial_port"] = port
    if type(baud) is int and 300 <= baud <= 4000000:
        out["baud_rate"] = baud
    return out


def tcibridge_device(port):
    """The device a serial_port of TCIBridge's settings means, as
    radio-config device gives it: a name in the folder "ports" is the
    hat's port or the port's stable name."""
    folder, _, name = port.rpartition("/")
    if name and folder.rpartition("/")[2] == "ports":
        return TCIBRIDGE_HAT.get(name, "/dev/serial/by-id/" + name)
    return port


def tcibridge():
    """TCIBridge (beta) on the card. installed: tci-bridge under
    /opt/link705-tcibridge/current and the card's own Hamlib (rigctl and
    rigctld) are executable files (tcibridge-run check means the same).
    version: the name current points at, pinned: the one this card's software
    names. chosen: the TCI unit starts it. fetch,
    fetch_reason, fetch_bytes, fetch_total: the install's progress, as for
    qFT8. rig, port: the radio set on its own page. present: something
    "tcibridge remove" would take away."""
    home = under_root(TCIBRIDGE_ROOT)
    current = os.path.join(home, "current")
    installed = all(os.path.isfile(p) and os.access(p, os.X_OK)
                    for p in (os.path.join(current, "tci-bridge"),
                              os.path.join(LIB, "hamlib/rigctl"), os.path.join(LIB, "hamlib/rigctld")))
    try:
        in_use = tcibridge_version(os.path.basename(os.readlink(current)))
    except OSError:
        in_use = ""
    word, reason = fetch_status("tcibridge-fetch.status", "link705-tcibridge-fetch.service", limit=4096)
    settings = tcibridge_settings()
    return {"installed": installed, "version": in_use,
            "pinned": tcibridge_version(first_line(read_text(
                under_root("/usr/local/share/link705/tcibridge.version")))),
            "chosen": tcibridge_chosen(), "fetch": word, "fetch_reason": reason,
            "fetch_bytes": fetch_bytes("/var/lib/link705/staging-tcibridge", TCIBRIDGE_ARCHIVE_RE),
            "fetch_total": fetch_total("tcibridge-fetch.size"),
            "rig": settings.get("rig_name", ""),
            "port": tcibridge_device(settings.get("serial_port", "")),
            "present": any(os.path.lexists(under_root(p))
                           for p in (TCIBRIDGE_ROOT, TCIBRIDGE_DROPIN))}


NO_TCIBRIDGE = {"installed": False, "version": "", "pinned": "", "chosen": False, "fetch": "",
                "fetch_reason": "", "fetch_bytes": None, "fetch_total": None, "rig": "", "port": "",
                "present": False}


# The Radio tab's "Rig Status". The program that holds a radio's CAT port (the
# TCI server, Varanny's rig control, Hamlib Streaming's launcher) keeps one word, connected or
# disconnected, in the file rig-status beside its launcher's serving file
# while it runs; TCIBridge says its own words on its own page.
RIG_STATUS_DIRS = (("tci", "/run/link705-tci"), ("varanny", "/run/link705-varanny"),
                   ("hamlib", "/run/link705-hamlib"))
NO_RIG_STATUS = {"text": "", "word": "", "name": "", "service": ""}


def tcibridge_running():
    """TCIBridge runs: the TCI unit starts it and its settings are in the
    unit's run folder."""
    full = under_root(TCIBRIDGE_RUNNING)
    return tcibridge_chosen() and not os.path.islink(os.path.dirname(full)) and os.path.isfile(full)


def tcibridge_status():
    """What TCIBridge's page says after "Rig Status: ", asked of the page on
    this card itself (/api/status): at most a second, at most 8192 bytes, a
    printable line of at most 200 characters. "" without such an answer."""
    data = b""
    try:
        with socket.create_connection(("127.0.0.1", TCIBRIDGE_WEB_PORT), timeout=1) as s:
            s.settimeout(1)
            s.sendall(b"GET /api/status HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n")
            while len(data) <= 8192:
                more = s.recv(8193 - len(data))
                if not more:
                    break
                data += more
    except OSError:
        pass                    # what came before a time-out is read as it is
    head, sep, body = data.partition(b"\r\n\r\n")
    if not sep or len(data) > 8192 or not re.match(rb"HTTP/1\.[01] 200[ \r]", head):
        return ""
    try:
        status = json.loads(body.decode("utf-8")).get("status")
    except (ValueError, AttributeError):
        return ""
    if not isinstance(status, str) or not 0 < len(status) <= 200 or not status.isprintable():
        return ""
    return status


def rig_status():
    """text: TCIBridge's own words when it runs and answers. Else word: what
    the program holding the radio last recorded, connected or disconnected,
    or "" (none runs, or it has recorded nothing yet); name: the radio's name
    in the serving file; service: tci, varanny or hamlib, the one that serves a radio
    or has a word (tci while TCIBridge runs), else ""."""
    if tcibridge_running():
        return dict(NO_RIG_STATUS, text=tcibridge_status(), service="tci")
    for service, folder in RIG_STATUS_DIRS:
        values = env_values("", read_small(under_root(folder + "/serving"), 4096) or "")
        word = (read_small(under_root(folder + "/rig-status"), 64) or "").strip()
        word = word if word in ("connected", "disconnected") else ""
        if word or (values.get("CAT_DRIVER", "") in ("lab599", "hamlib") and values.get("CAT_DEVICE")):
            name = "".join(c for c in values.get("TCI_DEVICE_NAME", "") if c.isprintable())[:100]
            return {"text": "", "word": word, "name": name, "service": service}
    return dict(NO_RIG_STATUS)


def served_radio(serving, tab):
    """The radio part of the report, from a serving file (tci-run's,
    varanny-run's or hamlib-run's, the same keys): the radio's name, port and baud rate, where
    it is, and whether one is served. Before that file is written (just
    switched on or saved) it is the saved radio of tab (radio_tab), when that
    can be served and its port is there."""
    # /run/link705-tci belongs to the user the server runs as: its file is
    # read with read_small (no link followed, nothing waited for, bounded). A
    # serving file that exists but cannot be read so, or names no radio (TCI is
    # waiting for one), means no radio.
    serving_path = under_root(serving)
    if os.path.lexists(serving_path):
        values = env_values("", read_small(serving_path, 4096) or "")
        name, device = values.get("TCI_DEVICE_NAME", ""), values.get("CAT_DEVICE", "")
        baud = plain_int(values.get("CAT_BAUD", ""))
        chosen = values.get("CAT_DRIVER", "") in ("lab599", "hamlib") and bool(device)
    elif tab["saved"] and not tab["problem"] and os.path.exists(under_root(tab["saved"].get("serial_port", ""))):
        saved = tab["saved"]
        name = saved.get("rig_name") or "Hamlib model %s" % saved.get("rig_model")
        device, baud, chosen = saved.get("serial_port", ""), saved.get("baud_rate"), True
    else:
        return dict(TCI_EMPTY)
    return {"name": name, "cat_device": device, "cat_baud": baud, "chosen": chosen,
            "place": HAT_PLACES.get(device, "usb")}


# A call sign: 3 to 7 letters and digits with at least one of each, an
# optional -1 to -15, and never N0CALL (what varanny-save accepts).
CALL_RE = re.compile(r"(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{3,7}(?:-(?:[1-9]|1[0-5]))?")
# The card name in the modem's name: 1 to 32 letters, digits or -.
MODEM_CARD_NAME_RE = re.compile(r"[A-Za-z0-9-]{1,32}")
VARANNY_PORTS = (("port", "VARANNY_PORT", 8273), ("vara_port", "VARA_PORT", 8300),
                 ("rig_port", "VARANNY_RIG_PORT", 4532), ("ui_port", "XARA_UI_PORT", 8085))


def port_number(word, default):
    n = plain_int(word.strip())
    return n if n is not None and 1 <= n <= 65535 else default


def varanny(tab):
    """call: VARANNY_CALL of /etc/link705/varanny.env when it is a call sign,
    else "". modem: the name RadioMail finds, "<card name> HF" (the bridge's
    name in effect; link705 when that is not 1 to 32 of A-Za-z0-9-). port,
    vara_port, rig_port, ui_port (XARA's web page): the settings' ports, the defaults when one is not a
    number. installed: varanny and xara are both executable. waiting: callsign
    or radio while varanny-run waits for it, else "". radio: the radio
    Varanny serves, as the tci part gives it (from its own serving file)."""
    values = env_values("/etc/link705/varanny.env")
    call = values.get("VARANNY_CALL", "").strip()
    name = bridge_name_set() or own_bridge_name()
    if not MODEM_CARD_NAME_RE.fullmatch(name):
        name = "link705"
    waiting = (read_small(under_root("/run/link705-varanny/waiting"), 64) or "").strip()
    return {"call": call if CALL_RE.fullmatch(call) and call.split("-")[0] != "N0CALL" else "",
            "modem": name + " HF",
            **{key: port_number(values.get(setting, ""), default)
               for key, setting, default in VARANNY_PORTS},
            "installed": all(os.access(under_root("/usr/local/bin/" + n), os.X_OK)
                             and os.path.isfile(under_root("/usr/local/bin/" + n))
                             for n in ("varanny", "xara")),
            "waiting": waiting if waiting in ("callsign", "radio") else "",
            "radio": served_radio("/run/link705-varanny/serving", tab)}


HAMLIB_VERSION_RE = re.compile(r"Hamlib ([0-9]{1,4}\.[0-9]{1,4})")
HAMLIB_VERSION_TIMEOUT = 2


def hamlib_number(word, high, default):
    """word as a whole number of 1 to high, else default. As hamlib-precheck
    takes it: with no more digits than high has."""
    n = int(word) if re.fullmatch(r"[0-9]{1,%d}" % len(str(high)), word) else 0
    return n if 1 <= n <= high else default


def ipv4_address(text):
    """text when it is an IPv4 address, else ""."""
    try:
        return str(ipaddress.IPv4Address(text))
    except ValueError:
        return ""


def hamlib(tab, mode):
    """Hamlib Streaming (Experimental). installed: the second Hamlib's rigctld
    is there, a plain executable file. version: its "<major>.<minor>", asked of
    the program only while the mode is on or failed, else "" (also without an
    answer). port, bind, max_tx: the settings of /etc/link705/hamlib.env, the
    defaults for what hamlib-precheck would refuse. tailscale: the Tailscale
    address rigctld listens on alone, as hamlib-run records it, while no
    address is set by hand; else "". radio: the radio it serves, as the tci
    part gives it (from its own serving file)."""
    text = read_text(under_root("/etc/link705/hamlib.env")) or ""

    def setting(key):
        # The key's last line, as hamlib-precheck and systemd read it: spaces
        # before the key and around the value and one pair of quotes dropped.
        v = (re.findall(r"^[^\S\n]*%s=(.*)$" % key, text, re.M) or [""])[-1].strip()
        return v[1:-1] if len(v) > 1 and v[0] == v[-1] and v[0] in "\"'" else v

    program = os.path.join(LIB, "hamlib-stream/rigctld")
    installed = os.path.isfile(program) and not os.path.islink(program) and os.access(program, os.X_OK)
    version = None
    if installed and mode in ("active", "failed"):
        said, status = run(program, "--version", timeout=HAMLIB_VERSION_TIMEOUT, code=True) or ("", 1)
        version = HAMLIB_VERSION_RE.search(said) if status == 0 else None
    given = (read_small(under_root("/run/link705-hamlib/bind"), 64) or "").strip()
    return {"installed": installed, "version": version.group(1) if version else "",
            "port": hamlib_number(setting("HAMLIB_PORT"), 65535, HAMLIB_EMPTY["port"]),
            "bind": ipv4_address(setting("HAMLIB_BIND")),
            "tailscale": "" if setting("HAMLIB_BIND") else ts_address(given),
            "max_tx": hamlib_number(setting("HAMLIB_MAX_TX_SECONDS"), 600, HAMLIB_EMPTY["max_tx"]),
            "radio": served_radio("/run/link705-hamlib/serving", tab)}


def radio(config, models):
    def string(key):
        v = config.get(key)
        return v if isinstance(v, str) else ""
    model = string("radio_model")
    baud = config.get("cat_baud")
    if not isinstance(baud, int) or isinstance(baud, bool):
        baud = next((m["default_baud"] for m in models if m["id"] == model), 9600)
    check = (read_text(under_root("/etc/link705/radio-check")) or "").rstrip("\n")
    if check not in ("answered", "no-answer"):
        check = ""
    # radio-save writes the bridge's settings first and config.json after: a
    # save cut short between the two leaves them disagreeing, and the radio's
    # return to receive would go to a port the page does not show.
    if string("cat_device"):
        env = bridge_settings()
        if (env.get("QFT8_CAT_DEVICE") != string("cat_device")
                or env.get("QFT8_CAT_BAUD") != str(baud)):
            check = "mismatch"
    return {"model": model, "cat_device": string("cat_device"), "cat_baud": baud,
            "gps_device": string("gps_device"), "check": check}


def short_label(name, serial_len=8):
    """A label of at most 40 characters: the product, then the first 8 characters
    of the serial number (by-id names end in _<serial>-ifNN...). A last word with
    no digit is not a serial number (the QRP Labs QMX+ names none): such a name
    is shown whole, cut at a word."""
    base = re.sub(r"-if\d+(-port\d+)?$", "", name)
    base = re.sub(r"^(usb|pci|platform)-", "", base)
    m = re.match(r"^(.*)_((?=[A-Za-z]*\d)[0-9A-Za-z]{8,})$", base) if name.startswith("usb-") else None
    if not m:
        if not name.startswith("usb-"):
            return base[:40]
        label = ""
        for w in base.replace("_", " ").split():
            nxt = (label + " " + w) if label else w
            if len(nxt) > 40:
                break
            label = nxt
        return label or base[:40]
    product, serial = m.group(1).replace("_", " "), m.group(2)[:serial_len]
    words = product.split()
    # Leave out the maker's name when the model word (letters and digits) follows it.
    for i, w in enumerate(words):
        if i and re.search(r"\d", w) and re.search(r"[A-Za-z]", w):
            words = words[i:]
            break
    tail = " …" + serial
    room = 40 - len(tail)
    label = ""
    for w in words:
        nxt = (label + " " + w) if label else w
        if len(nxt) > room:
            break
        label = nxt
    return (label or " ".join(words)[:room]) + tail


def device_of(path):
    """The device a port's path leads to, without the test root: what
    `gps devices` reports for a GPS on it."""
    real = os.path.realpath(path)
    return real[len(ROOT):] if ROOT and real.startswith(ROOT + "/") else real


def ports(config, tci=None, tab=NO_RADIO_TAB):
    result = []
    seen = set()
    for index, directory in enumerate(SERIAL_DIRS):
        try:
            names = sorted(os.listdir(directory))
        except OSError:
            continue
        for name in names:
            path = os.path.join(directory, name)
            real = os.path.realpath(path)
            # Later directories only add devices no earlier entry reaches.
            if index == 0 or real not in seen:
                result.append({"path": path, "label": short_label(name), "present": True,
                               "device": device_of(path)})
            seen.add(real)
    listed = {p["path"] for p in result}
    # The radios' saved ports, also while unplugged. Not config.json's old
    # gps_device: the GPS port is in gps.env since 1.3, and is no radio's.
    saved = [config.get("cat_device"), (tci or {}).get("cat_device"), tab["saved"].get("serial_port")]
    for v in saved:
        if not (isinstance(v, str) and v) or v in listed:
            continue
        real = os.path.realpath(v)
        if real in seen:
            continue
        result.append({"path": v, "label": short_label(os.path.basename(v)),
                       "present": os.path.exists(v), "device": device_of(v)})
        listed.add(v)
        seen.add(real)
    return result


def keyfile_unescape(v):
    return re.sub(r"\\(.)", lambda m: {"s": " ", "\\": "\\"}.get(m.group(1), m.group(0)), v)


def ap_settings():
    """The card's own network's name and password, from its keyfile."""
    name = password = ""
    for line in (read_text(under_root(AP_FILE)) or "").splitlines():
        if line.startswith("ssid=") and not name:
            value = line[5:]
            if re.fullmatch(r"(\d{1,3};)+", value) and all(int(n) < 256 for n in value.split(";") if n):
                name = bytes(int(n) for n in value.split(";") if n).decode("utf-8", "replace")
            else:
                name = keyfile_unescape(value)
        elif line.startswith("psk=") and not password:
            password = keyfile_unescape(line[4:])
    return name, password


def wifi_mode():
    """The switch on the Wi-Fi page: "client" when its file's first line says
    so, otherwise "ap" (the file missing too), as net-choose reads it."""
    first = (read_text(under_root(WIFI_MODE_FILE)) or "").split("\n", 1)[0]
    return "client" if first == "client" else "ap"


def unescape_terse(v):
    return re.sub(r"\\(.)", r"\1", v)


def network():
    ap_name, ap_password = ap_settings()
    net = {"on": "none", "name": "", "mode": wifi_mode(), "ap_name": ap_name, "ap_password": ap_password,
           "ap_default_password": ap_password == DEFAULT_AP_PASSWORD, "saved": [], "nearby": []}
    active = ""
    for line in (run("nmcli", "-t", "-f", "DEVICE,STATE,CON-UUID", "device") or "").splitlines():
        parts = line.split(":")
        if len(parts) == 3 and parts[0] == "wlan0" and parts[1].startswith("connected"):
            active = parts[2]
    saved = []
    for line in (run("nmcli", "-t", "-f", "TYPE,UUID", "connection", "show") or "").splitlines():
        kind, _, uuid = line.partition(":")
        if kind != "802-11-wireless" or uuid == AP_UUID or not UUID_RE.match(uuid):
            continue
        ssid = run("nmcli", "-g", "802-11-wireless.ssid", "connection", "show", "uuid", uuid)
        if ssid is None:
            continue
        saved.append({"id": uuid, "ssid": unescape_terse(ssid.rstrip("\n")), "active": uuid == active})
    net["saved"] = saved
    if active == AP_UUID:
        net["on"], net["name"] = "ap", ap_name
    elif active:
        net["on"] = "client"
        net["name"] = next((s["ssid"] for s in saved if s["active"]), "")
    # The list wifi scan saved (net-choose has it made just before the card
    # becomes its own network, and Scan again on the page): names as they
    # are, one per line, strongest first. Without it, NetworkManager's last
    # scan, in nmcli's escaped form.
    saved_scan = read_text(os.path.join(RUN, "nearby"))
    if saved_scan is not None:
        names = saved_scan.split("\n")
    else:
        listing = run("nmcli", "-t", "-f", "SSID", "device", "wifi", "list", "--rescan", "no") or ""
        names = [unescape_terse(line) for line in listing.splitlines()]
    nearby = []
    for ssid in names:
        if ssid.strip() and ssid != ap_name and ssid not in nearby:
            nearby.append(ssid)
    net["nearby"] = nearby[:20]
    net["mdns"] = safely(mdns_name, None)
    return net


# A qFT8 version: 1 to 4 groups of 1 to 4 digits joined by dots. Anything else
# is not one, and is reported as "". qft8-fetch means the same by it.
VERSION_RE = re.compile(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,3}")
VERSION_DIR_RE = re.compile(r"qFT8-v(.*)-linux-arm64")


def version(text):
    return text if isinstance(text, str) and VERSION_RE.fullmatch(text) else ""


def version_key(v):
    return tuple(int(g) for g in v.split("."))


def dir_version(name):
    """The version in the name of a version directory, qFT8-v<version>-linux-arm64."""
    m = VERSION_DIR_RE.fullmatch(name)
    return version(m.group(1)) if m else ""


def qft8_in_use():
    """The version /opt/qft8/current points at, from the path component
    qFT8-v<version>-linux-arm64 of the link; "" when unknown."""
    try:
        target = os.readlink(under_root("/opt/qft8/current"))
    except OSError:
        return ""
    if "\n" in target:
        return ""
    for part in target.split("/"):
        if VERSION_DIR_RE.fullmatch(part):
            return dir_version(part)
    return ""


def one_program(d):
    """Whether a version directory holds exactly one executable qFT8, at most
    one directory down, as install-qft8 finds it (links are not followed)."""
    count = 0
    for top in os.scandir(d):
        entries = [top]
        if top.is_dir(follow_symlinks=False):
            entries = list(os.scandir(top.path))
        for e in entries:
            if (e.name == "qFT8" and e.is_file(follow_symlinks=False)
                    and e.stat(follow_symlinks=False).st_mode & 0o100):
                count += 1
    return count == 1


def qft8_previous(in_use):
    """The version qft8-fetch back goes to: of the version directories other
    than the one in use, with exactly one executable qFT8, the newest."""
    root = under_root("/opt/qft8")
    found = []
    try:
        names = os.listdir(root)
    except OSError:
        return ""
    for name in names:
        v = dir_version(name)
        path = os.path.join(root, name)
        if not v or v == in_use or os.path.islink(path) or not os.path.isdir(path):
            continue
        try:
            if one_program(path):
                found.append(v)
        except OSError:
            continue
    return max(found, key=version_key) if found else ""


def first_line(text):
    return (text or "").split("\n")[0]


def fetch_latest(name="qft8-latest", limit=None, rule=None):
    """The latest version qft8-fetch check looked up (tailscale-latest for
    Tailscale), and how many seconds ago (None when it has never been looked
    up since the card started). With a limit, read with read_small. rule:
    what counts as a version (the qFT8 rule, version, when not given)."""
    path = os.path.join(RUN, name)
    try:
        age = max(0, int(time.time() - os.stat(path).st_mtime))
    except OSError:
        return "", None
    text = read_text(path) if limit is None else read_small(path, limit)
    return (rule or version)(first_line(text)), age


def qft8_unpacked(installed, in_use):
    """Whether qFT8 has unpacked the version in use of itself: a copy
    v<version>-<hex>-aarch64/ with the .extracted_ok file it makes when it has
    finished. False only for an installed qFT8 of a known version without one
    (a power cut during an update's first run); otherwise True, as qft8-fetch
    then does nothing about it. Nothing is read through a link."""
    if not installed or not in_use:
        return True
    home = under_root("/var/lib/qft8/.cache")
    cache = os.path.join(home, "qft8")
    if os.path.islink(home) or os.path.islink(cache):
        return True
    try:
        names = os.listdir(cache)
    except OSError:
        return False
    prefix = "v%s-" % in_use
    for name in names:
        d = os.path.join(cache, name)
        if (name.startswith(prefix) and not os.path.islink(d)
                and os.path.isfile(os.path.join(d, ".extracted_ok"))):
            return True
    return False


ARCHIVE_RE = re.compile(r"qFT8-v.*-linux-arm64\.tar\.gz")
SIZE_RE = re.compile(r"[0-9]{1,10}")


def fetch_bytes(staging="/var/lib/link705/staging", pattern=ARCHIVE_RE):
    """How much of the archive qft8-fetch has downloaded: the size of the one
    qFT8-v*-linux-arm64.tar.gz in the staging directory, a plain file. None
    when there is none, more than one, or it is not a plain file. For
    Tailscale: its staging directory and archive pattern."""
    staging = under_root(staging)
    try:
        names = [n for n in os.listdir(staging) if pattern.fullmatch(n)]
    except OSError:
        return None
    if len(names) != 1:
        return None
    try:
        st = os.lstat(os.path.join(staging, names[0]))
    except OSError:
        return None
    return st.st_size if stat.S_ISREG(st.st_mode) else None


def fetch_total(name="qft8-fetch.size"):
    """The archive's whole size, from the size file qft8-fetch writes before
    the download: 1 to 10 digits on one line. None when it is missing, not a
    plain file (a link is not followed), not such a number, or zero. Opened
    for reading only."""
    text = read_small(os.path.join(RUN, name), 64)
    if text is None:
        return None
    if text.endswith("\n"):
        text = text[:-1]
    if not SIZE_RE.fullmatch(text):
        return None
    return int(text) or None


def qft8_present():
    """Whether anything of qFT8 is on the card that qft8-fetch remove would
    take away, by remove's own test: /opt/qft8/current (even a dangling
    link), a qFT8-v*-linux-arm64 or *.new in /opt/qft8, or anything in qFT8's
    .cache or the staging directory (or either of those a link). Only looks."""
    qroot = under_root("/opt/qft8")
    if os.path.lexists(os.path.join(qroot, "current")):
        return True
    try:
        names = os.listdir(qroot)
    except OSError:
        names = []
    if any(re.fullmatch(r"qFT8-v.*-linux-arm64", n) or (n.endswith(".new") and not n.startswith("."))
           for n in names):
        return True
    for d in (under_root("/var/lib/qft8/.cache"), under_root("/var/lib/link705/staging")):
        if os.path.islink(d):
            return True
        try:
            if os.listdir(d):
                return True
        except OSError:
            pass
    return False


def fetch_status(name, unit=None, limit=None):
    """(word, reason) from a fetch helper's status file in RUN: the first word
    of its first line, and for failed the text after "failed:". With a unit,
    downloading, checking and installing count as failed (interrupted) when
    the unit is not running."""
    word, reason = "", ""
    path = os.path.join(RUN, name)
    text = read_text(path) if limit is None else read_small(path, limit)
    if text and text.strip():
        first = text.strip().splitlines()[0]
        word = first.split()[0].rstrip(":")
        if word == "failed":
            reason = first[len("failed"):].lstrip(":").strip()[:LIMIT]
        if unit and word in ("downloading", "checking", "installing"):
            state = (run("systemctl", "is-active", unit) or "").strip()
            if state not in ("active", "activating"):
                word, reason = "failed", "interrupted"
    return word, reason


def qft8():
    """installed: the program is an executable file and its first run has made
    the password file (a plain file). qft8-fetch means the same by it.
    unpacked: see qft8_unpacked. fetch_bytes and fetch_total: for the
    progress bar, see those. removing is believed as it stands, without asking
    the fetch unit: the removal runs as its own unit (link705-qft8-remove,
    started by qft8-fetch start-remove), and a removal that meets another
    action never leaves it standing."""
    exe = under_root("/opt/qft8/current/qFT8")
    pw = under_root("/var/lib/qft8/.qft8-bridge/password")
    installed = (os.path.isfile(exe) and os.access(exe, os.X_OK)
                 and os.path.isfile(pw) and not os.path.islink(pw))
    word, reason = fetch_status("qft8-fetch.status", "link705-qft8-fetch.service")
    in_use = qft8_in_use()
    latest, age = fetch_latest()
    return {"installed": installed, "fetch": word, "fetch_reason": reason,
            "version": in_use, "previous": qft8_previous(in_use),
            "tested": version(first_line(read_text(under_root("/usr/local/share/link705/qft8.version")))),
            "latest": latest, "latest_age": age, "unpacked": qft8_unpacked(installed, in_use),
            "fetch_bytes": fetch_bytes(), "fetch_total": fetch_total(),
            "present": qft8_present()}


CARD_VERSION_RE = re.compile(r"[A-Za-z0-9._+-]{1,24}")
# A release version, as update.sh's is_version: the qFT8 rule's numbers,
# with or without -beta<k> after them (k 1 to 99, no leading zero).
RELEASE_RE = re.compile(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,3}(?:-beta[1-9][0-9]?)?")
TAG_RE = re.compile(r"v([0-9]{1,4}(?:\.[0-9]{1,4}){0,3}(?:-beta[1-9][0-9]?)?)-build\.[0-9]{1,6}")
NOTES_LIMIT = 8192


def card_version():
    """The card's version, as the pages read it: the first line of
    /usr/local/share/link705/version when it is 1 to 24 of A-Z a-z 0-9 . - _ +,
    else "". Only a plain file is read."""
    text = read_small(under_root("/usr/local/share/link705/version"), 4096)
    first = first_line(text)
    return first if CARD_VERSION_RE.fullmatch(first) else ""


def padded(v):
    key = list(version_key(v))
    return key + [0] * (4 - len(key))


def release_version(text):
    return text if isinstance(text, str) and RELEASE_RE.fullmatch(text) else ""


def release_key(v):
    """The order of release versions: the numbers, then a release after its
    betas (a release is beta 100; 99 at most), then the beta number."""
    nums, _, beta = v.partition("-beta")
    return padded(nums) + [int(beta) if beta else 100]


def newer(release, card):
    """update.sh's is_newer: the release is after the card's version (what is
    before a +) in release_key's order, or the two are the same and the
    card's version has a +label. A card version that is not a release
    version is not older than anything."""
    base = card.split("+")[0]
    if not release_version(release) or not release_version(base):
        return False
    a, b = release_key(release), release_key(base)
    if a != b:
        return a > b
    return "+" in card


def update():
    """The update's part, for the Update tab. latest, tag and has_file come
    from update-latest's three lines (version, tag, file or nofile); a tag
    that does not fit the release rule, or a missing third line, gives ""
    and False. installer_card: no image-info, so update.sh refuses it.
    pending: the marker of an install cut short. switch: the Main page's
    Updates switch (update_switch). betas: the Update tab's Betas switch
    (update_betas)."""
    latest, age = fetch_latest("update-latest", rule=release_version)
    lines = (read_small(os.path.join(RUN, "update-latest"), 256) or "").split("\n")
    tag, has_file = "", False
    if latest:
        if len(lines) > 1 and TAG_RE.fullmatch(lines[1]):
            tag = lines[1]
        has_file = bool(tag) and len(lines) > 2 and lines[2] == "file"
    word, reason = fetch_status("update.status", "link705-update.service")
    mine = card_version()
    return {"version": mine, "latest": latest, "tag": tag, "has_file": has_file,
            "latest_age": age, "notes": read_small(os.path.join(RUN, "update-notes"), NOTES_LIMIT) or "",
            "newer": newer(latest, mine) if latest else False,
            "installer_card": not os.path.exists(under_root("/usr/local/share/link705/image-info")),
            "fetch": word, "fetch_reason": reason,
            "fetch_bytes": fetch_bytes("/var/lib/link705/staging-update", UPDATE_FILE_RE),
            "fetch_total": fetch_total("update.size"),
            "pending": os.path.lexists(under_root("/var/lib/link705/update-pending")),
            "switch": update_switch(), "betas": update_betas(mine)}


def update_betas(mine):
    """The Update tab's Betas switch, as update.sh's follows_betas reads it:
    /etc/link705/update-betas, a plain file whose first line is "on" or
    "off"; without one (or with anything else), on for a card on a beta and
    off for any other."""
    path = under_root("/etc/link705/update-betas")
    if plain_file(path):
        word = first_line(read_small(path, 64))
        if word in ("on", "off"):
            return word == "on"
    base = release_version((mine or "").split("+")[0])
    return "-beta" in base


def update_switch():
    """The Main page's Updates switch: on when /etc/link705/updates is a
    plain file whose first line is "on" (update.sh's switched_on); off
    without it, as on a fresh card."""
    path = under_root("/etc/link705/updates")
    return plain_file(path) and first_line(read_small(path, 64)) == "on"


UPDATE_FILE_RE = re.compile(r"link705-.*-update\.tar\.gz")


def plain_file(path):
    return os.path.isfile(path) and not os.path.islink(path)


def own_bridge_name():
    """The card's own name for the bridge: link705, the same on every card,
    as deploy/bridge-name-default.sh (bridge-name-default) prints it. A card whose
    QFT8_BRIDGE_NAME is empty or missing goes by it."""
    return "link705"


def bridge():
    """name: the name the bridge goes by: QFT8_BRIDGE_NAME (its last line
    counting, as for the bridge) when it holds one, otherwise the card's own
    (name_own). name_set: the key holds a name.
    has_password: qFT8's own password file or a password of one's own
    (bridge-password.env) is there, each a plain file. Neither is read.
    tx_volume: QFT8_TX_VOLUME, the level qFT8 itself asks for (the Sound
    page), as a number; None unless it is one qFT8 takes (1 to 100)."""
    own = own_bridge_name()
    name = bridge_name_set()
    volume = bridge_settings().get("QFT8_TX_VOLUME", "")
    tx_volume = int(volume) if re.fullmatch(r"[1-9][0-9]?|100", volume) else None
    has = (plain_file(under_root("/var/lib/qft8/.qft8-bridge/password"))
           or plain_file(under_root("/etc/link705/bridge-password.env")))
    return {"name": name or own, "name_own": own, "name_set": bool(name),
            "has_password": has, "tx_volume": tx_volume}


# The image's public login: image/link705-firstboot.sh writes
# /etc/link705/default-login (root only), "user=<name>" and "hash=<the
# shadow hash of the image's password as set then>". While that user's hash
# in /etc/shadow is still the same, the password is still the public one.
LOGIN_USER_RE = re.compile(r"[a-z_][a-z0-9_-]{0,31}")
LOGIN_HASH_RE = re.compile(r"[!-9;-~]{1,256}")  # printable ASCII but ":" and space
MARKER_LIMIT = 4096


def default_login():
    """The user whose password is still the image's public one, or None.
    Only a plain file of exactly one user= and one hash= line counts, and
    only when that user's shadow field is that hash, compared as strings in
    constant time. Neither file's content is ever printed or returned but
    the user's name."""
    marker = under_root("/etc/link705/default-login")
    if not plain_file(marker):
        return None
    try:
        with open(marker, "rb") as f:
            data = f.read(MARKER_LIMIT + 1)
    except OSError:
        return None
    if len(data) > MARKER_LIMIT:
        return None
    try:
        text = data.decode("ascii")
    except UnicodeDecodeError:
        return None
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    found = {}
    for line in lines:
        key, sep, value = line.partition("=")
        if not sep or key not in ("user", "hash") or key in found:
            return None
        found[key] = value
    user, want = found.get("user", ""), found.get("hash", "")
    if not LOGIN_USER_RE.fullmatch(user) or not LOGIN_HASH_RE.fullmatch(want):
        return None
    try:
        with open(under_root("/etc/shadow"), "rb") as f:
            for raw in f:
                if not raw.startswith(user.encode() + b":"):
                    continue
                field = raw.rstrip(b"\n").split(b":")
                have = field[1] if len(field) > 1 else b""
                if not have or have[:1] in (b"!", b"*"):
                    return None  # empty or locked: not the public password
                return user if hmac.compare_digest(have, want.encode()) else None
    except OSError:
        return None
    return None


# A card made from the image names the login its SSH page manages (SSH off
# until a password is generated there, once): /etc/link705/ssh-login, one
# line user=<name>. A card from an image before that one has default-login
# instead; its user= line counts too. As deploy/helpers/ssh-login.sh reads
# them.
SSH_LOGIN_MARKERS = ("/etc/link705/ssh-login", "/etc/link705/default-login")
NO_SSH_LOGIN = {"offered": False, "user": "", "on": False, "generated": False}


def has_own_password(user):
    """Whether the login has a password of its own: its field in /etc/shadow
    is neither empty nor locked (! or *), and it is not the public password of
    an older image. The helper generates none over it. An entry that cannot be
    read counts as none: the helper then says so itself. Nothing of the field
    is returned."""
    try:
        with open(under_root("/etc/shadow"), "rb") as f:
            for raw in f:
                if not raw.startswith(user.encode() + b":"):
                    continue
                field = raw.rstrip(b"\n").split(b":")
                have = field[1] if len(field) > 1 else b""
                if not have or have[:1] in (b"!", b"*"):
                    return False
                return default_login() != user
    except OSError:
        return False
    return False


def marker_user(path):
    """What follows user= on the first such line of a plain marker file, as
    it is; None without the file or the line."""
    marker = under_root(path)
    if not plain_file(marker):
        return None
    try:
        with open(marker, "rb") as f:
            text = f.read(MARKER_LIMIT).decode("ascii")
    except (OSError, UnicodeDecodeError):
        return None
    for line in text.split("\n"):
        if line.startswith("user="):
            return line[5:]
    return None


def ssh_login():
    """The SSH login box of the SSH page. offered: the card was made from
    the image, so its login is managed there; user: that login; on: SSH is
    running now (asked only on such a card); generated: the login has a
    password of its own, so none is generated again before a factory reset."""
    # The first marker that names anyone decides, as in the helper; a name no
    # login can have counts as no marker (the helper refuses it).
    user = next((u for u in map(marker_user, SSH_LOGIN_MARKERS) if u), None)
    if not user or not LOGIN_USER_RE.fullmatch(user):
        return dict(NO_SSH_LOGIN)
    on = (run("systemctl", "is-active", "ssh.service") or "").strip() == "active"
    return {"offered": True, "user": user, "on": on, "generated": has_own_password(user)}


# --- Tailscale -------------------------------------------------------------
# A Tailscale address is an IPv4 address in 100.64.0.0/10. Whatever the pages
# draw from Tailscale's answer is limited to the fields named here.
TS_NET = ipaddress.IPv4Network("100.64.0.0/10")
TS_DIR_RE = re.compile(r"tailscale_(.*)_arm64")
TS_ARCHIVE_RE = re.compile(r"tailscale_.*_arm64\.tgz")
TS_URL_RE = re.compile(r"https://login\.tailscale\.com/[A-Za-z0-9/_?=&.-]{1,200}")
DNS_LABEL = r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
DNS_NAME_RE = re.compile(DNS_LABEL + r"(?:\." + DNS_LABEL + r")*")
NAME_LIMIT = 64
_ts = []
_ts_dead = []     # [True] when the status call timed out or could not be run


def ts_address(text):
    """text when it is an IPv4 address in 100.64.0.0/10, else ""."""
    if not (isinstance(text, str) and text.isascii() and re.fullmatch(r"[0-9.]{7,15}", text)):
        return ""
    try:
        return text if ipaddress.IPv4Address(text) in TS_NET else ""
    except ValueError:
        return ""


def printable(text):
    """A name as drawn: printable characters only, at most NAME_LIMIT."""
    if not isinstance(text, str):
        return ""
    return "".join(c for c in text if c.isprintable())[:NAME_LIMIT]


# The network's name is its MagicDNS suffix, accepted only as a well-formed DNS
# name of at most 64 characters: the same rule as tailscale.sh's ts_status,
# which writes tailscale.network. Never CurrentTailnet.Name: for a personal
# account that is the owner's e-mail address, and the pages have no login.
DNS_RE = re.compile(r"[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*")


def dns_suffix(text):
    if isinstance(text, str) and len(text) <= NAME_LIMIT and DNS_RE.fullmatch(text):
        return text
    return ""


def ts_switch():
    return first_line(read_small(under_root("/etc/link705/tailscale"), 64)) == "on"


def ts_program():
    return under_root("/opt/tailscale/current/tailscale")


def ts_installed():
    """The directory /opt/tailscale/current holds executable plain files
    tailscale and tailscaled."""
    for name in ("tailscale", "tailscaled"):
        path = under_root("/opt/tailscale/current/" + name)
        try:
            st = os.lstat(path)
        except OSError:
            return False
        if not stat.S_ISREG(st.st_mode) or not os.access(path, os.X_OK):
            return False
    return True


def ts_version():
    """The version in the component tailscale_<version>_arm64 of the target of
    /opt/tailscale/current; "" when unknown."""
    try:
        target = os.readlink(under_root("/opt/tailscale/current"))
    except OSError:
        return ""
    for part in target.split("/"):
        m = TS_DIR_RE.fullmatch(part)
        if m:
            return version(m.group(1))
    return ""


def ts_answer():
    """Tailscale's own `status --json` as a dict, or None: asked once per run,
    and only while the switch is on and the program is installed. A hang, a
    missing program or anything but a JSON object is no answer. Whatever goes
    wrong, the no-answer is remembered: the program is not asked again."""
    if not _ts:
        answer = None
        if ts_switch() and ts_installed():
            out = run(ts_program(), "status", "--json", timeout=TIMEOUT)
            if out is None:
                _ts_dead.append(True)
            try:
                data = json.loads(out) if out else None
            except Exception:       # ValueError, and RecursionError on deep nesting
                data = None
            answer = data if isinstance(data, dict) else None
        _ts.append(answer)
    return _ts[0]


def sub(data, key):
    """data[key] when it is an object, else {}."""
    v = data.get(key) if isinstance(data, dict) else None
    return v if isinstance(v, dict) else {}


def checked_dns_name(dns):
    """dns without its last dot and in lower case when it is a string and a
    plausible host name (ASCII, DNS_NAME_RE, at most 253 characters); ""
    otherwise."""
    if not isinstance(dns, str):
        return ""
    dns = dns[:-1] if dns.endswith(".") else dns
    dns = dns.lower()
    return dns if len(dns) <= 253 and dns.isascii() and DNS_NAME_RE.fullmatch(dns) else ""


def ts_dns_name(me):
    """The card's full name in Tailscale: Self.DNSName checked as above, when
    it has at least two labels; "" otherwise."""
    dns = checked_dns_name(me.get("DNSName"))
    return dns if "." in dns else ""


def tailscale_hosts():
    """The card's names on the tailnet: Self.DNSName without its last dot, and
    its first label, in lower case, when each is a plausible host name."""
    dns = checked_dns_name(sub(ts_answer(), "Self").get("DNSName"))
    if not dns:
        return []
    names = [dns]
    label = dns.split(".")[0]
    if label != dns:
        names.append(label)
    return names


def ts_in_force():
    """The address tailscale-bind answers, "" for anything but exit 0 and one
    line that is a Tailscale address."""
    answer = run(os.path.join(LIB, "tailscale-bind"), code=True)
    if not answer or answer[1] != 0:
        return ""
    lines = answer[0].split("\n")
    if len(lines) == 2 and lines[1] == "":
        return ts_address(lines[0])
    return ""


# sshd's own second layer in the lock file, as tailscale lock-ssh writes it
# since the packet filter: logins refused from outside Tailscale.
SSH_SECOND_LAYER = ['Match Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"', "DenyUsers *"]


def ssh_only():
    """The address SSH is locked to: the first non-comment line of the lock
    file when it is exactly ListenAddress <Tailscale address> and the others
    are none (a lock from before the filter) or exactly sshd's second layer;
    "" otherwise."""
    text = read_small(under_root("/etc/ssh/sshd_config.d/10-link705-listen.conf"), 4096) or ""
    lines = [l.strip() for l in text.split("\n")]
    lines = [l for l in lines if l and not l.startswith("#")]
    if len(lines) not in (1, 3) or (len(lines) == 3 and lines[1:] != SSH_SECOND_LAYER):
        return ""
    words = lines[0].split()
    return ts_address(words[1]) if len(words) == 2 and words[0] == "ListenAddress" else ""


def bridge_bind():
    first = first_line(read_small(under_root("/run/qft8-bridge/bind"), 64))
    return first if first == "all" else ts_address(first)


# The lines tailscale.sh writes to tailscale-join.reason (its "why"); nothing else is ever shown.
JOIN_REASONS = (
    "SSH's lock could not be written",
    "SSH's configuration could not be checked",
    "the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address",
    "the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out",
)


def join_reason(switch, joined):
    """Why a join could not be completed: the file's first line when it is
    exactly one of the four known lines, "" otherwise and for a card that is
    switched off or already joined."""
    if not switch or joined:
        return ""
    text = read_small(os.path.join(RUN, "tailscale-join.reason"), 256) or ""
    line = text.split("\n")[0]
    return line if line in JOIN_REASONS else ""


KEY_EXPIRY_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}")


def ts_key_expiry(joined, state, me):
    """What the card sees of key expiry: "" for a card that has not joined or
    whose sign-in is no longer valid; the date the key runs out (YYYY-MM-DD)
    when Self.KeyExpiry is a time of the year 2000 or later; "off" when it is
    missing (or null, or a time before 2000) and the card is connected; ""
    for anything else."""
    if not joined or state == "invalid":
        return ""
    value = me.get("KeyExpiry")
    if (isinstance(value, str) and value.isascii() and len(value) <= 40
            and KEY_EXPIRY_RE.match(value)):
        if int(value[:4]) >= 2000:
            return value[:10]
        value = None
    if value is None and state == "connected":
        return "off"
    return ""


# The pages' port in the watcher's table (Task 18): 80, then " timeout",
# " expires", " }" or ",".
WEB_PORT_RE = re.compile(r"(?<![0-9])80(?: timeout| expires| \}|,)")


def ts_web_only(switch, joined):
    """Whether the pages answer through Tailscale only: the switch on, the
    card joined, and nft -n list table inet link705_web (as root, in time)
    exits 0 with a line that holds "tcp dport @closed" and "drop" and an
    elements line that holds the port 80. False for anything else; nft is
    not asked with the switch off or before the join."""
    if not switch or not joined:
        return False
    answer = run("nft", "-n", "list", "table", "inet", "link705_web", code=True)
    if not answer or answer[1] != 0:
        return False
    lines = answer[0].split("\n")
    rule = any("tcp dport @closed" in l and "drop" in l for l in lines)
    port = any("elements" in l and WEB_PORT_RE.search(l) for l in lines)
    return rule and port


def tailscale():
    """The Tailscale part. Everything shown is limited to the fields named in the brief; each field
    of Tailscale's answer counts on its own."""
    switch = ts_switch()
    installed = ts_installed()
    joined = os.path.exists(under_root("/etc/link705/tailscale.state"))
    answer = ts_answer()
    word, reason = fetch_status("tailscale-fetch.status", "link705-tailscale-fetch.service", 4096)
    if word == "removing":
        # Tailscale is not removed from the pages: a "removing" left by an
        # earlier build is no status (qFT8's own removing is read as before).
        word, reason = "", ""
    latest, age = fetch_latest("tailscale-latest", 64)
    me = sub(answer, "Self")
    backend = answer.get("BackendState") if answer else None
    if not switch:
        state = "off"
    elif not installed:
        state = "not-installed"
    elif first_line(read_small(os.path.join(RUN, "net"), 64)) != "client":
        state = "ap"
    elif backend == "NeedsLogin":
        state = "invalid" if joined else "needs-login"
    elif backend == "NeedsMachineAuth":
        state = "needs-approval"
    elif backend == "Running":
        state = "connected" if me.get("Online") is True else "offline"
    else:
        state = "starting"
    url = answer.get("AuthURL") if answer else None
    auth_url = url if (state == "needs-login" and isinstance(url, str) and url.isascii()
                       and TS_URL_RE.fullmatch(url)) else ""
    network = (dns_suffix(sub(answer, "CurrentTailnet").get("MagicDNSSuffix"))
               or dns_suffix(answer.get("MagicDNSSuffix") if answer else None))
    if not network:
        network = dns_suffix(first_line(read_small(under_root("/etc/link705/tailscale.network"), 1024)))
    # A status that hung is not followed by a second wait on tailscale-bind.
    forced = ts_in_force() if switch and not _ts_dead else ""
    ips = me.get("TailscaleIPs")
    address = forced or next((a for a in map(ts_address, ips if isinstance(ips, list) else []) if a), "")
    in_use = qft8_in_use()
    return {"switch": switch, "installed": installed, "version": ts_version(),
            "tested": version(first_line(read_small(under_root("/usr/local/share/link705/tailscale.version"), 64))),
            "latest": latest, "latest_age": age, "fetch": word, "fetch_reason": reason,
            "fetch_bytes": fetch_bytes("/var/lib/link705/staging-tailscale", TS_ARCHIVE_RE),
            "fetch_total": fetch_total("tailscale-fetch.size"),
            "joined": joined, "state": state, "auth_url": auth_url,
            "network": network, "name": printable(me.get("HostName")), "address": address,
            "in_force": bool(forced), "bridge_bind": bridge_bind(), "ssh_only": ssh_only(),
            "qft8_binds": bool(in_use) and version_key(in_use) >= (3, 45),
            "join_reason": join_reason(switch, joined),
            "key_expiry": ts_key_expiry(joined, state, me), "dns_name": ts_dns_name(me),
            "web_only": ts_web_only(switch, joined)}


NO_TAILSCALE = {"switch": False, "installed": False, "version": "", "tested": "", "latest": "",
                "latest_age": None, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                "fetch_total": None, "joined": False, "state": "off", "auth_url": "", "network": "",
                "name": "", "address": "", "in_force": False, "bridge_bind": "", "ssh_only": "",
                "qft8_binds": False, "join_reason": "", "key_expiry": "", "dns_name": "",
                "web_only": False}

# ---- GPS and the time server ---------------------------------------------
GPSD_ADDR = ("127.0.0.1", 2947)
GPSD_TIMEOUT = 1.5
CHRONYC_TIMEOUT = 2
GPS_KINDS = ("ublox", "qmx", "chosen", "i2c")
NO_TRACKING = {"synced": False}
NO_GPS = {"switch": False, "answered": False, "sources": [], "best": None, "grid": "",
          "lat": None, "lon": None, "port": "", "boot_ready": False, "radio_ports": []}


def gpsd_addr():
    try:
        return (GPSD_ADDR[0], int(os.environ["LINK705_GPSD_PORT"]))
    except (KeyError, ValueError):
        return GPSD_ADDR


def gpsd_report(addr=None, timeout=GPSD_TIMEOUT):
    """What gpsd says about each device it has: {"devices": [{"path", "tpv",
    "sky"}], "answered": bool}. One hard deadline for the whole exchange; a
    refused, silent, garbling or early-closing peer gives no devices."""
    none = {"devices": [], "answered": False}
    deadline = time.monotonic() + timeout
    sock = None
    try:
        sock = socket.create_connection(addr or gpsd_addr(), timeout=timeout)
        sock.settimeout(max(0.01, deadline - time.monotonic()))
        sock.sendall(b'?WATCH={"enable":true,"json":true};\n?POLL;\n')
        buf = b""
        while len(buf) < 1000000:
            left = deadline - time.monotonic()
            if left <= 0:
                return none
            sock.settimeout(left)
            chunk = sock.recv(65536)
            if not chunk:
                return none
            buf += chunk
            lines = buf.split(b"\n")
            buf = lines.pop()
            for line in lines:
                try:
                    obj = json.loads(line.decode("utf-8", "replace"))
                except ValueError:
                    continue
                if isinstance(obj, dict) and obj.get("class") == "POLL":
                    return {"devices": poll_devices(obj), "answered": True}
        return none
    except Exception:
        return none
    finally:
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass


def poll_devices(poll):
    """Merge the tpv and sky entries of a POLL object by device path."""
    devices = {}
    for key in ("tpv", "sky"):
        entries = poll.get(key)
        for e in entries if isinstance(entries, list) else []:
            if isinstance(e, dict) and isinstance(e.get("device"), str):
                d = devices.setdefault(e["device"], {"path": e["device"], "tpv": {}, "sky": {}})
                d[key] = e
    return list(devices.values())


def sat_count(source):
    for key in ("sats", "uSat"):
        if isinstance(source.get(key), int) and not isinstance(source.get(key), bool):
            return source[key]
    sats = source.get("satellites")
    if isinstance(sats, list):
        return sum(1 for x in sats if isinstance(x, dict) and x.get("used"))
    return 0


def best_fix(sources):
    """The source with the best fix: 3D, then 2D, then the most satellites
    used, then the earlier one. None when no source has a fix."""
    best, rank = None, None
    for src in sources:
        mode = src.get("mode")
        if not isinstance(mode, int) or isinstance(mode, bool) or mode < 2:
            continue
        r = (mode, sat_count(src))
        if rank is None or r > rank:
            best, rank = src, r
    return best


def chrony_tracking():
    """refid, stratum, offset (seconds) and synced, from chronyc -c tracking.
    chrony reports an unsynchronised clock as stratum 0 (reference 00000000),
    so synced is 0 < stratum < 16."""
    out = run("chronyc", "-c", "tracking", timeout=CHRONYC_TIMEOUT)
    try:
        f = out.strip().split("\n")[0].split(",")
        stratum = int(f[2])
        offset = float(f[4])
        if not math.isfinite(offset):
            raise ValueError("not finite")
        return {"refid": f[1] or f[0], "stratum": stratum, "offset": offset, "synced": 0 < stratum < 16}
    except (AttributeError, IndexError, ValueError):
        return dict(NO_TRACKING)


def boot_ready():
    """The boot settings GPS needs have taken effect: /dev/pps0 and I2C bus 3
    (/dev/i2c-3) exist. The Pi's serial port is no GPS source, so its console
    does not matter."""
    return os.path.exists(under_root("/dev/pps0")) and os.path.exists(under_root("/dev/i2c-3"))


def gps_port():
    for line in (read_small(under_root("/etc/link705/gps.env"), 4096) or "").split("\n"):
        if line.startswith("GPS_PORT="):
            value = line[len("GPS_PORT="):].strip().strip("'\"")
            return value if len(value) <= 256 and value.isprintable() else ""
    return ""


def gps_sources():
    out = run(os.path.join(LIB, "gps"), "devices", timeout=TIMEOUT)
    sources = []
    for line in (out or "").split("\n"):
        f = line.split("\t", 2)
        if len(f) == 3 and f[0] in GPS_KINDS and f[1]:
            sources.append({"kind": f[0], "path": f[1], "label": printable(f[2])})
    return sources


def radio_ports(config, tci, tab):
    """Every radio's saved port (config.json, the Radio tab's, the bridge's
    settings) and the port the TCI server is on, as saved and as the device it
    leads to. The GPS tab offers none of them;
    `gps port` refuses them too."""
    out = []
    bridge_port = bridge_settings().get("QFT8_CAT_DEVICE", "").strip().strip("'\"")
    for v in (config.get("cat_device"), (tci or {}).get("cat_device"),
              tab["saved"].get("serial_port"), bridge_port):
        if isinstance(v, str) and v:
            for x in (v, device_of(v)):
                if x not in out:
                    out.append(x)
    return out


def gps(config=None, tci=None, tab=NO_RADIO_TAB):
    out = dict(NO_GPS)
    out["sources"] = []
    out["radio_ports"] = safely(radio_ports, [], config or {}, tci or {}, tab)
    out["boot_ready"] = boot_ready()
    out["port"] = gps_port()
    if first_line(read_small(under_root("/etc/link705/gps"), 64)) != "on":
        return out
    out["switch"] = True
    listed = gps_sources()
    report = gpsd_report()
    out["answered"] = report["answered"]
    seen = {d["path"]: d for d in report["devices"]}
    fixes = {}
    for src in listed:
        d = seen.get(src["path"])
        tpv, sky = (d["tpv"], d["sky"]) if d else ({}, {})
        mode = tpv.get("mode") if isinstance(tpv.get("mode"), int) else 0
        sats = sat_count({"uSat": sky.get("uSat"), "satellites": sky.get("satellites")})
        src.update(mode=mode, sats=sats,
                   state="no-data" if d is None else ("fix" if mode >= 2 else "no-signal"))
        fixes[src["path"]] = tpv
    out["sources"] = listed
    out["best"] = best_fix(listed)
    if out["best"]:
        tpv = fixes[out["best"]["path"]]
        for key in ("lat", "lon"):
            v = tpv.get(key)
            out[key] = v if isinstance(v, (int, float)) and not isinstance(v, bool) else None
    return out


def timeserver():
    return {"switch": first_line(read_small(under_root("/etc/link705/timeserver"), 64)) == "on",
            "tracking": chrony_tracking()}


NO_UPDATE = {"version": "", "latest": "", "tag": "", "has_file": False, "latest_age": None,
             "notes": "", "newer": False, "installer_card": False, "fetch": "", "fetch_reason": "",
             "fetch_bytes": None, "fetch_total": None, "pending": False, "switch": False,
             "betas": False}


def safely(fn, empty, *args):
    try:
        return fn(*args)
    except Exception:
        return empty


def main():
    if sys.argv[1:] == ["--rig-status"]:
        print(json.dumps({"rig_status": safely(rig_status, dict(NO_RIG_STATUS))}))
        return
    clear = "--clear-failed" in sys.argv[1:]
    config = safely(load_config, {})
    models = safely(load_models, [])
    tab = safely(radio_tab, dict(NO_RADIO_TAB))
    tci = safely(tci_settings, TCI_EMPTY, tab)
    own = safely(own_bridge_name, "link705")
    words = safely(modes, {"bridge": "inactive", "emulator": "inactive", "tci": "inactive",
                           "varanny": "inactive", "hamlib": "inactive", "bridge_error": "",
                           "emulator_error": "", "tci_error": "", "varanny_error": "",
                           "hamlib_error": ""}, clear)
    state = {
        "card": safely(card_state, "rw"),
        "hosts": safely(hosts, []),
        "radio": safely(radio, {"model": "", "cat_device": "", "cat_baud": 9600,
                                "gps_device": "", "check": ""}, config, models),
        "models": models,
        "ports": safely(ports, [], config, tci, tab),
        "modes": words,
        "tci": tci,
        "radio_tab": tab,
        "varanny": safely(varanny, dict(VARANNY_EMPTY), tab),
        "hamlib": safely(hamlib, dict(HAMLIB_EMPTY), tab, words["hamlib"]),
        "bridge": safely(bridge, {"name": own, "name_own": own, "name_set": False,
                                  "has_password": False, "tx_volume": None}),
        "qft8": safely(qft8, {"installed": False, "fetch": "", "fetch_reason": "", "version": "",
                              "previous": "", "tested": "", "latest": "", "latest_age": None,
                              "unpacked": True, "fetch_bytes": None, "fetch_total": None,
                              "present": False}),
        "default_login": False,
        "default_login_user": None,
        "ssh": safely(ssh_login, dict(NO_SSH_LOGIN)),
        "network": safely(network, {"on": "none", "name": "", "mode": "ap", "ap_name": "", "ap_password": "",
                                    "ap_default_password": False, "saved": [], "nearby": [],
                                    "mdns": None}),
    }
    state["tcibridge"] = safely(tcibridge, dict(NO_TCIBRIDGE))
    state["rig_status"] = safely(rig_status, dict(NO_RIG_STATUS))
    state["update"] = safely(update, dict(NO_UPDATE))
    state["tailscale"] = safely(tailscale, dict(NO_TAILSCALE))
    state["gps"] = safely(gps, dict(NO_GPS, sources=[], radio_ports=[]), config, tci, tab)
    state["timeserver"] = safely(timeserver, {"switch": False, "tracking": dict(NO_TRACKING)})
    login_user = safely(default_login, None)
    state["default_login"] = login_user is not None
    state["default_login_user"] = login_user
    print(json.dumps(state))


if __name__ == "__main__":
    main()
