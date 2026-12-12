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
import stat
from urllib.parse import urlsplit

from flask import Flask, g, redirect, render_template, request

from .card import TIMED_OUT, Card, CardError

MODES = ("bridge", "emulator", "standby")
FETCH_BUSY = ("downloading", "checking", "installing", "removing")

STILL_WORKING = "The card is still working on it. Look again in a minute."
NO_QFT8 = "qFT8 is not installed yet: install it on the qFT8 page."
INSTALLING = "qFT8 is being installed. Wait until it is done."
REMOVING = "qFT8 is being removed. Wait until it is done."
NOT_INSTALLED = "qFT8 is not installed."
RESET_HINT = "Type RESET, in capital letters, to confirm."
RESETTING = ('In about a minute it comes up as its own network "Link-705" with the password '
             '"abcdefgh". Join it and open http://10.42.0.1.')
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
    return {"bridge": bridge, "emulator": emulator}


def running_line(state, with_emulator):
    """The state part of the line under the title: the bridge's, or the
    emulator's when it is the one running (or failed while the bridge is
    off)."""
    shown = shown_modes(state, with_emulator)
    bridge, emulator = shown["bridge"], shown["emulator"]
    if bridge == "active":
        return state_words("Bridge", bridge)
    if emulator == "active":
        return state_words("Emulator", emulator)
    if bridge == "failed":
        return state_words("Bridge", bridge)
    if emulator == "failed":
        return state_words("Emulator", emulator)
    return state_words("Bridge", "inactive")


IPV4_RE = re.compile(r"(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])(?:\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])){3}")


def addresses(state):
    """(the name avahi answers to, the card's first IPv4 address that is
    neither loopback nor link-local), each "" when there is none."""
    mdns = state.get("network", {}).get("mdns") or ""
    ip = next((h for h in state.get("hosts", []) if isinstance(h, str) and IPV4_RE.fullmatch(h)
               and not h.startswith(("127.", "169.254."))), "")
    return mdns, ip


def address_line(state):
    """The Address row: the name avahi answers to and, after " or ", the
    card's first IPv4 address; either alone; with neither, its first IPv6
    address in square brackets; "not on a network" with none."""
    line = " or ".join(a for a in addresses(state) if a)
    if line:
        return line
    v6 = next((h for h in state.get("hosts", []) if isinstance(h, str) and ":" in h and h != "::1"), "")
    return "[%s]" % v6 if v6 else "not on a network"


def ssh_address(state):
    """Where to log in for the public-login warning: the mDNS name, else the
    IPv4 address, else words."""
    mdns, ip = addresses(state)
    return mdns or ip or "this card's address"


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


def fetch_busy(state):
    """Whether qFT8 is being downloaded, checked, installed or removed."""
    return state["qft8"].get("fetch") in FETCH_BUSY


def busy_refusal(state):
    """What a change refused while qFT8 is busy says."""
    return REMOVING if state["qft8"].get("fetch") == "removing" else INSTALLING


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


