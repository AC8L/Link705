"""The card's web pages. Served by waitress as link705-web.service:

    waitress-serve --listen=*:80 --call link705web.app:create_app

The program only collects choices. Everything that needs root is done by a
helper (see card.py). There is no login: anyone on the card's network may use
the pages, as on DigiPi. Two checks stand in front of every request:

- the Host header must name the card (one of the state's "hosts"), so that a
  page elsewhere cannot reach these pages through a name of its own;
- a POST must come from these pages: the host of its Origin (or of its
  Referer when there is no Origin) must be the Host it was sent to.

Every page is drawn from one reading of the card's state, made before the
request is handled and read again after an action that may have changed it.
"""
import json
import os
import re
import secrets
import stat
import threading
import time
from urllib.parse import urlsplit

from flask import Flask, Response, abort, g, redirect, render_template, request

from .card import TIMED_OUT, Card, CardError, Refused
from .grid import maidenhead

MODES = ("bridge", "emulator", "tci", "varanny", "standby")
FETCH_BUSY = ("downloading", "checking", "installing", "removing")

STILL_WORKING = "The card is still working on it. Look again in a minute."
NO_QFT8 = "qFT8 is not installed yet: install it on the qFT8 page."
INSTALLING = "qFT8 is being installed. Wait until it is done."
REMOVING = "qFT8 is being removed. Wait until it is done."
NOT_INSTALLED = "qFT8 is not installed."
RESET_HINT = "Type RESET, in capital letters, to confirm."
TCI_PORT = 40001
TCI_OFF = "TCI is off: switch it on on the Main page."
VARANNY_OFF = "Varanny is off: switch it on on the Main page."
VARANNY_MISSING = "Varanny is not on this card: update the card"
NOT_A_CALL = "That is not a callsign."
# A callsign as varanny-save takes it (and card-state reports it): 3 to 7
# letters and digits with at least one of each, an optional -1 to -15, never
# N0CALL. The page checks the trimmed field in capitals; the helper is handed
# it as typed and stores it in capitals.
CALL_RE = re.compile(r"(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{3,7}(?:-(?:[1-9]|1[0-5]))?")
TCI_PLACES = {"usb": "USB", "radio A": "Digirig Zero · Radio A", "radio B": "Digirig Zero · Radio B"}
# How a port was decided, in the found list. "answered" and "no answer" are
# the detection's own words, and a line's detail (what it answered) follows.
TCI_HOWS = {"usb-name": "recognised by its USB name", "answered": "answered",
            "kept": "kept from before", "no answer": "no answer",
            "gps": "a GPS, left alone", "busy": "in use by another program",
            "could not open": "could not be opened", "unknown radio": "answered, but not a radio it knows",
            "no sound card": "no sound card found next to it",
            "name not usable": "its name cannot be used"}
RESETTING = ('In about a minute it comes up as its own network "Link-705" with the password '
             '"abcdefgh". Join it and open http://10.42.0.1.')
# The line tailscale reset prints when the card could not sign out (no internet,
# or tailscaled not running); the factory reset passes it on. Only this fixed
# line is matched, and only the page's own sentence is drawn.
NO_SIGN_OUT_LINE = "could not sign out: remove this card in Tailscale's console"
NO_SIGN_OUT_SAID = ("The card could not sign out of Tailscale: remove it from your network in "
                    "Tailscale's console.")
# The fixed line the factory reset prints when fstrim could not drop the SD
# card's unused space; matched the same way, and only the page's sentence drawn.
FREE_SPACE_LINE = ("factory-reset: unused space not dropped: old contents may still be found on the "
                   "SD card with tools")
FREE_SPACE_SAID = ("The card could not clear its unused space: before giving the card to someone "
                   "else, flash it again.")
NOT_BUILT = "The IC-705 Emulator is not built yet."
HIDDEN = "This page comes back with the IC-705 emulator."
WRONG_METHOD = "That cannot be done on this address."

SOUND_UNREADABLE = "The sound devices could not be read."
SOUND_CHANGED = "The sound devices have changed since the page was drawn. Look again."
BAD_LEVEL = "A level is a whole number from 0 to 100."
BAD_TX_LEVEL = "qFT8's transmit level is a whole number from 1 to 100."
# What a level and qFT8's own transmit level may be, as typed: plain digits.
LEVEL_RE = re.compile(r"0|[1-9][0-9]?|100")
TX_LEVEL_RE = re.compile(r"[1-9][0-9]?|100")
# A control's parts on the Sound page, in the order its lines are sent:
# (key in `sound list`, field name, what the helper is told).
SOUND_PARTS = (("playback", "playback", "playback"), ("capture", "capture", "capture"),
               ("playback_switch", "pswitch", "playback-switch"),
               ("capture_switch", "cswitch", "capture-switch"))

# The qFT8 page looks the latest release up when it is opened and the answer
# it has is older than this many seconds, or this many when there is none.
LATEST_FRESH = 900
LATEST_RETRY = 60
# A name for the bridge, as the bridge-name helper takes it (empty: the
# card's own): what a host name allows, since the card's address is to
# follow it. And what is said of one that is not.
BRIDGE_NAME_RE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,30}[A-Za-z0-9])?")
BAD_BRIDGE_NAME = ("bridge-name: a name is 1 to 32 letters, digits or - and starts and ends with a "
                   "letter or a digit")

# A qFT8 version, as qft8-fetch and card-state mean it.
VERSION_RE = re.compile(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,3}")

# The strip at the bottom of every page: the card's version, the owner's
# callsign and the year. The year is fixed text: the card's clock is wrong
# after every start until it has fetched the time.
CALLSIGN = "AC8L"
COPYRIGHT_YEAR = "2026"
CARD_VERSION_FILE = "/usr/local/share/link705/version"
# The card's version, as the VERSION file's first line may give it (not a
# qFT8 version: that is VERSION_RE above).
CARD_VERSION_RE = re.compile(r"[A-Za-z0-9._+-]{1,24}")


def read_card_version(path):
    """The card's version: the file's first line, when it is 1 to 24 of
    A-Z a-z 0-9 . - _ +; otherwise, or with no file, "". Only a regular file
    is read: it is opened without waiting (a FIFO there must not hold up the
    program's start) and checked before it is read. Never fails."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        return ""
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return ""
        first = os.read(fd, 4096).split(b"\n")[0].decode("ascii")
    except (OSError, ValueError):
        return ""
    finally:
        os.close(fd)
    return first if CARD_VERSION_RE.fullmatch(first) else ""


HEADERS = {
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "same-origin",
    "Content-Security-Policy": "default-src 'self'",
}

# A form's answer is never the result of a form in the browser's history: a
# reload, Back or a restored tab would send that form again (on 2026-12-19 it
# switched GPS off on a card nobody had touched). The answer is kept here and
# the form is answered with 303 See Other to /shown/<token>, which hands it
# out once; that address loaded again leads to the form's own page. Pages that
# show a password stay the form's own answer (a password is never in an
# address, a cookie or a redirect); the bridge password's New and Set take a
# one-time token instead, so that a resent form changes nothing.
KEEP_S = 60            # an answer not fetched by then is gone
USED_S = 15 * 60       # a used address leads to its form's page this long
KEPT_MAX = 64
ONCE_S = 60 * 60       # a bridge password token is good this long
ONCE_MAX = 512
STALE_FORM = "This page was out of date: nothing was changed. Try again."
now = time.monotonic

# The page a form's address belongs to: where its address leads when loaded
# by the browser (a GET), and where a used /shown/ address leads.
FORM_PAGES = (("/wifi/", "/wifi"), ("/sound/", "/sound"),
              ("/qft8/", "/qft8"), ("/update/switch", "/"), ("/update/", "/update"),
              ("/initialize/", "/initialize"), ("/tci/", "/tci"), ("/varanny/", "/varanny"),
              ("/tailscale/switch", "/"), ("/tailscale/", "/tailscale"),
              ("/gps/switch", "/"), ("/timeserver/switch", "/"), ("/gps/", "/gps"),
              ("/bridge-name", "/"), ("/ssh", "/ssh"))


def form_page(path):
    """The page of the form at path: "/" when no other is its own."""
    for prefix, page in FORM_PAGES:
        if path.startswith(prefix):
            return page
    return "/"


def host_name(value):
    """A host name without its port, in lower case: "Link705.local:80" is
    "link705.local", "[fe80::1]:80" is "fe80::1"."""
    value = (value or "").strip().lower()
    if value.startswith("["):
        return value[1:value.find("]")] if "]" in value else ""
    if value.count(":") == 1:
        value = value.split(":")[0]
    return value


def origin_host(value):
    """The host name of an Origin or Referer, or "" if it has none."""
    try:
        return urlsplit(value or "").hostname or ""
    except ValueError:
        return ""


def model_of(state):
    model = state["radio"].get("model", "")
    return next((m for m in state.get("models", []) if m.get("id") == model), None)


# What a mode's state is called, on its row and in the line under the title.
STATE_WORDS = {"active": "is On", "failed": "has failed"}


def mode_state(word):
    """A mode's state as its row shows it: "on", "off" or "failed"."""
    return {"active": "on", "failed": "failed"}.get(word, "off")


def state_words(who, word):
    """ "Bridge is On", "Bridge is Off", "Bridge has failed" (or the same of the
    emulator) for a mode's word."""
    return "%s %s" % (who, STATE_WORDS.get(word, "is Off"))


def shown_modes(state, with_emulator):
    """The modes' words as the pages say them, on the rows and in the line
    under the title alike: while qFT8 is not installed the bridge is off,
    whatever its unit says (the row's hint says why); the emulator is off
    while it is not shown."""
    modes = state.get("modes", {})
    bridge = modes.get("bridge", "inactive") if state.get("qft8", {}).get("installed") else "inactive"
    emulator = modes.get("emulator", "inactive") if with_emulator else "inactive"
    return {"bridge": bridge, "emulator": emulator, "tci": modes.get("tci", "inactive"),
            "varanny": modes.get("varanny", "inactive")}


def running_line(state, with_emulator):
    """The state part of the line under the title: the bridge's, or the
    emulator's, TCI's or Varanny's when it is the one running (or failed
    while the bridge is off)."""
    shown = shown_modes(state, with_emulator)
    named = (("Bridge", shown["bridge"]), ("Emulator", shown["emulator"]), ("TCI", shown["tci"]),
             ("Varanny", shown["varanny"]))
    for word in ("active", "failed"):
        for who, w in named:
            if w == word:
                return state_words(who, w)
    return state_words("Bridge", "inactive")


IPV4_RE = re.compile(r"(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])){3}")


def addresses(state, wifi=False):
    """(the name avahi answers to, the card's first IPv4 address that is
    neither loopback nor link-local), each "" when there is none. wifi: a
    Tailscale address is not taken either."""
    mdns = state.get("network", {}).get("mdns") or ""
    ip = next((h for h in state.get("hosts", []) if isinstance(h, str) and IPV4_RE.fullmatch(h)
               and not h.startswith(("127.", "169.254.")) and not (wifi and tailscale_address(h))), "")
    return mdns, ip


def address_line(state):
    """The Address row. While Tailscale is in force, the Tailscale way in
    (tailscale_way). Else, while the bridge listens on Tailscale only, that
    address alone: it is the only one that answers. Else the local line."""
    t = tailscale_part(state)
    return tailscale_way(t) or tailscale_address(t["bridge_bind"]) or local_line(state)


def tailscale_way(t):
    """The card's full name in Tailscale and, after " or ", its Tailscale
    address, or the address alone, while Tailscale is in force; else ""."""
    address = tailscale_address(t["address"]) if t["in_force"] is True else ""
    if not address:
        return ""
    return "%s or %s" % (t["dns_name"], address) if t["dns_name"] else address


def wifi_line(state):
    """The row "On the Wi-Fi": the name avahi answers to and, after " or ",
    the card's first IPv4 address that is not its Tailscale one, while
    Tailscale is in force and the bridge runs without being bound to
    Tailscale (an older qFT8, or the moment before the watcher restarts
    it); else "" (also with neither)."""
    t = tailscale_part(state)
    running = (state.get("modes") or {}).get("bridge") == "active"
    if tailscale_way(t) and running and not tailscale_address(t["bridge_bind"]):
        return " or ".join(a for a in addresses(state, wifi=True) if a)
    return ""


def local_line(state):
    """The name avahi answers to and, after " or ", the card's first IPv4
    address; either alone; with neither, its first IPv6 address in square
    brackets; "not on a network" with none."""
    line = " or ".join(a for a in addresses(state) if a)
    if line:
        return line
    v6 = next((h for h in state.get("hosts", []) if isinstance(h, str) and ":" in h and h != "::1"), "")
    return "[%s]" % v6 if v6 else "not on a network"


def ssh_address(state):
    """Where to log in for the public-login warning: the Tailscale address
    SSH is locked to, else the mDNS name, else the IPv4 address, else words."""
    locked = ssh_locked_to(state)
    if locked:
        return locked
    mdns, ip = addresses(state)
    return mdns or ip or "this card's address"


