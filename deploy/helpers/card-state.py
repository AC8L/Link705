#!/usr/bin/python3 -I
"""card-state [--clear-failed]: everything the web pages show, as one JSON object.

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
import json
import os
import re
import signal
import stat
import subprocess
import sys
import time

ROOT = os.environ.get("LINK705_ROOT", "")
RUN = os.environ.get("LINK705_RUN", "/run/link705")
SERIAL_DIRS = os.environ.get("LINK705_SERIAL_DIRS",
                             "/dev/serial/by-id /dev/serial/by-path").split()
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


def run(*argv, timeout=TIMEOUT):
    """The standard output of a command, or None if it cannot be had. The
    exit status does not matter (systemctl is-active exits 3 for inactive)."""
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
    return out.decode("utf-8", "replace")


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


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
    for key, unit in (("bridge", "qft8-bridge"), ("emulator", "link705d")):
        state, systemd_failed = unit_state(unit)
        error = ""
        if state == "failed":
            lines = (run("journalctl", "-u", unit, "-n", "5", "-o", "cat", "--no-pager") or "").splitlines()
            error = "\n".join(l for l in lines if "password" not in l.lower()).strip()[:LIMIT]
            if clear_failed and systemd_failed:
                run("systemctl", "reset-failed", unit)
        out[key] = state
        out[key + "_error"] = error
    return {"bridge": out["bridge"], "emulator": out["emulator"],
            "bridge_error": out["bridge_error"], "emulator_error": out["emulator_error"]}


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
    of the serial number (by-id names end in _<serial>-ifNN...)."""
    base = re.sub(r"-if\d+(-port\d+)?$", "", name)
    base = re.sub(r"^(usb|pci|platform)-", "", base)
    m = re.match(r"^(.*)_([0-9A-Za-z]{8,})$", base) if name.startswith("usb-") else None
    if not m:
        return base[:40]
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


def ports(config):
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
                result.append({"path": path, "label": short_label(name), "present": True})
            seen.add(real)
    listed = {p["path"] for p in result}
    for key in ("cat_device", "gps_device"):
        v = config.get(key)
        if not (isinstance(v, str) and v) or v in listed:
            continue
        real = os.path.realpath(v)
        if real in seen:
            continue
        result.append({"path": v, "label": short_label(os.path.basename(v)),
                       "present": os.path.exists(v)})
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


def qft8_latest():
    """The latest version qft8-fetch check looked up, and how many seconds ago
    (None when it has never been looked up since the card started)."""
    path = os.path.join(RUN, "qft8-latest")
    try:
        age = max(0, int(time.time() - os.stat(path).st_mtime))
    except OSError:
        return "", None
    return version(first_line(read_text(path))), age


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


def fetch_bytes():
    """How much of the archive qft8-fetch has downloaded: the size of the one
    qFT8-v*-linux-arm64.tar.gz in the staging directory, a plain file. None
    when there is none, more than one, or it is not a plain file."""
    staging = under_root("/var/lib/link705/staging")
    try:
        names = [n for n in os.listdir(staging) if ARCHIVE_RE.fullmatch(n)]
    except OSError:
        return None
    if len(names) != 1:
        return None
    try:
        st = os.lstat(os.path.join(staging, names[0]))
    except OSError:
        return None
    return st.st_size if stat.S_ISREG(st.st_mode) else None


def fetch_total():
    """The archive's whole size, from the size file qft8-fetch writes before
    the download: 1 to 10 digits on one line. None when it is missing, not a
    plain file (a link is not followed), not such a number, or zero. Opened
    for reading only."""
    try:
        fd = os.open(os.path.join(RUN, "qft8-fetch.size"), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        data = os.read(fd, 64)
    except OSError:
        return None
    finally:
        os.close(fd)
    text = data.decode("ascii", "replace")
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
    word, reason = "", ""
    text = read_text(os.path.join(RUN, "qft8-fetch.status"))
    if text and text.strip():
        first = text.strip().splitlines()[0]
        word = first.split()[0].rstrip(":")
        if word == "failed":
            reason = first[len("failed"):].lstrip(":").strip()[:LIMIT]
        if word in ("downloading", "checking", "installing"):
            state = (run("systemctl", "is-active", "link705-qft8-fetch.service") or "").strip()
            if state not in ("active", "activating"):
                word, reason = "failed", "interrupted"
    in_use = qft8_in_use()
    latest, age = qft8_latest()
    return {"installed": installed, "fetch": word, "fetch_reason": reason,
            "version": in_use, "previous": qft8_previous(in_use),
            "tested": version(first_line(read_text(under_root("/usr/local/share/link705/qft8.version")))),
            "latest": latest, "latest_age": age, "unpacked": qft8_unpacked(installed, in_use),
            "fetch_bytes": fetch_bytes(), "fetch_total": fetch_total(),
            "present": qft8_present()}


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


# A card made from the image names the login its Main page manages (SSH off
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
    """The SSH login box of the Main page. offered: the card was made from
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


def safely(fn, empty, *args):
    try:
        return fn(*args)
    except Exception:
        return empty


def main():
    clear = "--clear-failed" in sys.argv[1:]
    config = safely(load_config, {})
    models = safely(load_models, [])
    own = safely(own_bridge_name, "link705")
    state = {
        "card": safely(card_state, "rw"),
        "hosts": safely(hosts, []),
        "radio": safely(radio, {"model": "", "cat_device": "", "cat_baud": 9600,
                                "gps_device": "", "check": ""}, config, models),
        "models": models,
        "ports": safely(ports, [], config),
        "modes": safely(modes, {"bridge": "inactive", "emulator": "inactive",
                                "bridge_error": "", "emulator_error": ""}, clear),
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
    login_user = safely(default_login, None)
    state["default_login"] = login_user is not None
    state["default_login_user"] = login_user
    print(json.dumps(state))


if __name__ == "__main__":
    main()