def needs_lookup(state):
    """Whether the qFT8 page should look the latest release up before it is
    drawn: never while an install runs; when it never was, or the answer is
    old, or there was none a minute ago."""
    q = state["qft8"]
    age = q.get("latest_age")
    if fetch_busy(state):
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
    """version_file: where the card's version is read, once, here (the tests
    give their own)."""
    app = Flask(__name__)
    version = read_card_version(version_file)
    app.jinja_env.trim_blocks = True
    app.jinja_env.lstrip_blocks = True
    card = Card() if card is None else card

    @app.context_processor
    def pages_know_the_emulator():
        # The tab row (base.html) shows Initialize only with the emulator.
        return {"emulator_ready": emulator_ready, "version": version, "callsign": CALLSIGN,
                "copyright_year": COPYRIGHT_YEAR}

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
            for prefix, page in (("/wifi/", "/wifi"), ("/sound/", "/sound"),
                                 ("/qft8/", "/qft8"), ("/initialize/", "/initialize"),
                                 ("/bridge-name", "/")):
                if request.path.startswith(prefix):
                    return redirect(page, 303)
            return redirect("/", 303)
        return message("Not possible", WRONG_METHOD, 405, tabs=True)

    @app.after_request
    def headers(response):
        for k, v in HEADERS.items():
            response.headers[k] = v
        return response

    def main_page(notice=None, status=200, password=None, fresh=False, typed_name=None,
                  ssh_password=None):
        """The Main page. typed_name: what was typed into the bridge's name,
        drawn in its field again. ssh_password: the SSH password just made,
        drawn this once. fresh: an action may have changed the state, so it is
        read again. It is also read again when a mode has failed, this time
        clearing the failure, because this page now shows its reason once."""
        modes = g.state.get("modes", {})
        if fresh or "failed" in (modes.get("bridge"), modes.get("emulator")):
            try:
                g.state = card.state(clear_failed=True)
            except CardError:
                if not password and not ssh_password:
                    raise
                # A new password must not be lost from view: every client
                # needs it, and the SSH password cannot be shown again. Draw
                # it with the state from before the action.
        state = g.state
        model = model_of(state)
        port = next((p for p in state.get("ports", [])
                     if p.get("path") == state["radio"].get("cat_device")), None)
        return render_template(
            "main.html", tab="main", head=head_of(state), state=state,
            modes=state["modes"], qft8=state["qft8"], bridge=state["bridge"],
            radio=state["radio"], model=model, port=port,
            bridge_block=bridge_block(state), emulator_ready=emulator_ready,
            address=address_line(state), mode_state=mode_state,
            shown=shown_modes(state, emulator_ready),
            default_login_user=state.get("default_login_user") if state.get("default_login") is True else None,
            ssh_address=ssh_address(state),
            busy=fetch_busy(state), notice=notice, password=password,
            ssh=state.get("ssh") or {}, ssh_password=ssh_password,
            typed_name=typed_name), status

    def confirm(title, text, button, fields, tab="main", back="/"):
        """A page that asks first. back: where Cancel goes."""
        return render_template("confirm.html", tab=tab, head=head_of(g.state),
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
            return refused("Unknown mode. Choose bridge, emulator or standby.")
        if want == "bridge" and fetch_busy(g.state):
            return refused(busy_refusal(g.state))
        if want == "bridge" and g.state["modes"].get("bridge") != "active":
            block = bridge_block(g.state)
            if block:
                return refused(NO_QFT8)
        if want == "emulator" and not emulator_ready:
            return refused(NOT_BUILT)
        result = card.set_mode(want)
        return main_page(None if result.ok else notice_for(result), fresh=True)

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
                           "Make a new password", {"action": "new"})
        if action == "set":
            result = card.bridge_password("set", request.form.get("password", ""))
        else:
            result = card.bridge_password(action)
        changed = action != "show"
        if not result.ok:
            return main_page(notice_for(result), fresh=changed)
        return main_page(password=result.out.strip(), fresh=changed)

    @app.post("/ssh")
    def ssh_login():
        """The SSH login of a card made from the image. generate: a
        password, SSH on, the password drawn this once (the card keeps only
        its hash). It is done once: these pages ask nobody who they are, so
        a second password would be anybody's for the asking; a forgotten one
        is replaced only after a factory reset. The helper refuses it itself;
        the check here only saves the call. A second generate gets the page
        with no notice: the box already says that the password is generated
        once. on, off: SSH switched, the password kept."""
        action = request.form.get("action", "")
        ssh = g.state.get("ssh") or {}
        if action not in ("generate", "on", "off"):
            return refused("Unknown action.")
        if not ssh.get("offered"):
            return refused("This card's SSH login is its owner's: it is not managed on this page.")
        if action == "generate" and ssh.get("generated"):
            return main_page(status=400)
        result = card.ssh_login(action)
        if not result.ok:
            if action == "generate" and SSH_GENERATED_ONCE in result.err:
                # Generated meanwhile from another browser: the state read
                # again shows it, and the box says the rest.
                return main_page(status=400, fresh=True)
            return main_page(notice_for(result), fresh=True)
        if action == "on":
            return main_page({"kind": "ok", "text": "SSH is on."}, fresh=True)
        if action == "off":
            return main_page({"kind": "ok", "text": "SSH is off. The password is kept."}, fresh=True)
        password = result.out.strip()
        if not password:
            return main_page({"kind": "error", "text": "SSH is on, but the card did not say the "
                              "password, and it cannot be generated again: do a factory reset."},
                             fresh=True)
        return main_page(ssh_password=password, fresh=True)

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
        if result.ok:
            return message("The card is resetting", RESETTING, 200)
        # The helper says "the card restarts" once it has asked for the
        # restart; anything short of that left the card up as it was.
        if result is TIMED_OUT or "the card restarts" not in result.err:
            return main_page(notice_for(result), fresh=True)
        last = result.err.strip().splitlines()[-1]
        return message("The card is resetting", "%s Not every step went through: %s" % (RESETTING, last),
                       200)

    # The Wi-Fi page

    def fresh_state():
        """Read the state again after a change. These pages do not show the
        modes, so a failed mode is left for the Main page to show."""
        g.state = card.state()

    def wifi_page(notice=None, status=200, side=None, show_ap_password=False):
        """The page shows one side: "ap" (the card's own network) or "client"
        (the networks to join). The switch only asks for the other side
        (?as=ap, ?as=client): nothing is saved by it. side says which one an
        answer to a form shows; without either, the side the card is on."""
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

    # The Sound page: every USB sound device's levels, read from the sound
    # helper each time the page is drawn, and qFT8's own transmit level.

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

    # The Initialize page: hidden with the emulator, which talks to one
    # radio and needs it chosen. The bridge needs no radio settings.

    def hidden():
        return message("Not here yet", HIDDEN, 404, tabs=True)

    def initialize_page(notice=None, status=200, found=None):
        """found: {"cat": path, "gps": path} from find-ports, chosen in the
        form instead of the saved ports (nothing is saved)."""
        state = g.state
        radio = state["radio"]
        models = state.get("models", [])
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
        gps = found.get("gps") or radio.get("gps_device", "") or "none"
        return render_template(
            "initialize.html", tab="initialize", head=head_of(state), notice=notice,
            models=models, model=model, ports=ports, bauds=bauds, baud=baud,
            cat=cat, cat_listed=cat in listed, gps=gps,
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
            if role in ("cat", "gps") and path:
                found[role] = path.strip()
        roles = (("cat", "The radio's port"), ("gps", "The GPS's port"))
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
        gps = request.form.get("gps_port", "") or "none"
        result = card.radio_save(request.form.get("model", ""), request.form.get("radio_port", ""),
                                 baud, gps)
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