def default_login_user(state):
    """The login that still has the public password of the image the card
    was made from (card-state's default_login), else None."""
    return state.get("default_login_user") if state.get("default_login") is True else None


# Tailscale. card-state gives the part in full, and it has checked every
# value; what is drawn is checked here once more.

NO_TAILSCALE = {"switch": False, "installed": False, "version": "", "tested": "", "latest": "",
                "latest_age": None, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                "fetch_total": None, "joined": False, "state": "off", "auth_url": "", "network": "",
                "name": "", "address": "", "in_force": False, "bridge_bind": "", "ssh_only": "",
                "qft8_binds": False, "join_reason": "", "key_expiry": "", "dns_name": "",
                "web_only": False}

# The only address a sign-in link may have (the same rule as card-state's).
SIGN_IN_RE = re.compile(r"https://login\.tailscale\.com/[A-Za-z0-9/_?=&.-]{1,200}")
TS_ADDRESS_RE = re.compile(r"100\.(?:6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])(?:\.(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){2}")

# What Tailscale's status file may say while an install runs. Tailscale is
# not removed from the pages: a "removing" left by an earlier build is read
# as no status (tailscale_part), as card-state reads it.
TS_FETCH_BUSY = ("downloading", "checking", "installing")
TS_STATES = {"connected": "connected",
             "offline": "no connection to Tailscale (no internet)",
             "ap": "stopped: the card is its own network, Link-705",
             "invalid": "sign-in no longer valid",
             "starting": "starting",
             "needs-login": "not joined yet",
             "needs-approval": "waiting for approval"}


KEY_DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
# The card's full name in Tailscale: two labels or more (card-state's rule).
DNS_LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
FULL_NAME_RE = re.compile(DNS_LABEL + r"(?:\." + DNS_LABEL + r")+")
PLAIN_LABEL_RE = re.compile(DNS_LABEL)


def pages_example(state):
    """The example address of the pages through Tailscale, said before the
    join: http://<the bridge's name in lower case>/ when that name is a plain
    host name label (letters, digits, hyphens), else ""."""
    name = (state.get("bridge") or {}).get("name")
    if isinstance(name, str) and name.isascii() and PLAIN_LABEL_RE.fullmatch(name):
        return "http://%s/" % name.lower()
    return ""


def tailscale_part(state):
    """The Tailscale part of the state, whole: a state without it is the
    switched-off form. key_expiry is "off", a date YYYY-MM-DD or "": any
    other value is "", so a template that sees neither "" nor "off" sees a
    date. dns_name is a DNS name of two labels or more and at most 253
    characters, else ""."""
    part = state.get("tailscale")
    t = {**NO_TAILSCALE, **part} if isinstance(part, dict) else dict(NO_TAILSCALE)
    if t["fetch"] == "removing":
        t["fetch"] = ""
    key = t["key_expiry"]
    if not (key == "off" or (isinstance(key, str) and KEY_DATE_RE.fullmatch(key))):
        t["key_expiry"] = ""
    name = t["dns_name"]
    if not (isinstance(name, str) and len(name) <= 253 and name.isascii() and FULL_NAME_RE.fullmatch(name)):
        t["dns_name"] = ""
    return t


def tailscale_address(value):
    """value when it is an address in 100.64.0.0/10, else ""."""
    return value if isinstance(value, str) and TS_ADDRESS_RE.fullmatch(value) else ""

# GPS and the time server. card-state gives both parts; a state without them
# is the switched-off form. What is drawn is checked here once more.

NO_GPS = {"switch": False, "answered": False, "sources": [], "best": None, "grid": "",
          "lat": None, "lon": None, "port": "", "boot_ready": True, "radio_ports": []}
NO_TIMESERVER = {"switch": False, "tracking": {"synced": False}}
# The refids the card's own chrony configuration gives its GPS sources (gps.sh
# chrony-conf): GPS<unit> for gpsd's NMEA shared-memory units, I2C1 and I2C3
# for the units the I2C feeders write themselves. PPS is apart.
GPS_REFID_RE = re.compile(r"GPS[0-9]+|I2C[13]")
SOURCE_STATES = {"fix": "fix", "no-signal": "no signal", "no-data": "no data"}
QMX_HINT = "set the QMX+ to stream NMEA to USB 2"
GPS_KIND_WORDS = {"i2c": "I2C", "ublox": "USB",
                  "qmx": "USB, second port", "chosen": "the chosen port"}


def gps_part(state):
    """The GPS part of the state, whole, with the grid square worked out from
    the best fix's position. Sources that are not well formed are dropped."""
    part = state.get("gps")
    g = {**NO_GPS, **part} if isinstance(part, dict) else dict(NO_GPS)
    g["switch"] = g["switch"] is True
    sources = [s for s in (g["sources"] if isinstance(g["sources"], list) else [])
               if isinstance(s, dict) and isinstance(s.get("label"), str) and s["label"]]
    g["sources"] = sources
    g["best"] = g["best"] if isinstance(g["best"], dict) and isinstance(g["best"].get("label"), str) else None
    g["radio_ports"] = [v for v in (g["radio_ports"] if isinstance(g["radio_ports"], list) else [])
                        if isinstance(v, str) and v]
    g["grid"] = maidenhead(g["lat"], g["lon"])
    return g


def timeserver_part(state):
    part = state.get("timeserver")
    t = {**NO_TIMESERVER, **part} if isinstance(part, dict) else dict(NO_TIMESERVER)
    t["switch"] = t["switch"] is True
    tr = t["tracking"] if isinstance(t["tracking"], dict) else {}
    t["tracking"] = tr
    return t


def source_state(s):
    return SOURCE_STATES.get(s.get("state"), "no data")


def gps_row(state):
    """The Main page's GPS row: {"on", "dot", "line", "address"}. dot is
    running (a fix), waiting (on, no fix) or off. The line is the words after
    "GPS is On"; gpsd not answering is "no fix yet" like any other lack of a fix."""
    g = gps_part(state)
    if not g["switch"]:
        return {"on": False, "dot": "off", "line": "", "address": ""}
    best = g["best"]
    if best and best.get("mode") in (2, 3):
        parts = ["%dD fix" % best["mode"]]
        if g["grid"]:
            parts.append(g["grid"])
        if isinstance(best.get("sats"), int) and not isinstance(best.get("sats"), bool):
            parts.append("%d satellite%s" % (best["sats"], "" if best["sats"] == 1 else "s"))
        parts.append("from " + best["label"])
        return {"on": True, "dot": "running", "line": " · ".join(parts), "address": ""}
    if not g["sources"] and g["answered"] is True:
        line = "no GPS found · see the GPS tab"
    elif not g["sources"]:
        line = "no fix yet"
    else:
        line = " · ".join(["no fix yet"] + ["%s: %s" % (s["label"], source_state(s)) for s in g["sources"]])
    return {"on": True, "dot": "waiting", "line": line, "address": ""}


def timeserver_row(state):
    t = timeserver_part(state)
    if not t["switch"]:
        return {"on": False, "dot": "off", "line": ""}
    tr = t["tracking"]
    if tr.get("synced") is True:
        refid = tr.get("refid") if isinstance(tr.get("refid"), str) else ""
        stratum = tr.get("stratum")
        if refid == "PPS":
            line = "from GPS (PPS)"
        elif GPS_REFID_RE.fullmatch(refid):
            line = "from GPS"
        elif isinstance(stratum, int) and not isinstance(stratum, bool):
            line = "synchronised, stratum %d" % stratum
        else:
            line = "synchronised"
        return {"on": True, "dot": "running", "line": line}
    return {"on": True, "dot": "waiting",
            "line": "waiting for GPS time; clients are told it is not set yet"}


def gps_name(state):
    """What Pat and the clients call the card: its full name in Tailscale
    while Tailscale is in force, else the name avahi answers to, else its
    IPv4 address."""
    t = tailscale_part(state)
    if t["in_force"] is True and tailscale_address(t["address"]):
        return t["dns_name"] or tailscale_address(t["address"])
    mdns, ip = addresses(state)
    return mdns or ip


def gps_position(g):
    """"41.12345 N 81.23456 W" for the best fix, else ""."""
    lat, lon = g["lat"], g["lon"]
    if not g["grid"]:
        return ""
    return "%.5f %s %.5f %s" % (abs(lat), "N" if lat >= 0 else "S", abs(lon), "E" if lon >= 0 else "W")


QMX_CAT_RE = re.compile(r"usb-QRP_Labs_QMX.*-if00")
# The Pi's own serial port (no GPS source) and the I2C feeders' ports.
NOT_A_GPS_PORT_RE = re.compile(r"serial[0-9]|ttyS[0-9]+|ttyAMA[0-9]+|ttyGPS[0-9]+")


def gps_port_choices(state, g):
    """The ports the GPS port may be chosen from: not a known GPS (a u-blox
    or the QMX+'s second port), not any radio's saved port (the bridge's, the
    TCI server's, the bridge's settings file's), not the QMX+'s CAT port and
    not the hat's. Compared by path and by the device the path leads to:
    sources are reported by device, and one port has a by-id and a by-path
    name. The port chosen now stays. The helper checks again."""
    cfg = state.get("radio") or {}
    taken = {cfg.get("cat_device"), (state.get("tci") or {}).get("cat_device")} | set(g["radio_ports"])
    taken |= {s.get("path") for s in g["sources"] if s.get("kind") in ("ublox", "qmx")}
    taken -= {None, ""}

    def free(p):
        names = {p["path"]} | ({p["device"]} if isinstance(p.get("device"), str) and p["device"] else set())
        last = {n.rsplit("/", 1)[-1] for n in names}
        return not (names & taken) and not any(QMX_CAT_RE.fullmatch(n) or n.startswith("ttySC")
                                                or NOT_A_GPS_PORT_RE.fullmatch(n) for n in last)
    return [p for p in state.get("ports", []) if isinstance(p, dict) and isinstance(p.get("path"), str)
            and p["path"] and (p["path"] == g["port"] or free(p))]



def ssh_locked_to(state):
    return tailscale_address(tailscale_part(state)["ssh_only"])


def ssh_stopped(state):
    """A card whose SSH is locked to Tailscale with Tailscale switched off:
    SSH is stopped then and cannot start (Task 22), so the SSH page offers
    nothing and refuses its buttons."""
    return bool(ssh_locked_to(state)) and not tailscale_part(state)["switch"]


def ssh_page_offered(state):
    """Whether the SSH page and its tab are there: on a card made from the
    image (its SSH login is managed there) or on any card whose SSH is locked
    to Tailscale (the page says so). Asked by every page, for the tab row."""
    ssh = state.get("ssh")
    return (isinstance(ssh, dict) and bool(ssh.get("offered"))) or bool(ssh_locked_to(state))


def tailscale_busy(t):
    return t["fetch"] in TS_FETCH_BUSY


def sign_in_link(t):
    """The sign-in link, only while the card has not joined and Tailscale
    waits for the sign-in, and only when it is Tailscale's own address."""
    url = t["auth_url"]
    if (not t["joined"] and t["state"] == "needs-login" and isinstance(url, str) and url.isascii()
            and SIGN_IN_RE.fullmatch(url)):
        return url
    return ""


def update_on(state):
    """Whether the Main page's Updates switch is on: the Update tab, its
    addresses and the footer's link are there only then."""
    return bool(state) and (state.get("update") or {}).get("switch") is True


def update_row(up):
    """The Main page's Updates row: (on, the words after "Updates are On")."""
    on = up.get("switch") is True
    if not on:
        return on, ""
    if up.get("fetch") in UPDATE_BUSY:
        return on, "updating"
    if up.get("newer") and up.get("has_file") and not up.get("installer_card"):
        return on, "%s is available" % up.get("latest")
    return on, ""


def tailscale_row(t):
    """The Main page's row: (whether the switch is on, whether the dot is
    green, the words after "Tailscale is On"), and the hint lines."""
    on = bool(t["switch"])
    if not on:
        return on, False, ""
    if tailscale_busy(t):
        return on, False, "being installed"
    if not t["installed"]:
        return on, False, "not installed"
    if not t["joined"]:
        return on, False, "not joined"
    if t["state"] == "invalid":
        return on, False, "sign-in no longer valid"
    if t["state"] == "ap":
        return on, False, "stopped: the card is its own network"
    if t["in_force"]:
        return on, True, "bridge listens on Tailscale only" if tailscale_address(t["bridge_bind"]) else "connected"
    return on, False, "joined, waiting for its address"


