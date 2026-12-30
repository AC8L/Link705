"""The card's pages as fingerprints: one line for each page in each state.

    <sha256>  <state> <method> <path> [<why it is refused>]

card-pages.sha256 holds these lines for the pages a card has. test_editions.py
holds the pages to that file, so that work for another edition cannot change
the card's. When a change of the card's pages is meant, look at the pages it
names and renew the file from the repository's top folder:

    .venv/bin/python web/tests/card_pages.py > web/tests/card-pages.sha256

A fingerprint covers the status, the headers this program sets and every byte
of the page. Tokens, the clock, the version and Hamlib's list are fixed.
"""
import hashlib
import sys
import tempfile
from pathlib import Path
from unittest import mock

from conftest import CAT, Client, FakeCard, default_sound, default_state

from link705web import app as web
from link705web.card import CardError

RECORD = Path(__file__).with_name("card-pages.sha256")
HEADERS = ("Content-Type", "Location", "Allow", *web.HEADERS)
FOREIGN = "evil.example"
# More than Flask takes in one field of a form (500 kB).
TOO_LARGE = "x" * 600_000

RADIO = {"name": "Icom IC-7300", "cat_device": CAT, "cat_baud": 19200, "chosen": True, "place": "usb"}
SAVED = {"rig_model": 3073, "rig_name": "Icom IC-7300", "serial_port": CAT, "baud_rate": 19200,
         "ptt_type": "RIG", "audio_device": "Device"}


def with_radio(state):
    state["radio_tab"].update(
        saved=dict(SAVED), ports=[{"value": CAT, "label": CAT.replace("/dev/serial/by-id", "/run/link705-tci/ports")}],
        sounds=[{"value": "Device", "label": "USB PnP Sound Device (plughw:Device,0)"}])


def bridge_on(state, card):
    state["modes"]["bridge"] = "active"


def tci_on(state, card):
    state["modes"]["tci"] = "active"
    state["tci"] = dict(RADIO)
    with_radio(state)


def tci_failed(state, card):
    state["modes"].update(tci="failed", tci_error="no radio answered on its port")


def varanny_on(state, card):
    state["modes"]["varanny"] = "active"
    state["varanny"].update(call="AC8L", radio=dict(RADIO))
    with_radio(state)


def varanny_waiting(state, card):
    varanny_on(state, card)
    state["varanny"].update(call="", waiting="callsign")


def hamlib_on(state, card):
    state["modes"]["hamlib"] = "active"
    state["hamlib"].update(version="5.0", radio=dict(RADIO))
    with_radio(state)


def tcibridge_chosen(state, card):
    tci_on(state, card)
    state["tcibridge"].update(installed=True, version="1.0.6-link705.1", chosen=True, present=True,
                              rig="Icom IC-7300", port=CAT)


def extras_on(state, card):
    state["tailscale"].update(switch=True, installed=True, version="1.90.1", tested="1.90.1",
                              latest="1.90.1", latest_age=30, joined=True, state="connected",
                              network="example.ts.net", name="link705", address="100.64.0.5",
                              in_force=True, dns_name="link705.example.ts.net", key_expiry="off")
    state["gps"].update(switch=True, answered=True, lat=41.12345, lon=-81.23456,
                        sources=[{"label": "u-blox", "state": "fix", "kind": "ublox",
                                  "path": "/dev/ttyACM0"}],
                        best={"label": "u-blox", "mode": 3, "sats": 9})
    state["timeserver"].update(switch=True, tracking={"synced": True, "refid": "PPS", "stratum": 1})
    state["update"].update(switch=True, latest="1.4", tag="v1.4-build.7", newer=True, notes="Faster pages.")


def ssh_offered(state, card):
    state["ssh"].update(offered=True, user="pi", on=True)
    state.update(default_login=True, default_login_user="pi")


def hat_sound(state, card):
    card.sound_value = default_sound() + [{
        "card": "DigirigZero", "name": "Digirig Zero (hat)", "usbid": "", "port": "", "hat": True,
        "controls": [{"name": name, "index": 0, "playback": 75, "capture": 13, "playback_switch": None,
                      "capture_switch": None, "monitor": False} for name in ("Radio A", "Radio B")]}]


# name: (what changes the state and the stand-in card, create_app's own words)
STATES = {
    "as-it-is": (None, {}),
    "bridge-on": (bridge_on, {}),
    "tci-on": (tci_on, {}),
    "tci-failed": (tci_failed, {}),
    "varanny-on": (varanny_on, {}),
    "varanny-waiting": (varanny_waiting, {}),
    "hamlib-on": (hamlib_on, {}),
    "tcibridge-chosen": (tcibridge_chosen, {}),
    "extras-on": (extras_on, {}),
    "ssh-offered": (ssh_offered, {}),
    "hat-sound": (hat_sound, {}),
    "emulator-ready": (None, {"emulator_ready": True}),
}


def fingerprint(response):
    h = hashlib.sha256()
    h.update(b"%d\n" % response.status_code)
    for name in HEADERS:
        h.update(("%s: %s\n" % (name, response.headers.get(name))).encode())
    h.update(response.get_data())
    return h.hexdigest()


def pages_of(app):
    """(what is asked, the answer) for every GET address of the card and one
    refused form of each kind. An address that takes only a form is asked
    too: it leads to its page."""
    paths = {r.rule for r in app.url_map.iter_rules() if r.endpoint != "static" and not r.arguments}
    for path in sorted(paths | {"/shown/none"}):
        yield "GET " + path, Client(app).get(path)
    form = {"mode": "standby"}
    yield "GET / foreign-host", Client(app).get("/", headers={"Host": FOREIGN})
    yield ("POST /mode foreign-host",
           Client(app).post("/mode", data=form, headers={"Host": FOREIGN, "Origin": "http://" + FOREIGN}))
    yield ("POST /mode foreign-origin",
           Client(app).post("/mode", data=form, headers={"Origin": "http://" + FOREIGN}))
    yield "POST /nowhere 404", Client(app).post("/nowhere", data=form)
    yield "POST / 405", Client(app).post("/", data=form)
    yield "POST /mode 413", Client(app).post("/mode", data={"mode": TOO_LARGE},
                                              content_type="multipart/form-data")


def lines(**kw):
    """The lines, sorted. kw: more for create_app (an edition)."""
    found = []
    with tempfile.TemporaryDirectory() as folder, \
            mock.patch("secrets.token_urlsafe", return_value="token"), \
            mock.patch.object(web, "now", return_value=1000.0):
        version, models = Path(folder, "version"), Path(folder, "models")
        version.write_text("1.5\n")
        models.write_text("2060\tLab599 TX-500MP\n3073\tIcom IC-7300\n")

        def make(card, **more):
            return web.create_app(card, version_file=str(version), models_file=str(models), **more, **kw)

        for name, (change, more) in STATES.items():
            card = FakeCard(state_value=default_state())
            if change:
                change(card.state_value, card)
            for what, response in pages_of(make(card, **more)):
                found.append("%s  %s %s" % (fingerprint(response), name, what))
        unread = make(FakeCard(state_value=CardError("card-state did not print JSON")))
        for method in ("GET", "POST"):
            r = getattr(Client(unread), method.lower())("/mode" if method == "POST" else "/")
            found.append("%s  state-unreadable %s %s" % (fingerprint(r), method, "/mode" if method == "POST" else "/"))
    return sorted(found)


if __name__ == "__main__":
    sys.stdout.write("".join(line + "\n" for line in lines()))