def head_line(state, with_radio):
    """The line under the title. with_radio: the chosen radio first, as the
    emulator talks to one radio; the bridge passes every radio through, so
    while the emulator is not built the line begins with the network. Then
    whether the bridge (or the emulator) is on, then the card."""
    parts = []
    if with_radio:
        model = model_of(state)
        parts.append(model["name"] if model else "no radio chosen yet")
    net = state.get("network", {})
    if net.get("on") == "ap":
        parts.append('on its own network "%s"' % net.get("name", ""))
    elif net.get("on") == "client":
        parts.append('on "%s"' % net.get("name", ""))
    else:
        parts.append("on no network")
    parts.append(running_line(state, with_radio))
    parts.append("SD card is read-only" if state.get("card") == "ro" else "SD card is writable")
    return " · ".join(parts)


def ap_name(net):
    return net.get("ap_name") or "Link-705"


# The card's address on its own network (NetworkManager's shared mode).
AP_ADDRESS = "10.42.0.1"


def mdns_url(net):
    """http://<the name avahi answers to>, or "" when the state has none."""
    return "http://%s" % net["mdns"] if net.get("mdns") else ""


def open_after_join(net):
    """Where to open the pages once the card has joined a network of one's
    own: its mDNS name; without one, its IP address there, which this page
    cannot know."""
    return mdns_url(net) or "the card's IP address on that network (your router shows it)"


def open_on_own_network(net):
    """Where to open the pages on the card's own network."""
    url = mdns_url(net)
    return "http://%s%s" % (AP_ADDRESS, " or " + url if url else "")


def leaving(net):
    """What a client on the card's network sees at a reboot that changes it."""
    if net.get("on") == "client":
        return 'At the reboot the card leaves "%s".' % net.get("name", "")
    return 'Your phone or computer will lose "%s".' % ap_name(net)


def bridge_block(state):
    """Why the bridge cannot be switched on: "installing" (qft8-fetch has
    stopped it for the install), "no-qft8" or None. The bridge needs no radio
    settings: a missing radio port never holds it back."""
    if fetch_busy(state):
        return "installing"
    if not state["qft8"].get("installed"):
        return "no-qft8"
    return None


def card_host(state):
    """The card's address where programs connect to it, as the TCI and
    Varanny tabs give it: its mDNS name, else the first name it answers to."""
    return state.get("network", {}).get("mdns") or next(iter(state.get("hosts") or []), "")


def tci_part(state):
    """The TCI server as the pages show it: radio_part of its radio, and
    where TCI programs connect."""
    host = card_host(state)
    return dict(radio_part(state, state.get("tci") or {}),
                address="%s:%d" % (host, TCI_PORT) if host else "")


def radio_part(state, tci):
    """A radio record of card-state (the tci part, or the varanny part's
    radio) as the pages show it: the radio served (its profile or None, and
    whether one is served), where it is and how it was found, the found list,
    the radios the owner may pin and the pin."""
    tci = tci if isinstance(tci, dict) else {}
    models = {m.get("id"): m for m in state.get("models", [])}

    def name(profile):
        return (models.get(profile) or {}).get("name") or profile

    model = models.get(tci.get("model"))
    place = TCI_PLACES.get(tci.get("place"), tci.get("place") or "USB")
    how = tci.get("how", "")
    found = []
    options = []
    for e in tci.get("found") or []:
        # A GPS is no radio's port: the detector leaves it alone and the list
        # leaves it out.
        if e.get("how") == "gps":
            continue
        profile = e.get("profile", "")
        found.append({"name": name(profile) if profile else "—",
                      # A hat port is named as the hat names it ("Digirig Zero ·
                      # Radio A", also for a list stored with the old wording); a
                      # USB port's label says only which one, so "USB" goes first.
                      "port": (TCI_PLACES.get(e.get("place")) or e.get("label") or place_short(e.get("place", ""))
                               if e.get("place") != "usb" else
                               "USB · %s" % e["label"] if e.get("label") else "USB"),
                      "how": TCI_HOWS.get(e.get("how"), e.get("how", "")),
                      "detail": ("" if e.get("detail") == TCI_HOWS.get(e.get("how"))
                                 else e.get("detail", ""))})
        if profile and e.get("how") in ("usb-name", "answered"):
            value = "%s@%s" % (profile, e.get("port", ""))
            if value not in [o["value"] for o in options]:
                options.append({"value": value,
                                "text": "%s (%s)" % (name(profile), place_short(e.get("place", "")))})
    values = ["auto"] + [o["value"] for o in options]
    pin = tci.get("pin", "")
    if pin and pin not in values:
        # Pinned but not confirmed by the last detection: shown as the choice
        # in force, marked, so the owner sees why nothing else is served. It is
        # not among "values": Save refuses it.
        pinned, _, port = pin.partition("@")
        where = "radio A" if port == "/dev/ttySC0" else "radio B" if port == "/dev/ttySC1" else "usb"
        options.append({"value": pin, "text": "%s (%s) · not found" % (name(pinned), place_short(where))})
    at = tci.get("found_at")
    return {"chosen": bool(tci.get("chosen")), "model": model, "model_id": tci.get("model", ""),
            "cat_device": tci.get("cat_device", ""),
            "name": name(tci.get("model", "")), "place": place,
            "how": TCI_HOWS.get(how, how),
            "found": found, "notes": list(tci.get("notes") or []), "found_at": time.strftime("%H:%M", time.localtime(at)) if at else "",
            "options": options, "pin": pin if pin in [o["value"] for o in options] else "auto",
            "values": values}


def place_short(place):
    return TCI_PLACES.get(place, place or "USB")


def tci_shown(state):
    """The TCI tab (and its forms) exist while TCI is on or has failed."""
    return state.get("modes", {}).get("tci") in ("active", "failed")


# TCIBridge (beta), by Chris Olson AC9KH: the second TCI server, chosen on the
# TCI tab. It has a page of its own, on this port, where its radio is set.
TCIBRIDGE_WEB_PORT = 58080
TB_BUSY_LINES = {"downloading": "TCIBridge is being downloaded.",
                 "checking": "The download is being checked.",
                 "installing": "TCIBridge is being installed."}
TB_BUSY_REFUSAL = "TCIBridge is being installed: try again when it is done."
TB_CHOSEN_REFUSAL = "TCIBridge is the TCI server: the radio is set on its own page."
TB_NOT_INSTALLED = "TCIBridge is chosen but is not installed: install it, or choose Link705 and save."


def tcibridge_part(state, host=""):
    """TCIBridge as the pages show it, from card-state's part (a state
    without one: not installed). host: the name the browser asked the card
    under, for the address of TCIBridge's own page; that address is given
    only while TCI runs it. radio: the radio set on that page and where it
    is, "" with none. outdated: the version this card's software names is not
    the one installed. present: Remove has something to take away."""
    t = state.get("tcibridge")
    t = t if isinstance(t, dict) else {}

    def text(key):
        return t[key] if isinstance(t.get(key), str) else ""

    installed, chosen = t.get("installed") is True, t.get("chosen") is True
    version, pinned, fetch = text("version"), text("pinned"), text("fetch")
    reason = text("fetch_reason")
    failure = ""
    if fetch == "failed":
        failure = ("The last install was cut short before it was done." if reason == "interrupted"
                   else "The last install failed: " + reason)
    running = chosen and installed and state.get("modes", {}).get("tci") == "active"
    radio = text("rig")
    if radio and text("port"):
        radio += " · " + place_short((state.get("tci") or {}).get("place", ""))
    return {"installed": installed, "chosen": chosen, "version": version, "pinned": pinned,
            "outdated": installed and bool(pinned) and pinned != version,
            "present": installed or chosen or t.get("present") is True,
            "busy": fetch in TB_BUSY_LINES, "busy_line": TB_BUSY_LINES.get(fetch, ""),
            "bar": progress_bar(t), "failure": failure, "radio": radio,
            "page": ("http://%s:%d" % ("[%s]" % host if ":" in host else host, TCIBRIDGE_WEB_PORT)
                     if running and host else "")}


def varanny_shown(state):
    """The Varanny tab (and its forms) exist while Varanny is on or has failed."""
    return state.get("modes", {}).get("varanny") in ("active", "failed")


def varanny_part(state):
    """Varanny as the pages show it: radio_part of the radio it serves, the
    callsign, the modem's name, where RadioMail connects, whether it is on
    this card, and what it waits for: "callsign", "radio" or "" (running).
    varanny-run's own word comes first (with only the callsign missing, the
    radio found is already named); without one, a missing callsign, then a
    missing radio. serving: whether a radio is named as served."""
    v = state.get("varanny") or {}
    radio = radio_part(state, v.get("radio"))
    call = v.get("call") or ""
    waiting = v.get("waiting") if v.get("waiting") in ("callsign", "radio") else ""
    if not waiting:
        waiting = "callsign" if not call else "" if radio["chosen"] else "radio"
    host = card_host(state)

    def port(key, default):
        n = v.get(key)
        return n if isinstance(n, int) and not isinstance(n, bool) else default

    vara_port = port("vara_port", 8300)
    return dict(radio, call=call, modem=v.get("modem") or "", host=host,
                installed=v.get("installed") is True, waiting=waiting,
                serving=radio["chosen"] and waiting != "radio",
                port=port("port", 8273), vara_port=vara_port, data_port=vara_port + 1,
                rig_port=port("rig_port", 4532), ui_port=port("ui_port", 8085))


def varanny_row(state):
    """The Main page's Varanny line: {"state": on, off or failed, "line": the
    words up to the first " · ", "more": the words after it, "tab": whether
    "Varanny tab" follows as a link}."""
    word = state.get("modes", {}).get("varanny", "inactive")
    v = varanny_part(state)
    if word == "failed":
        return {"state": "failed", "line": "Varanny has failed", "more": "", "tab": False}
    if not v["installed"]:
        return {"state": "off", "line": VARANNY_MISSING, "more": "", "tab": False}
    if word != "active":
        return {"state": "off", "line": "Varanny is Off",
                "more": "switch it on to use the radio from RadioMail", "tab": False}
    if v["waiting"] == "callsign":
        return {"state": "on", "line": "Varanny is On", "more": "enter your callsign on the", "tab": True}
    if v["waiting"] == "radio":
        return {"state": "on", "line": "Varanny is On", "more": "no radio found · see the", "tab": True}
    return {"state": "on", "line": "Varanny is On",
            "more": "%s · %s · in RadioMail choose the modem %s" % (v["name"], v["place"], v["modem"]),
            "tab": False}


def call_typed(value):
    """The callsign field, trimmed, when it is a callsign or empty (which
    clears it); else None. Checked in capitals, ASCII only."""
    if not isinstance(value, str):
        return None
    value = value.strip()
    if not value:
        return ""
    upper = value.upper()
    if value.isascii() and CALL_RE.fullmatch(upper) and upper.split("-")[0] != "N0CALL":
        return value
    return None


def qft8_tab_shown(state):
    """The qFT8 tab: while the bridge is on or has failed, while qFT8 is not
    installed (the only way to install it) and while a fetch is running."""
    return (state.get("modes", {}).get("bridge") in ("active", "failed")
            or not state["qft8"].get("installed") or fetch_busy(state))


def fetch_busy(state):
    """Whether qFT8 is being downloaded, checked, installed or removed."""
    return state["qft8"].get("fetch") in FETCH_BUSY


def busy_refusal(state):
    """What a change refused while qFT8 is busy says."""
    return REMOVING if state["qft8"].get("fetch") == "removing" else INSTALLING


# The Update tab: the words of update's status that mean it is at work, the
# release page, and the helper's own refusals that the page makes first.
UPDATE_BUSY = ("downloading", "checking", "installing", "restarting")
FRESH_FLASH = "this release needs a fresh flash"
# update.sh's fresh-flash reason names the release it was for.
FRESH_FLASH_FOR = re.compile(r"this release needs a fresh flash: ([0-9][0-9.]*(?:-beta[0-9]+)?) is made for ")
RELEASES_URL = "https://github.com/AC8L/Link705/releases"
INSTALLER_CMD = "curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash"
INSTALLER_REFUSAL = ("this card was set up with the installer: update it with the installer: "
                     + INSTALLER_CMD)
UPDATE_BUSY_REFUSAL = "another action is in progress; try again in a moment"


def fresh_flash_latest(up):
    """Whether the last update failed because the latest release needs a
    fresh flash: pressing Update again would fail the same way. A reason
    that names no release counts as the latest's."""
    reason = up.get("fetch_reason") or ""
    if up.get("fetch") != "failed" or not reason.startswith(FRESH_FLASH):
        return False
    m = FRESH_FLASH_FOR.match(reason)
    return m is None or m.group(1) == up.get("latest")


def update_busy_line(up):
    """The line on the Update page while something is in progress."""
    word, latest = up.get("fetch"), up.get("latest") or ""
    if word == "downloading":
        return "Downloading %s…" % latest if latest else "Downloading…"
    if word == "restarting":
        # Nothing looked up (a resume at boot): no version to name.
        return ("The card is restarting with %s. Open this page again in a minute." % latest
                if latest else "The card is restarting. Open this page again in a minute.")
    return {"checking": "Checking the download…",
            "installing": "Installing %s…" % latest if latest else "Installing…"}.get(word, "")


MB = 1000 * 1000
REMOVAL_FAILED = "removing qFT8: "


def present(q):
    """Whether anything of qFT8 is on the card that Remove would take away
    (card-state's present; a state without it: installed)."""
    return bool(q.get("present", q.get("installed")))


def failure_line(q):
    """What the qFT8 page says of the last action that failed."""
    reason = q.get("fetch_reason") or ""
    if reason.startswith(REMOVAL_FAILED):
        return "Removing qFT8 failed: " + reason[len(REMOVAL_FAILED):]
    return "The last install failed: " + reason


def busy_line(q):
    """The line on the qFT8 page while something is in progress."""
    word = q.get("fetch")
    if word == "downloading":
        latest = q.get("latest") or ""
        return "Downloading qFT8 %s…" % latest if latest else "Downloading qFT8…"
    return {"checking": "Checking the download…", "installing": "Installing qFT8…",
            "removing": "Removing qFT8…"}.get(word, "")


TS_BUSY = "Tailscale is being installed. Wait until it is done."


def ts_busy_line(t):
    """The line on the Tailscale page while something is in progress."""
    word = t.get("fetch")
    if word == "downloading":
        return "Downloading Tailscale %s…" % t["latest"] if t.get("latest") else "Downloading Tailscale…"
    return {"checking": "Checking the download…", "installing": "Installing Tailscale…"}.get(word, "")


def ts_failure_line(t):
    """What the Tailscale page says of the last action that failed."""
    reason = t.get("fetch_reason") or ""
    if reason == "interrupted":
        return "The last install was cut short before it was done."
    return "The last install failed: " + reason


def progress_bar(q):
    """The bar under that line: {"max", "value", "text"}. While downloading
    with both sizes known and the bytes not above the total, the bar shows
    how far, with "<N> of <M> MB" beside it; otherwise it has no value (the
    browser draws it as busy), with "<N> MB so far" while downloading when
    the bytes are known. Whole megabytes, rounded down."""
    def count(v):
        return v if type(v) is int and v >= 0 else None
    bar = {"max": None, "value": None, "text": ""}
    if q.get("fetch") != "downloading":
        return bar
    done, total = count(q.get("fetch_bytes")), count(q.get("fetch_total"))
    if done is not None and total and done <= total:
        return {"max": total, "value": done, "text": "%d of %d MB" % (done // MB, total // MB)}
    if done is not None:
        bar["text"] = "%d MB so far" % (done // MB)
    return bar


def newer(a, b):
    """Whether version a is newer than version b, compared group by group as
    numbers (3.100 is newer than 3.39). False unless both are versions."""
    if not all(isinstance(v, str) and VERSION_RE.fullmatch(v) for v in (a, b)):
        return False
    ka, kb = ([int(x) for x in v.split(".")] for v in (a, b))
    return ka + [0] * (4 - len(ka)) > kb + [0] * (4 - len(kb))


def ago(seconds):
    """How long ago, in words: "just now", "5 minutes ago", "2 hours ago"."""
    if not isinstance(seconds, int) or seconds < 60:
        return "just now"
    if seconds < 3600:
        n, unit = seconds // 60, "minute"
    else:
        n, unit = seconds // 3600, "hour"
    return "%d %s%s ago" % (n, unit, "" if n == 1 else "s")


def needs_lookup(state, part="qft8"):
    """Whether the page of qFT8 (or of Tailscale: part) should look the
    latest release up before it is drawn: never while an install runs; when
    it never was, or the answer is old, or there was none a minute ago."""
    q = state[part]
    age = q.get("latest_age")
    if q.get("fetch") in FETCH_BUSY:
        return False
    if not isinstance(age, int):
        return True
    return (not q.get("latest") and age > LATEST_RETRY) or age > LATEST_FRESH


def sound_devices(result):
    """The devices `sound list` printed, each with its rows: (position, control)
    for each control with something to set. None if the output is not a list
    of that shape."""
    try:
        data = json.loads(result.out)
    except ValueError:
        return None
    if not isinstance(data, list):
        return None

    def level(v):
        return v is None or (type(v) is int and 0 <= v <= 100)

    def switch(v):
        return v is None or type(v) is bool

    for d in data:
        if not (isinstance(d, dict) and all(isinstance(d.get(k), str) for k in ("card", "name", "port"))
                and isinstance(d.get("controls"), list)):
            return None
        for c in d["controls"]:
            if not (isinstance(c, dict) and isinstance(c.get("name"), str)
                    and type(c.get("index")) is int
                    and all(k in c and level(c[k]) for k in ("playback", "capture"))
                    and all(k in c and switch(c[k]) for k in ("playback_switch", "capture_switch"))
                    and type(c.get("monitor")) is bool):
                return None
            # A monitor (the playback side of an input, which feeds the
            # radio's receive sound back into the transmit sound) is not used
            # on this card, which keeps it off: nothing of it is shown or sent.
            if c["monitor"]:
                c["playback"] = c["playback_switch"] = None
        # The Digirig Zero hat (a sound card on the Pi's header): its rows
        # are Radio A and Radio B, and the page says what its levels mean.
        d["hat"] = d.get("hat") is True
        d["rows"] = [(i, c) for i, c in enumerate(d["controls"])
                     if any(c[k] is not None for k, _, _ in SOUND_PARTS)]
    return data


def sound_lines(device, form):
    """The changes for the helper from a Sound page form, or the reason
    ("changed" or "level") to refuse it. The form's rows must be the
    device's rows now: the same positions, each with the same name and index,
    with a number field for each level the control has."""
    rows = dict(device["rows"])
    posted = set()
    for key in form:
        m = re.fullmatch(r"c([0-9]{1,4})_name", key)
        if m:
            posted.add(int(m.group(1)))
    if posted != set(rows):
        return "changed", None
    lines, bad_level = [], False
    for i, c in device["rows"]:
        if form.get("c%d_name" % i) != c["name"] or form.get("c%d_index" % i) != str(c["index"]):
            return "changed", None
        for key, field, what in SOUND_PARTS:
            if c[key] is None:
                continue
            if key.endswith("_switch"):
                # A checkbox that was drawn and is not ticked means off.
                value = "on" if ("c%d_%s" % (i, field)) in form else "off"
            else:
                value = form.get("c%d_%s" % (i, field))
                if value is None:
                    return "changed", None
                value = value.strip()
                if not LEVEL_RE.fullmatch(value):
                    bad_level = True
            lines.append("\t".join((c["name"], str(c["index"]), what, value)))
    if bad_level:
        return "level", None
    return None, lines


# In ssh-login's refusal of a second "generate" (deploy/helpers/ssh-login.sh).
SSH_GENERATED_ONCE = "it is generated only once"
# How many Wi-Fi networks the card keeps (MAX_SAVED in deploy/helpers/wifi.sh).
MAX_SAVED_WIFI = 15


def notice_for(result):
    """What the page says about a helper that did not do what was asked."""
    if result is TIMED_OUT:
        return {"kind": "wait", "text": STILL_WORKING}
    return {"kind": "error", "text": (result.err or result.out).strip() or "It did not work."}


def create_app(card: Card | None = None, emulator_ready: bool = False,
               version_file: str = CARD_VERSION_FILE) -> Flask:
    """version_file: where the card's version is read, for every page, so
    that an install by hand shows at once (the tests give their own)."""
    app = Flask(__name__)
    app.jinja_env.trim_blocks = True
    app.jinja_env.lstrip_blocks = True
    card = Card() if card is None else card
    # The kept answers (token: host, page, until, body, status; body None once
    # shown) and the bridge password's one-time tokens (token: until).
    kept, onces, lock = {}, {}, threading.Lock()

    def prune(store, most, t):
        for token in [k for k, v in store.items() if (v["until"] if isinstance(v, dict) else v) < t]:
            del store[token]
        while len(store) >= most:
            del store[next(iter(store))]

    def once_token():
        """A one-time token for the bridge password's New and Set forms."""
        token = secrets.token_urlsafe(24)
        with lock:
            prune(onces, ONCE_MAX, now())
            onces[token] = now() + ONCE_S
        return token

    def once_spend(token):
        """True for a token given out and not yet used; it is used now."""
        with lock:
            until = onces.pop(token, None) if isinstance(token, str) else None
        return until is not None and until >= now()

    def keep_answer(response):
        """A form's answer kept for its one-time address, and 303 to it. Not
        for a request the guard refused, an address that is not a form, a page
        that shows a password (g.direct), a redirect, a page that is not
        there (404: a form of a hidden page runs nothing) or a server failure."""
        rule = request.url_rule
        status = response.status_code
        if (request.method != "POST" or not g.get("passed") or g.get("direct")
                or rule is None or "POST" not in (rule.methods or ())
                or response.mimetype != "text/html" or 300 <= status < 400
                or status in (404, 405) or status >= 500):
            return response
        token = secrets.token_urlsafe(24)
        t = now()
        with lock:
            prune(kept, KEPT_MAX, t)
            kept[token] = {"host": host_name(request.headers.get("Host")), "page": form_page(request.path),
                           "until": t + KEEP_S, "body": response.get_data(), "status": status}
        return redirect("/shown/" + token, 303)

    @app.get("/shown/<token>")
    def shown(token):
        """A form's answer, handed out once, under the Host the form came
        from. Used, late, unknown or another Host's: the form's own page (or
        the Main page), where the card's state is read afresh. No state is
        read here: the Host is checked against the form's own."""
        t = now()
        with lock:
            entry = kept.get(token)
            if entry is None or entry["host"] != host_name(request.headers.get("Host")):
                return redirect("/", 303)
            body, status = entry["body"], entry["status"]
            if body is not None and t <= entry["until"] and request.method == "GET":
                entry.update(body=None, until=t + USED_S)
                return Response(body, status, mimetype="text/html")
            if body is not None and t > entry["until"]:
                del kept[token]
                return redirect("/", 303)
            return redirect(entry["page"], 303)

    @app.context_processor
    def pages_know_the_emulator():
        # emulator_ready: the Initialize tab is shown only with the emulator.
        # tci_tab: the TCI tab, while TCI is on or has failed; varanny_tab:
        # the Varanny tab, the same for Varanny. qft8_tab: the
        # qFT8 tab, only while it is needed (qft8_tab_shown).
        # tailscale_on: the Tailscale tab is shown only while its switch is on.
        # ssh_tab: the SSH tab, only where the SSH page is (ssh_page_offered).
        state = g.get("state")
        return {"emulator_ready": emulator_ready, "version": read_card_version(version_file), "callsign": CALLSIGN,
                "copyright_year": COPYRIGHT_YEAR,
                "tci_tab": bool(state) and tci_shown(state),
                "varanny_tab": bool(state) and varanny_shown(state),
                "qft8_tab": bool(state) and qft8_tab_shown(state),
                "tailscale_on": bool(state) and tailscale_part(state)["switch"] is True,
                "gps_on": bool(state) and gps_part(state)["switch"],
                "update_on": update_on(state),
                "ssh_tab": bool(state) and ssh_page_offered(state)}

    def head_of(state):
        return head_line(state, emulator_ready)

    def message(title, text, status, with_state=True, names=None, tabs=False, links=None,
                links_lead="", notice=None):
        """names: the card's names and addresses, listed under the text.
        tabs: the tab row under the line, as on every page. links: addresses
        drawn as plain links after the text and links_lead, joined by "or"."""
        return render_template("message.html", title=title, text=text, names=names or [],
                               head=head_of(g.state) if with_state and g.get("state") else None,
                               tabs=tabs, links=links or [], links_lead=links_lead,
                               notice=notice), status

    @app.before_request
    def guard():
        if request.endpoint == "static":
            return None  # the style sheet is the same for everyone
        if request.endpoint == "shown":
            return None  # checks the form's own Host itself, and reads no state
        host = host_name(request.headers.get("Host"))
        if request.method == "POST":
            source = request.headers.get("Origin") or request.headers.get("Referer")
            if not host or origin_host(source) != host:
                return message("Refused", "This change did not come from the card's own pages.",
                               403, with_state=False)
        # Read without clearing: a failed mode is cleared only by the Main
        # page, which shows its reason (see main_page).
        try:
            g.state = card.state()
        except CardError:
            return state_unreadable()
        hosts = g.state.get("hosts", [])
        if host not in [h.lower() for h in hosts]:
            # Only the names it answers to: nothing else of the state.
            g.state = None
            return message("Refused", "These pages answer only under the card's own names. "
                           "Open them under one of these:", 403, with_state=False, names=hosts)
        g.passed = True
        return None

    @app.errorhandler(CardError)
    def state_unreadable(_error=None):
        g.state = None
        return message("Not available", "The card's state could not be read. "
                       "Look again in a minute.", 503, with_state=False)

    @app.errorhandler(400)
    def bad_request(_error):
        return message("Not possible", "The card could not read this request.", 400, tabs=True)

    @app.errorhandler(500)
    def server_error(_error):
        """Any failure no other handler takes. Flask has written the error to
        the log already; the page says nothing of it and reads no state (the
        state itself may be what failed)."""
        g.state = None
        return message("Something went wrong", "The card could not answer this. Look again in a minute.",
                       500, with_state=False)

    @app.errorhandler(413)
    def too_large(_error):
        """A form too large for Flask's limits: the same strip as every page.
        (A request line too long, 414, is answered by waitress before Flask.)"""
        return message("Not possible", "This request is too large for the card.", 413, tabs=True)

    @app.errorhandler(404)
    def not_found(_error):
        return message("Not found", "There is no page at this address.", 404, tabs=True)

    @app.errorhandler(405)
    def wrong_method(_error):
        """An address that takes only a form submission, loaded by the browser
        itself (a reload, a restored tab, a bookmark): back to its page. The
        guard has already run, so a foreign Host never gets here. The address
        is fixed by this program; nothing of the request is carried over."""
        if request.method in ("GET", "HEAD"):
            # The Tailscale buttons' addresses lead to the Main page while it
            # is off, the Update tab's while updates are off, and the GPS
            # tab's while GPS is off.
            if request.path.startswith("/tailscale/") and request.path != "/tailscale/switch" \
                    and tailscale_part(g.get("state") or {})["switch"] is not True:
                return redirect("/", 303)
            if request.path.startswith("/update/") and request.path != "/update/switch" \
                    and not update_on(g.get("state")):
                return redirect("/", 303)
            if request.path.startswith("/gps/") and request.path != "/gps/switch" \
                    and not gps_part(g.get("state") or {})["switch"]:
                return redirect("/", 303)
            return redirect(form_page(request.path), 303)
        return message("Not possible", WRONG_METHOD, 405, tabs=True)

    @app.after_request
    def headers(response):
        response = keep_answer(response)
        for k, v in HEADERS.items():
            response.headers[k] = v
        return response

    def main_page(notice=None, status=200, password=None, fresh=False, typed_name=None):
        """The Main page. typed_name: what was typed into the bridge's name,
        drawn in its field again. fresh: an action may have changed the state,
        so it is read again. It is also read again when a mode has failed, this
        time clearing the failure, because this page now shows its reason once.
        password: drawn this once, as the form's own answer (g.direct)."""
        if password:
            g.direct = True
        modes = g.state.get("modes", {})
        if fresh or "failed" in (modes.get("bridge"), modes.get("emulator"), modes.get("tci"),
                                 modes.get("varanny")):
            try:
                g.state = card.state(clear_failed=True)
            except CardError:
                if not password:
                    raise
                # A new password must not be lost from view: every client
                # needs it. Draw it with the state from before the action.
        state = g.state
        ts = tailscale_part(state)
        model = model_of(state)
        port = next((p for p in state.get("ports", [])
                     if p.get("path") == state["radio"].get("cat_device")), None)
        return render_template(
            "main.html", tab="main", head=head_of(state), state=state,
            modes=state["modes"], qft8=state["qft8"], bridge=state["bridge"],
            radio=state["radio"], model=model, port=port,
            bridge_block=bridge_block(state), emulator_ready=emulator_ready,
            tci=tci_part(state), tci_shown=tci_shown(state),
            tb=tcibridge_part(state, host_name(request.headers.get("Host"))),
            varanny_row=varanny_row(state), varanny_installed=varanny_part(state)["installed"],
            address=address_line(state), wifi_line=wifi_line(state),
            ts_way=bool(tailscale_way(ts) or tailscale_address(ts["bridge_bind"])),
            ts_named=bool(tailscale_way(ts)) and bool(ts["dns_name"]),
            mode_state=mode_state,
            shown=shown_modes(state, emulator_ready),
            default_login_user=default_login_user(state),
            gps_row=gps_row(state), ts_row_time=timeserver_row(state), gps_name=gps_name(state),
            ts=ts, ts_row=tailscale_row(ts), ts_bound=bool(tailscale_address(ts["bridge_bind"])),
            up_row=update_row(state.get("update") or {}),
            busy=fetch_busy(state), notice=notice, password=password, once=once_token(),
            ssh=state.get("ssh") or {}, typed_name=typed_name), status

    def confirm(title, text, button, fields, tab="main", back="/"):
        """A page that asks first. back: where Cancel goes. Its form goes to
        the button's own address, wherever the page is shown (/shown/...)."""
        return render_template("confirm.html", tab=tab, head=head_of(g.state), action=request.path,
                               title=title, text=text, button=button, fields=fields, back=back)

    def refused(text):
        return main_page({"kind": "error", "text": text}, 400)

    @app.get("/")
    def main():
        return main_page()

    @app.post("/mode")
    def mode():
        want = request.form.get("mode", "")
        if want not in MODES:
            return refused("Unknown mode. Choose bridge, emulator, tci, varanny or standby.")
        if want == "bridge" and fetch_busy(g.state):
            return refused(busy_refusal(g.state))
        if want == "bridge" and g.state["modes"].get("bridge") != "active":
            block = bridge_block(g.state)
            if block:
                return refused(NO_QFT8)
        if want == "emulator" and not emulator_ready:
            return refused(NOT_BUILT)
        if want == "varanny" and g.state["modes"].get("varanny") != "active" \
                and not varanny_part(g.state)["installed"]:
            return refused(VARANNY_MISSING + ".")
        result = card.set_mode(want)
        if not result.ok:
            return main_page(notice_for(result), fresh=True)
        notice = None
        if want == "varanny":
            # Switching on found the radio itself: say which, or what Varanny
            # still waits for.
            try:
                g.state = card.state()
            except CardError:
                pass
            else:
                if g.state["modes"].get("varanny") == "active":
                    v = varanny_part(g.state)
                    notice = ({"kind": "wait", "text": "Varanny is On. Enter your callsign on the Varanny tab."}
                              if v["waiting"] == "callsign" else
                              {"kind": "wait", "text": "Varanny is On. No radio found: see the Varanny tab."}
                              if v["waiting"] == "radio" else
                              {"kind": "ok", "text": "Varanny is On. %s · %s. In RadioMail choose the modem %s."
                               % (v["name"], v["place"], v["modem"])})
        if want == "tci":
            # Switching on found the radio itself: say which, or that none was found.
            try:
                g.state = card.state()
            except CardError:
                pass
            else:
                if g.state["modes"].get("tci") == "active":
                    t = tci_part(g.state)
                    notice = ({"kind": "ok", "text": "TCI is On: TCIBridge. Set the radio up on its "
                                                     "page, port %d." % TCIBRIDGE_WEB_PORT}
                              if tcibridge_part(g.state)["chosen"] else
                              {"kind": "ok", "text": "TCI is On. %s · %s." % (t["name"], t["place"])}
                              if t["chosen"] else
                              {"kind": "wait", "text": "TCI is On. No radio found: see the TCI tab."})
        return main_page(notice, fresh=True)

    @app.post("/bridge-password")
    def bridge_password():
        action = request.form.get("action", "")
        if action not in ("show", "new", "set"):
            return refused("Unknown action.")
        if action in ("new", "set") and not g.state["qft8"].get("installed"):
            return refused(NO_QFT8)
        if action == "new" and request.form.get("confirm") != "yes":
            return confirm("Make a new bridge password?",
                           "qFT8 makes a new password and the old one stops working. "
                           "Every client that holds the old password has to be given the new one. "
                           "The bridge is stopped for this and started again if it was running.",
                           "Make a new password", {"action": "new", "once": once_token()})
        if action in ("new", "set") and not once_spend(request.form.get("once")):
            # This form sent again (a reload of its answer), or from a page
            # too old: nothing is changed.
            return main_page({"kind": "error", "text": STALE_FORM}, 400)
        if action == "set":
            result = card.bridge_password("set", request.form.get("password", ""))
        else:
            result = card.bridge_password(action)
        changed = action != "show"
        if not result.ok:
            return main_page(notice_for(result), fresh=changed)
        return main_page(password=result.out.strip(), fresh=changed)

    # The SSH page

    def ssh_page(notice=None, status=200, ssh_password=None, fresh=False):
        """The SSH page; also the answer to its buttons. ssh_password: the
        SSH password just made, drawn this once, in this answer only. fresh:
        an action may have changed the state, so it is read again (a plain
        read: a failed mode is left for the Main page to show)."""
        if ssh_password:
            g.direct = True  # the password page is the form's own answer
        if fresh:
            try:
                fresh_state()
            except CardError:
                if not ssh_password:
                    raise
                # The SSH password cannot be shown again: draw it with the
                # state from before the action.
        state = g.state
        return render_template(
            "ssh.html", tab="ssh", head=head_of(state), notice=notice,
            ssh=state.get("ssh") or {}, ssh_password=ssh_password,
            ssh_address=ssh_address(state), ssh_locked=ssh_locked_to(state),
            ssh_stopped=ssh_stopped(state),
            default_login_user=default_login_user(state)), status

    def ssh_refused(text):
        return ssh_page({"kind": "error", "text": text}, 400)

    @app.get("/ssh")
    def ssh():
        """Only where the tab is: elsewhere the unknown page's own 404, as
        the Tailscale page's while its switch is off."""
        if not ssh_page_offered(g.state):
            abort(404)
        return ssh_page()

    @app.post("/ssh")
    def ssh_login():
        """The SSH login of a card made from the image. generate: a
        password, SSH on, the password drawn this once (the card keeps only
        its hash). It is done once: these pages ask nobody who they are, so
        a second password would be anybody's for the asking; a forgotten one
        is replaced only after a factory reset. The helper refuses it itself;
        the check here only saves the call. A second generate gets the page
        with no notice: the box already says that the password is generated
        once. on, off: SSH switched, the password kept. Every answer is the
        SSH page."""
        action = request.form.get("action", "")
        ssh = g.state.get("ssh") or {}
        if action not in ("generate", "on", "off"):
            return ssh_refused("Unknown action.")
        if ssh_stopped(g.state):
            # Nothing could take effect: SSH starts only with Tailscale on.
            return ssh_refused("Tailscale is switched off on this card: SSH is stopped. "
                               "Switch Tailscale on first.")
        if not ssh.get("offered"):
            return ssh_refused("This card's SSH login is its owner's: it is not managed on this page.")
        if action == "generate" and ssh.get("generated"):
            return ssh_page(status=400)
        result = card.ssh_login(action)
        if not result.ok:
            if action == "generate" and SSH_GENERATED_ONCE in result.err:
                # Generated meanwhile from another browser: the state read
                # again shows it, and the box says the rest.
                return ssh_page(status=400, fresh=True)
            return ssh_page(notice_for(result), fresh=True)
        if action == "on":
            return ssh_page({"kind": "ok", "text": "SSH is on."}, fresh=True)
        if action == "off":
            return ssh_page({"kind": "ok", "text": "SSH is off. The password is kept."}, fresh=True)
        password = result.out.strip()
        if not password:
            return ssh_page({"kind": "error", "text": "SSH is on, but the card did not say the "
                             "password, and it cannot be generated again: do a factory reset."},
                            fresh=True)
        return ssh_page(ssh_password=password, fresh=True)

    @app.post("/bridge-name")
    def bridge_name():
        """The name is checked here by the helper's own rule first; a good one
        (or the empty one: the card's own name) goes to the helper on its
        standard input. No confirmation, as for Set password."""
        name = request.form.get("name")
        if name is None:
            # Only a field that is there and empty means the card's own name.
            return main_page({"kind": "error", "text": BAD_BRIDGE_NAME}, 400)
        if name and not BRIDGE_NAME_RE.fullmatch(name):
            return main_page({"kind": "error", "text": BAD_BRIDGE_NAME}, 400, typed_name=name)
        result = card.bridge_name(name)
        if not result.ok:
            return main_page(notice_for(result), fresh=True, typed_name=name)
        # The address follows the name: a page opened at the old .local name
        # would lose its way on a redirect. Then this answer names the new
        # addresses instead; opened by IP (or with the address unchanged),
        # back to the Main page as before.
        # The helper's words on a rename that went through (the address
        # could not be changed now): shown, not lost in a redirect.
        said = {"kind": "error", "text": result.err.strip()} if result.err.strip() else None
        earlier = g.state
        try:
            # A plain read: a failed mode is cleared only by the Main page,
            # which shows its reason.
            g.state = card.state()
        except CardError:
            # The words still reach the page, with the state from before.
            g.state = earlier
            return main_page(said) if said else redirect("/", 303)
        host = host_name(request.headers.get("Host"))
        if host in [h.lower() for h in g.state.get("hosts", []) if isinstance(h, str)]:
            return main_page(said) if said else redirect("/", 303)
        mdns, ip = addresses(g.state)
        links = ["http://%s" % a for a in (mdns, ip) if a]
        text = "The bridge is now called %s." % g.state.get("bridge", {}).get("name", name)
        if not links:
            text += " The card's pages are now at the card's IP address on this network."
        return message("The bridge has a new name", text,
                       200, links=links, links_lead="The card's pages are now at", notice=said)

    @app.post("/power")
    def power():
        action = request.form.get("action", "")
        words = {"reboot": ("Reboot", "Reboot the card?",
                            ("The bridge or emulator stops and starts again when the card is back."
                             if emulator_ready else
                             "The bridge stops and starts again when the card is back."),
                            "The card is restarting. Open this page again in a minute."),
                 "poweroff": ("Shut down", "Shut the card down?",
                              "It stays off until its power is unplugged and plugged in again.",
                              "The card is shutting down. Wait half a minute before you unplug it.")}
        if action not in words:
            return refused("Unknown action.")
        button, title, text, done = words[action]
        if request.form.get("confirm") != "yes":
            return confirm(title, text, button, {"action": action})
        result = card.power(action)
        if not result.ok:
            return main_page(notice_for(result))
        return message(button, done, 200)

    def reset_confirm(hint=None, status=200):
        return render_template("factory_reset.html", tab="main", head=head_of(g.state),
                               hint=hint), status

    @app.post("/factory-reset")
    def factory_reset():
        """The Main page's button asks; the confirm page sends the typed word,
        which must be RESET exactly. The helper is given the word itself
        (Card.factory_reset), never what was typed."""
        if request.form.get("confirm") != "yes":
            return reset_confirm()
        if request.form.get("word") != "RESET":
            return reset_confirm(RESET_HINT, 400)
        result = card.factory_reset()
        said = [l.rstrip() for l in (result.out + "\n" + result.err).splitlines()]
        no_sign_out = " " + NO_SIGN_OUT_SAID if NO_SIGN_OUT_LINE in said else ""
        if FREE_SPACE_LINE in said:
            no_sign_out += " " + FREE_SPACE_SAID
        if result.ok:
            return message("The card is resetting", RESETTING + no_sign_out, 200)
        # The helper says "the card restarts" once it has asked for the
        # restart; anything short of that left the card up as it was.
        if result is TIMED_OUT or "the card restarts" not in result.err:
            return main_page(notice_for(result), fresh=True)
        last = result.err.strip().splitlines()[-1]
        return message("The card is resetting", "%s Not every step went through: %s%s"
                       % (RESETTING, last, no_sign_out), 200)

    # The Wi-Fi page

    def fresh_state():
        """Read the state again after a change. These pages do not show the
        modes, so a failed mode is left for the Main page to show."""
        g.state = card.state()

    def wifi_page(notice=None, status=200, side=None, show_ap_password=False):
        """The page shows one side: "ap" (the card's own network) or "client"
        (the networks to join). The switch only asks for the other side
        (?as=ap, ?as=client): nothing is saved by it. side says which one an
        answer to a form shows; without either, the side the card is on.
        show_ap_password: the password page is the form's own answer."""
        if show_ap_password:
            g.direct = True
        net = g.state["network"]
        client_mode = net.get("mode") == "client"
        asked = side or request.args.get("as")
        showing = asked == "client" if asked in ("ap", "client") else client_mode
        return render_template("wifi.html", tab="wifi", head=head_of(g.state), net=net,
                               client_mode=client_mode, showing_client=showing,
                               leaving=leaving(net), open_at=open_after_join(net),
                               open_own=open_on_own_network(net),
                               show_ap_password=show_ap_password,
                               max_saved=MAX_SAVED_WIFI, notice=notice), status

    def then_reboot(title, text):
        """After a saved network: reboot, so that the choice made at boot is
        made again. The answer says what happens next."""
        result = card.power("reboot")
        if not result.ok:
            # The save or forget went through: show the state as it is now.
            try:
                fresh_state()
            except CardError:
                pass
            return wifi_page({"kind": "error", "text": "Saved, but the card did not reboot: "
                              + notice_for(result)["text"]})
        return message(title, text, 200)

    @app.get("/wifi")
    def wifi():
        return wifi_page()

    NO_NETWORK_CHOSEN = "Choose a network from the list or type its name."

    def saved_then_reboot(result, side, text):
        """After a save that went through: the reboot, and what happens next.
        One that did not: the page again, on the side it was saved from."""
        if not result.ok:
            fresh_state()
            return wifi_page(notice_for(result), side=side)
        return then_reboot("Saved: the card is restarting", text)

    @app.post("/wifi/save")
    def wifi_save():
        """"Save and reboot" on the Wi-Fi Client side: the card becomes a
        Wi-Fi Client. With a network and its password, that network is saved
        first. With neither, the card joins a network it has saved already;
        a network and a password are needed only when it has none."""
        # A typed name wins over one picked from the list. One that is empty
        # or only spaces counts as not typed; any other is passed on exactly
        # as typed, spaces at either end included.
        name = next((v for v in (request.form.get("name", ""), request.form.get("pick", ""))
                     if v.strip()), "")
        password = request.form.get("password", "")
        net = g.state["network"]
        saved = net.get("saved") or []
        joined_next = ("%s It joins one of its saved networks: join the same one on your phone or "
                       "computer and open %s. If the card cannot join one (out of range, a changed "
                       'password), it comes back as "%s" after a few minutes.'
                       % (leaving(net), open_after_join(net), ap_name(net)))
        if not name:
            # A password with no network is a slip, not a wish for a saved one.
            if password or not saved:
                return wifi_page({"kind": "error", "text": NO_NETWORK_CHOSEN}, 400, side="client")
        elif not password and not any(s.get("ssid") == name for s in saved):
            return wifi_page({"kind": "error", "text": "Type the password of the network you chose."},
                             400, side="client")
        if (password and len(saved) >= MAX_SAVED_WIFI
                and not any(s.get("ssid") == name for s in saved)):
            # The helper refuses it too; this saves the call and its wait.
            return wifi_page({"kind": "error", "text": "The card has %d Wi-Fi networks saved, the "
                              "most it keeps. Forget one first." % MAX_SAVED_WIFI}, 400, side="client")
        if not password:
            # Nothing new to save: the card joins a network it has saved.
            if net.get("mode") == "client":
                return wifi_page({"kind": "ok", "text": "Nothing to save: the card is a Wi-Fi Client "
                                  "already. To join another network, choose it and type its password."},
                                 side="client")
            return saved_then_reboot(card.wifi_mode("client"), "client", joined_next)
        return saved_then_reboot(
            card.wifi_save(name, password), "client",
            '%s Join your own network, "%s", on your phone or computer and open %s. '
            "If the card cannot join it (a wrong password, out of range), it comes back "
            'as "%s" after a few minutes.' % (leaving(net), name, open_after_join(net), ap_name(net)))

    @app.post("/wifi/scan")
    def wifi_scan():
        result = card.wifi_scan()
        fresh_state()
        # Scan again is only on the Wi-Fi Client side of the page.
        return wifi_page(None if result.ok else notice_for(result), side="client")

    @app.post("/wifi/ap/show")
    def wifi_ap_show():
        """The card's own network's password, drawn in place of the dots. It
        is in the state already: nothing is run."""
        return wifi_page(side="ap", show_ap_password=True)

    @app.post("/wifi/ap")
    def wifi_ap():
        """"Save and reboot" on the Access Point side: the card becomes an
        Access Point. A password left empty keeps the one it has; with the
        name unchanged too, only the switch is saved."""
        name = request.form.get("name", "")
        password = request.form.get("password", "")
        net = g.state["network"]
        where = "Join it on your phone or computer and open %s." % open_on_own_network(net)
        if not name:
            return wifi_page({"kind": "error", "text": "Type a name for the card's own network."},
                             400, side="ap")
        if not password and name == net.get("ap_name"):
            if net.get("mode") != "client":
                return wifi_page({"kind": "ok", "text": "Nothing to save: the card is an Access Point "
                                  "already, with this name and password."}, side="ap")
            return saved_then_reboot(
                card.wifi_mode("ap"), "ap",
                'The card comes back as an Access Point: its own network, "%s". %s' % (name, where))
        keep = net.get("ap_password") or ""
        if not password and not keep:
            return wifi_page({"kind": "error", "text": "Type a password for the card's own network."},
                             400, side="ap")
        # The helper also sets the card to Access Point.
        return saved_then_reboot(
            card.ap_save(name, password or keep), "ap",
            'The card comes back as an Access Point: its own network, now called "%s", with %s. %s'
            % (name, "the new password" if password else "the password it had", where))

    @app.post("/wifi/forget")
    def wifi_forget():
        uuid = request.form.get("id", "")
        entry = next((s for s in g.state["network"].get("saved", []) if s.get("id") == uuid), None)
        net = g.state["network"]
        # With no other network saved the card can only be its own network:
        # the switch is set to say so. A failure there is not fatal (a Wi-Fi
        # Client with nothing to join becomes its own network at boot anyway),
        # so it is not reported.
        last = not any(s.get("id") != uuid for s in net.get("saved", []))
        result = card.wifi_forget(uuid)
        if result.ok and last and net.get("mode") == "client":
            card.wifi_mode("ap")
        if last:
            after = ('After the reboot it is an Access Point: its own network, "%s". Join it on '
                     "your phone or computer and open %s." % (ap_name(net), open_on_own_network(net)))
        else:
            after = ("After the reboot it joins another saved network, or puts up its own, "
                     '"%s".' % ap_name(net))
        active = bool(entry and entry.get("active"))
        # The helper prints "reboot" when the card is on that network, also
        # when the state read before the forget did not say so.
        if result.ok and (active or result.out.strip() == "reboot"):
            return then_reboot("Forgotten: the card is restarting",
                               "The card was on that network. " + after)
        if not result.ok and active:
            # The forget did not finish, but it may have taken the card off
            # that network, and nothing else would bring it back before a
            # reboot. Unless a fresh state shows the card still on it, reboot.
            try:
                fresh_state()
                still_on = any(s.get("id") == uuid and s.get("active")
                               for s in g.state["network"].get("saved", []))
            except CardError:
                still_on = False
            if not still_on:
                said = notice_for(result)["text"]
                rebooted = card.power("reboot")
                if not rebooted.ok:
                    return message("Forget did not finish",
                                   "%s The card may have left that network, but it did not "
                                   "reboot: %s" % (said, notice_for(rebooted)["text"]),
                                   200, with_state=False)
                return message("Forget did not finish: the card is restarting",
                               "%s The card may have left that network, so it is restarting. %s"
                               % (said, after), 200, with_state=False)
            return wifi_page(notice_for(result), side="client")
        fresh_state()
        # The saved networks are on the Wi-Fi Client side of the page.
        if not result.ok:
            return wifi_page(notice_for(result), side="client")
        return wifi_page({"kind": "ok", "text": "Forgotten."}, side="client")

    # The qFT8 page

    def qft8_page(notice=None, status=200):
        q = g.state["qft8"]
        latest = q.get("latest", "")
        if not q.get("installed"):
            action = "install"
        elif q.get("unpacked") is False:
            action = "finish"  # its first run was cut short (a power cut)
        elif not latest:
            action = "unknown"
        elif latest == q.get("version"):
            action = "current"
        elif latest == q.get("previous"):
            action = "still"  # after a Go back: the latest is the kept version
        else:
            action = "update"
        return render_template(
            "qft8.html", tab="qft8", head=head_of(g.state), q=q, notice=notice,
            busy=fetch_busy(g.state), busy_line=busy_line(q), bar=progress_bar(q),
            removable=present(q), failure=failure_line(q),
            action=action, looked_up=ago(q.get("latest_age")),
            newer=newer(latest, q.get("tested", ""))), status

    def qft8_refused(text):
        return qft8_page({"kind": "error", "text": text}, 400)

    def qft8_after(result):
        """The page after an action: from a fresh state, with what the helper
        said if it did not do what was asked."""
        fresh_state()
        return qft8_page(None if result.ok else notice_for(result))

    @app.get("/qft8")
    def qft8():
        if needs_lookup(g.state):
            card.qft8_check()  # its answer is in the state; a failure is shown there too
            fresh_state()
        return qft8_page()

    @app.post("/qft8/check")
    def qft8_check():
        return qft8_after(card.qft8_check())

    @app.post("/qft8/fetch")
    def qft8_fetch():
        q = g.state["qft8"]
        # An install whose first run was cut short is finished at once: no
        # download when it is the latest, and the bridge password stays.
        if q.get("installed") and q.get("unpacked") is not False:
            latest = q.get("latest", "")
            if not latest:
                return qft8_refused("Look the latest version up first.")
            if latest == q.get("version"):
                return qft8_refused("qFT8 is up to date.")
            if latest == q.get("previous"):
                return qft8_refused('qFT8 %s is still on the card: press "Go back to %s".'
                                    % (latest, latest))
            if request.form.get("confirm") != "yes":
                return confirm("Update qFT8 to %s?" % latest,
                               "The bridge is switched off while the new version is downloaded "
                               "and installed, a few minutes, and comes back by itself. The "
                               "bridge password stays the same.", "Update", {}, tab="qft8",
                               back="/qft8")
        return qft8_after(card.qft8_fetch())

    # The Update tab

    def update_page(notice=None, status=200):
        up = g.state["update"]
        busy = up.get("fetch") in UPDATE_BUSY
        reason = up.get("fetch_reason") or ""
        return render_template(
            "update.html", tab="update", head=head_of(g.state), up=up, notice=notice, busy=busy,
            busy_line=update_busy_line(up), bar=progress_bar(up), looked_up=ago(up.get("latest_age")),
            failed=up.get("fetch") == "failed", failure="The last update failed: " + reason,
            fresh_flash=reason.startswith(FRESH_FLASH), releases=RELEASES_URL,
            installer_cmd=INSTALLER_CMD,
            offer=bool(up.get("newer") and up.get("has_file") and not up.get("installer_card"))
            and not busy and not fresh_flash_latest(up)), status

    def update_refused(text):
        return update_page({"kind": "error", "text": text}, 400)

    def update_wanted():
        """The Update tab's own addresses are there only while updates are on.
        Off, they lead to the Main page, drawn afresh (Sardar's call): an
        Update page that refreshes itself while the card restarts must not
        end on an error when the new version has updates switched off.
        Nothing is done."""
        if not update_on(g.state):
            abort(redirect("/", 303))

    @app.post("/update/switch")
    def update_switch():
        want = request.form.get("to", "")
        if want not in ("on", "off"):
            return refused("Unknown choice. Updates are switched on or off.")
        result = card.update_switch(want)
        return main_page(None if result.ok else notice_for(result), fresh=True)

    @app.post("/update/betas")
    def update_betas():
        update_wanted()
        want = request.form.get("to", "")
        if want not in ("on", "off"):
            return update_refused("Unknown choice. Betas are switched on or off.")
        if g.state["update"].get("fetch") in UPDATE_BUSY:
            return update_refused(UPDATE_BUSY_REFUSAL)
        result = card.update_betas(want)
        if result.ok:
            # The answer looked up was for the other choice: look again.
            card.update_check()  # a failure is shown in the state
        fresh_state()
        return update_page(None if result.ok else notice_for(result))

    @app.get("/update")
    def update():
        update_wanted()
        if g.state["update"].get("fetch") not in UPDATE_BUSY and needs_lookup(g.state, "update"):
            card.update_check()  # its answer is in the state; a failure is shown there too
            fresh_state()
        return update_page()

    @app.post("/update/check")
    def update_check():
        update_wanted()
        result = card.update_check()
        fresh_state()
        return update_page(None if result.ok else notice_for(result))

    @app.post("/update/start")
    def update_start():
        update_wanted()
        up = g.state["update"]
        # The helper makes these refusals too; the page makes them first, as it
        # does for qFT8, so nothing is asked of the card that cannot happen.
        if up.get("fetch") in UPDATE_BUSY:
            return update_refused(UPDATE_BUSY_REFUSAL)
        if up.get("installer_card"):
            return update_refused(INSTALLER_REFUSAL)
        if not up.get("latest"):
            return update_refused("look the latest release up first")
        if not up.get("newer"):
            return update_refused("the card is up to date")
        if not up.get("has_file"):
            return update_refused("this release has no update file")
        if request.form.get("confirm") != "yes":
            return confirm("Update to %s?" % up["latest"],
                           "The radio is put in standby, the card downloads and installs %s and "
                           "restarts: a few minutes. Settings, Wi-Fi, qFT8, the bridge password "
                           "and Tailscale are kept." % up["latest"], "Update", {}, tab="update",
                           back="/update")
        result = card.update_start()
        if not result.ok:
            fresh_state()
            return update_page(notice_for(result))
        return redirect("/update", 303)

    @app.post("/qft8/back")
    def qft8_back():
        previous = g.state["qft8"].get("previous", "")
        if not previous:
            return qft8_refused("There is no earlier version on the card.")
        if request.form.get("confirm") != "yes":
            return confirm("Go back to qFT8 %s?" % previous,
                           "The bridge is stopped for about a minute and started again. "
                           "The bridge password stays the same.", "Go back", {},
                           tab="qft8", back="/qft8")
        return qft8_after(card.qft8_back())

    @app.post("/qft8/remove")
    def qft8_remove():
        if fetch_busy(g.state):
            return qft8_refused(busy_refusal(g.state))
        if not present(g.state["qft8"]):
            return qft8_refused(NOT_INSTALLED)
        if request.form.get("confirm") != "yes":
            return confirm("Remove qFT8 from the card?",
                           "The bridge is switched off and qFT8 is deleted. The bridge password "
                           "and your settings are kept, so installing it again needs nothing new "
                           "on the clients.", "Remove", {}, tab="qft8", back="/qft8")
        result = card.qft8_remove()
        if not result.ok:
            return qft8_after(result)
        # The removal runs as a unit: its page shows it, refreshing.
        return redirect("/qft8", 303)

    # The Main page's Tailscale switch, and the Tailscale page. The page and
    # its buttons answer as an unknown address does while the switch is off.
    # There is no button that signs the card out or joins it to another
    # network: these pages ask nobody who they are.

    @app.post("/tailscale/switch")
    def tailscale_switch():
        want = request.form.get("to", "")
        if want not in ("on", "off"):
            return refused("Unknown choice. Tailscale is switched on or off.")
        # Off on a joined card asks first: it may be the connection the
        # request came by, and only the card's own Wi-Fi can switch it on again.
        if (want == "off" and tailscale_part(g.state)["joined"]
                and request.form.get("confirm") != "yes"):
            return confirm("Switch Tailscale off?",
                           "Switching Tailscale off ends every connection through Tailscale, this one "
                           "included if you came that way. It can be switched on again only from the "
                           "card's own Wi-Fi. SSH is stopped until Tailscale is switched on again.",
                           "Switch Tailscale off", {"to": "off"})
        result = card.tailscale(want)
        return main_page(None if result.ok else notice_for(result), fresh=True)

    def tailscale_page(notice=None, status=200):
        t = tailscale_part(g.state)
        busy = tailscale_busy(t)
        link = sign_in_link(t)
        approval = not t["joined"] and t["state"] == "needs-approval"
        # A joined card whose daemon is stopped ("starting") is not waited for.
        refresh = (busy or bool(link) or (not t["joined"] and t["state"] in (
            "needs-approval", "starting", "connected", "offline")))
        latest, version = t["latest"], t["version"]
        if not t["installed"]:
            action = "install"
        elif not latest:
            action = "unknown"
        elif newer(latest, version):
            action = "update"
        else:
            action = "current"
        reason = "" if t["joined"] else t["join_reason"]
        bind = tailscale_address(t["bridge_bind"])
        bridge = ("listens on Tailscale only" if bind else
                  "not limited to Tailscale" if t["bridge_bind"] == "all" else "not running")
        pages = "answers through Tailscale only" if t["web_only"] is True else "answers on the Wi-Fi too"
        q = g.state.get("qft8") or {}
        connect = (t["installed"] and not t["joined"] and not busy and not link and not reason
                   and t["state"] in ("needs-login", "starting"))
        return render_template(
            "tailscale.html", tab="tailscale", head=head_of(g.state), t=t, notice=notice,
            busy=busy, refresh=refresh, busy_line=ts_busy_line(t), bar=progress_bar(t),
            failure=ts_failure_line(t), action=action, looked_up=ago(t["latest_age"]),
            newer_than_tested=newer(latest, t["tested"]), link=link, approval=approval,
            reason=reason, connect=connect, state_text=TS_STATES.get(t["state"], t["state"]),
            bridge=bridge, pages=pages, pages_example=pages_example(g.state),
            update_qft8=bool(q.get("installed")) and not t["qft8_binds"],
            on_wifi=g.state.get("network", {}).get("on") == "client"), status

    def tailscale_refused(text):
        return tailscale_page({"kind": "error", "text": text}, 400)

    def tailscale_after(result):
        """The page after an action: from a fresh state, with what the helper
        said if it did not do what was asked."""
        fresh_state()
        return tailscale_page(None if result.ok else notice_for(result))

    def tailscale_wanted():
        """The Tailscale page's own addresses are there only while it is on;
        off, they lead to the Main page and nothing is done, as the Update
        tab's."""
        if tailscale_part(g.state)["switch"] is not True:
            abort(redirect("/", 303))
        return tailscale_part(g.state)

    @app.get("/tailscale")
    def tailscale():
        tailscale_wanted()
        if g.state.get("network", {}).get("on") == "client" and needs_lookup(g.state, "tailscale"):
            card.tailscale("check")  # its answer is in the state; a failure is shown there too
            fresh_state()
        return tailscale_page()

    @app.post("/tailscale/check")
    def tailscale_check():
        tailscale_wanted()
        return tailscale_after(card.tailscale("check"))

    @app.post("/tailscale/install")
    def tailscale_install():
        """Install, and Update when it is installed (which asks first)."""
        t = tailscale_wanted()
        if tailscale_busy(t):
            return tailscale_refused(TS_BUSY)
        if t["installed"]:
            latest = t["latest"]
            if not latest:
                return tailscale_refused("Look the latest version up first.")
            if not newer(latest, t["version"]):
                return tailscale_refused("Tailscale is up to date.")
            if request.form.get("confirm") != "yes":
                return confirm("Update Tailscale to %s?" % latest,
                               "Tailscale is stopped while the new version is downloaded and "
                               "installed, a few minutes, and started again by itself. A bridge "
                               "that listens on Tailscale restarts.", "Update", {}, tab="tailscale",
                               back="/tailscale")
        return tailscale_after(card.tailscale("start-install"))

    @app.post("/tailscale/connect")
    def tailscale_connect():
        """Joins once. A card that has joined is refused here as the helper
        refuses it: there is no second join and no leaving."""
        t = tailscale_wanted()
        if t["joined"]:
            return tailscale_refused("This card has already joined a Tailscale network; only a "
                                     "factory reset allows another.")
        if not t["installed"]:
            return tailscale_refused("Tailscale is not installed.")
        if tailscale_busy(t):
            return tailscale_refused(TS_BUSY)
        return tailscale_after(card.tailscale("connect"))

    # The Sound page: every USB sound device's levels, read from the sound
    # helper each time the page is drawn, and qFT8's own transmit level.

    # The Main page's GPS and Time server switches, and the GPS tab. The tab
    # and its port choice answer as an unknown address does while GPS is off.
    # The port choice only names a port: the helper decides whether it may be
    # a GPS port. These pages grant nobody anything.

    def switched(want, name):
        if want not in ("on", "off"):
            return refused("Unknown choice. %s is switched on or off." % name)
        return None

    @app.post("/gps/switch")
    def gps_switch():
        want = request.form.get("to", "")
        bad = switched(want, "GPS")
        if bad:
            return bad
        both = want == "off" and timeserver_part(g.state)["switch"]
        result = card.gps(want)
        if not result.ok:
            return main_page(notice_for(result), fresh=True)
        notice = {"kind": "ok", "text": "The time server was switched off too."} if both else None
        return main_page(notice, fresh=True)

    @app.post("/timeserver/switch")
    def timeserver_switch():
        want = request.form.get("to", "")
        bad = switched(want, "The time server")
        if bad:
            return bad
        also = want == "on" and not gps_part(g.state)["switch"]
        result = card.gps("timeserver-" + want)
        if not result.ok:
            return main_page(notice_for(result), fresh=True)
        notice = {"kind": "ok", "text": "GPS was switched on too."} if also else None
        return main_page(notice, fresh=True)

    def gps_page(notice=None, status=200):
        g_ = gps_part(g.state)
        best = g_["best"]
        t = timeserver_part(g.state)
        tr = t["tracking"]
        if not t["switch"]:
            time_line = "time server is off"
        elif tr.get("synced") is True:
            time_line = timeserver_row(g.state)["line"]
            if time_line == "from GPS (PPS)":
                time_line = "from GPS, with PPS"
            off = tr.get("offset")
            if isinstance(off, (int, float)) and not isinstance(off, bool):
                time_line += " · offset %.6f s" % abs(off)
        else:
            time_line = timeserver_row(g.state)["line"]
        using = None
        if best:
            fix = "%dD fix" % best["mode"] if best.get("mode") in (2, 3) else "no fix"
            using = " · ".join([best["label"], fix] + (
                [g_["grid"]] if g_["grid"] else []) + ([gps_position(g_)] if gps_position(g_) else []) + (
                ["%d sat" % best["sats"]] if isinstance(best.get("sats"), int) else []))
        sources = [{"name": s["label"] + (" · " + GPS_KIND_WORDS[s["kind"]] if s.get("kind") in GPS_KIND_WORDS else ""),
                    "label": s["label"],
                    "state": source_state(s), "sats": s.get("sats"),
                    "qmx_hint": s.get("kind") == "qmx" and s.get("state") == "no-data"}
                   for s in g_["sources"]]
        return render_template(
            "gps.html", tab="gps", head=head_of(g.state), notice=notice, g=g_, using=using,
            time_line=time_line, sources=sources, qmx_hint=QMX_HINT,
            choices=gps_port_choices(g.state, g_)), status

    @app.get("/gps")
    def gps_tab():
        if not gps_part(g.state)["switch"]:
            abort(redirect("/", 303))
        return gps_page()

    @app.post("/gps/port")
    def gps_port_save():
        if not gps_part(g.state)["switch"]:
            abort(redirect("/", 303))
        port = request.form.get("port", "")
        if not port or len(port) > 256 or not port.isprintable():
            return gps_page({"kind": "error", "text": "Choose a port, or none."}, 400)
        result = card.gps_port(port)
        fresh_state()
        return gps_page({"kind": "ok", "text": "Saved."} if result.ok else notice_for(result))

    def read_sound():
        """(devices, notice): the devices now, or None and what to say."""
        result = card.sound_list()
        if not result.ok:
            return None, notice_for(result)
        devices = sound_devices(result)
        if devices is None:
            return None, {"kind": "error", "text": SOUND_UNREADABLE}
        return devices, None

    def sound_page(notice=None, status=200, devices=None):
        """devices: a list just read, to draw from; otherwise it is read."""
        if devices is None:
            devices, failed = read_sound()
            notice = notice or failed
        return render_template("sound.html", tab="sound", head=head_of(g.state), notice=notice,
                               devices=devices,
                               tx_volume=g.state.get("bridge", {}).get("tx_volume")), status

    @app.get("/sound")
    def sound():
        return sound_page()

    @app.post("/sound/save")
    def sound_save():
        devices, failed = read_sound()
        if devices is None:
            return sound_page(failed)
        name = request.form.get("card", "")
        device = next((d for d in devices if d["card"] == name), None)
        reason, lines = sound_lines(device, request.form) if device else ("changed", None)
        if reason == "changed" or (reason is None and not lines):
            return sound_page({"kind": "error", "text": SOUND_CHANGED}, 400, devices)
        if reason == "level":
            return sound_page({"kind": "error", "text": BAD_LEVEL}, 400, devices)
        result = card.sound_set(device["card"], lines)
        said = result.out.strip()
        if not result.ok:
            failed = notice_for(result)
            if result.err.strip() and said:
                # The levels may have been kept and handed over all the same.
                failed["text"] += "\n" + said
            return sound_page(failed)
        return sound_page({"kind": "ok", "text": "Saved." + ("\n" + said if said else "")})

    @app.post("/sound/tx-level")
    def sound_tx_level():
        value = request.form.get("level", "").strip()
        if not TX_LEVEL_RE.fullmatch(value):
            return sound_page({"kind": "error", "text": BAD_TX_LEVEL}, 400)
        result = card.sound_tx_level(int(value))
        fresh_state()  # the saved level is read again
        return sound_page({"kind": "ok", "text": "Saved."} if result.ok else notice_for(result))

    # The TCI tab: what TCI serves and how it was found, the found list, the
    # radio choice (Save) and Detect again. Only while TCI is on or failed.

    def tb_part():
        return tcibridge_part(g.state, host_name(request.headers.get("Host")))

    def tci_page(notice=None, status=200):
        state = g.state
        if not tci_shown(state):
            return message("TCI", TCI_OFF, 200, tabs=True)
        return render_template("tci.html", tab="tci", head=head_of(state), notice=notice,
                               tci=tci_part(state), tb=tb_part(),
                               tb_not_installed=TB_NOT_INSTALLED), status

    def tci_refused(text):
        return tci_page({"kind": "error", "text": text}, 400)

    @app.get("/tci")
    def tci_get():
        return tci_page()

    @app.post("/tci/choose")
    def tci_choose():
        if not tci_shown(g.state):
            return tci_page()
        if tb_part()["chosen"]:
            return tci_refused(TB_CHOSEN_REFUSAL)
        choice = request.form.get("choice", "")
        if choice not in tci_part(g.state)["values"]:
            return tci_page({"kind": "error", "text": "Choose Automatic or one of the radios listed."}, 400)
        was_on = g.state["modes"].get("tci") == "active"
        result = card.tci_save(choice)
        fresh_state()
        if not result.ok:
            return tci_page(notice_for(result))
        text = "Saved. The TCI Server was restarted with this radio." if was_on else "Saved."
        return tci_page({"kind": "ok", "text": text})

    @app.post("/tci/detect")
    def tci_detect():
        if not tci_shown(g.state):
            return tci_page()
        if tb_part()["chosen"]:
            return tci_refused(TB_CHOSEN_REFUSAL)
        result = card.tci_detect()
        fresh_state()
        if not result.ok:
            return tci_page(notice_for(result))
        t = tci_part(g.state)
        if t["chosen"]:
            return tci_page({"kind": "ok", "text": "Found %s · %s." % (t["name"], t["place"])})
        return tci_page({"kind": "wait", "text": "No radio found."})

    # TCIBridge (beta) on the TCI tab: which server TCI runs, and TCIBridge's
    # install, update and removal. Its forms exist while the tab does.

    @app.post("/tci/server")
    def tci_server():
        if not tci_shown(g.state):
            return tci_page()
        tb = tb_part()
        if tb["busy"]:
            return tci_refused(TB_BUSY_REFUSAL)
        server = request.form.get("server", "")
        if server not in ("link705", "tcibridge"):
            return tci_refused("Choose Link705 or TCIBridge.")
        if (server == "tcibridge") == tb["chosen"]:
            return tci_page({"kind": "ok", "text": "%s is the TCI server already."
                             % ("TCIBridge" if tb["chosen"] else "Link705")})
        if server == "tcibridge" and not tb["installed"]:
            return tci_refused("TCIBridge is not installed: install it first.")
        result = card.tcibridge("use-" + server)
        fresh_state()
        if not result.ok:
            return tci_page(notice_for(result))
        if server == "link705":
            return tci_page({"kind": "ok", "text": "Saved. TCI now runs the card's own server."})
        page = tb_part()["page"]
        return tci_page({"kind": "ok", "text": "Saved. TCI now runs TCIBridge. Set the radio up on its page"
                         + (": " + page if page else ", port %d." % TCIBRIDGE_WEB_PORT)})

    @app.post("/tci/tcibridge/install")
    def tci_tcibridge_install():
        """Install, and Update when it is installed (which asks first)."""
        if not tci_shown(g.state):
            return tci_page()
        tb = tb_part()
        if tb["busy"]:
            return tci_refused(TB_BUSY_REFUSAL)
        if tb["installed"]:
            if not tb["outdated"]:
                return tci_refused("TCIBridge %s is installed already." % tb["version"])
            if request.form.get("confirm") != "yes":
                return confirm("Update TCIBridge to %s?" % tb["pinned"],
                               "The TCI server stops for a moment while TCIBridge is replaced. "
                               "The radio set on its page is kept.",
                               "Update", {}, tab="tci", back="/tci")
        result = card.tcibridge("start-install")
        fresh_state()
        return tci_page(None if result.ok else notice_for(result))

    @app.post("/tci/tcibridge/remove")
    def tci_tcibridge_remove():
        if not tci_shown(g.state):
            return tci_page()
        tb = tb_part()
        if tb["busy"]:
            return tci_refused(TB_BUSY_REFUSAL)
        if not tb["present"]:
            return tci_refused("TCIBridge is not on the card.")
        if request.form.get("confirm") != "yes":
            return confirm("Remove TCIBridge from the card?",
                           "TCI goes back to the card's own server. TCIBridge and the radio set "
                           "on its page are deleted from the card.",
                           "Remove", {}, tab="tci", back="/tci")
        result = card.tcibridge("remove")
        fresh_state()
        if not result.ok:
            return tci_page(notice_for(result))
        return tci_page({"kind": "ok", "text": "TCIBridge was removed."})

    # The Varanny tab: what Varanny serves, where RadioMail connects, the
    # callsign, the found list (read only) and Detect again. Only while
    # Varanny is on or failed. The radio is TCI's: it is pinned on the TCI tab.

    def varanny_page(notice=None, status=200, typed=None):
        """typed: what was typed into the callsign field, drawn in it again."""
        state = g.state
        if not varanny_shown(state):
            return message("Varanny", VARANNY_OFF, 200, tabs=True)
        v = varanny_part(state)
        return render_template("varanny.html", tab="varanny", head=head_of(state), notice=notice,
                               v=v, call=v["call"] if typed is None else typed), status

    @app.get("/varanny")
    def varanny_get():
        return varanny_page()

    @app.post("/varanny/call")
    def varanny_call():
        if not varanny_shown(g.state):
            return varanny_page()
        typed = request.form.get("call")
        call = call_typed(typed)
        if call is None:
            return varanny_page({"kind": "error", "text": NOT_A_CALL}, 400, typed=typed or "")
        result = card.varanny_save_call(call)
        fresh_state()
        if isinstance(result, Refused):
            return varanny_page(notice_for(result), 400, typed=typed)
        if not result.ok:
            return varanny_page(notice_for(result), typed=typed)
        return varanny_page({"kind": "ok", "text": "Saved."})

    @app.post("/varanny/detect")
    def varanny_detect():
        if not varanny_shown(g.state):
            return varanny_page()
        result = card.tci_detect()
        fresh_state()
        if not result.ok:
            return varanny_page(notice_for(result))
        v = varanny_part(g.state)
        if v["serving"]:
            return varanny_page({"kind": "ok", "text": "Found %s · %s." % (v["name"], v["place"])})
        return varanny_page({"kind": "wait", "text": "No radio found."})

    # The Initialize page: the emulator's radio, hidden with the emulator,
    # which talks to one radio and needs it chosen. The bridge needs no radio
    # settings. The TCI server's radio is on the TCI tab.

    def hidden():
        return message("Not here yet", HIDDEN, 404, tabs=True)

    def initialize_page(notice=None, status=200, found=None):
        """found: {"cat": path} from find-ports, chosen in the
        form instead of the saved ports (nothing is saved)."""
        state = g.state
        radio = state["radio"]
        models = [m for m in state.get("models", []) if m.get("emulator", True)]
        model = model_of(state) or (models[0] if models else None)
        ports = list(state.get("ports", []))
        listed = {p.get("path") for p in ports}
        for path in (found or {}).values():
            if path not in listed:
                ports.append({"path": path, "label": path, "present": True})
                listed.add(path)
        bauds = []
        baud = radio.get("cat_baud")
        if model:
            bauds = model.get("bauds") or [model.get("default_baud", 9600)]
            if not radio.get("model") or baud not in bauds:
                baud = model.get("default_baud", bauds[0])
        # Each choice is what Find reported for that role, or else the saved
        # one. A radio port that is neither found nor saved is left for the
        # person to choose: no real port is preselected for them.
        found = found or {}
        cat = found.get("cat") or radio.get("cat_device", "")
        return render_template(
            "initialize.html", tab="initialize", head=head_of(state), notice=notice,
            models=models, model=model, ports=ports, bauds=bauds, baud=baud,
            cat=cat, cat_listed=cat in listed,
            present=[p for p in ports if p.get("present")],
            no_ports=not state.get("ports")), status

    @app.get("/initialize")
    def initialize():
        if not emulator_ready:
            return hidden()
        return initialize_page()

    @app.post("/initialize/find")
    def initialize_find():
        if not emulator_ready:
            return hidden()
        result = card.find_ports()
        if not result.ok:
            return initialize_page(notice_for(result))
        found = {}
        for line in result.out.splitlines():
            role, _, path = line.strip().partition(" ")
            if role == "cat" and path:
                found[role] = path.strip()
        roles = (("cat", "The radio's port"),)
        labels = {p.get("path"): p.get("label") for p in g.state.get("ports", [])}
        said = []
        for role, what in roles:
            if role in found:
                said.append("%s is %s." % (what, labels.get(found[role], found[role])))
            else:
                said.append("%s was not found; the list shows the saved choice." % what)
        said.append("Nothing is saved until you press Save.")
        kind = "ok" if len(found) == len(roles) else "wait"
        return initialize_page({"kind": kind, "text": " ".join(said)}, found=found)

    @app.post("/initialize/save")
    def initialize_save():
        if not emulator_ready:
            return hidden()
        try:
            baud = int(request.form.get("baud", ""), 10)
        except ValueError:
            return initialize_page({"kind": "error", "text": "The baud rate must be a whole number."},
                                   400)
        result = card.radio_save(request.form.get("model", ""), request.form.get("radio_port", ""),
                                 baud)
        fresh_state()
        if not result.ok:
            return initialize_page(notice_for(result))
        answer = result.out.strip()
        if answer == "answered":
            notice = {"kind": "ok", "text": "Saved: the radio answered."}
        elif answer == "no-answer":
            notice = {"kind": "wait", "text": "no answer on this port: is the radio on? Saved anyway"}
        else:
            notice = {"kind": "ok", "text": "Saved."}
        return initialize_page(notice)

    return app
