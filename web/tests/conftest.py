"""Shared test pieces for the web program: a stand-in for the card and a client.

FakeCard has the methods of link705web.card.Card and runs nothing. Its state
is a plain dict (state_value), the answers of its helpers are set in results,
and every call is recorded in calls as a tuple: ("set_mode", "bridge").
Its sound devices (what `sound list` prints) are a plain list (sound_value):
the LiNK500MP's sound chip as measured on 2026-12-01, unless a test says
otherwise.
"""
import copy
import json
import sys
from pathlib import Path

import pytest

WEB = Path(__file__).resolve().parents[1]
if str(WEB) not in sys.path:
    sys.path.insert(0, str(WEB))

from link705web.card import Result  # noqa: E402

HOME_UUID = "11111111-2222-3333-4444-555555555555"
CAT = ("/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
       "709d3b5fcc29f111ba05a67efa551895-if00-port0")
GPS = ("/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
       "d2bb464dc629f111bd0bb37efa551895-if00-port0")


def default_state():
    """A card that is set up and idle: qFT8 installed and up to date (looked
    up 30 seconds ago), a radio port saved, both modes off, on its own network."""
    return {
        "card": "ro",
        "hosts": ["tx-500mp.local", "10.42.0.1"],
        "radio": {"model": "tx500mp", "cat_device": CAT, "cat_baud": 9600,
                  "gps_device": GPS, "check": "answered"},
        "models": [{
            "id": "tx500mp", "name": "Lab599 TX-500MP", "default_baud": 9600, "bauds": [9600],
            "qft8_radio_type": "Lab599 TX-500MP",
            "notes": ["In qFT8, choose the radio type Lab599 TX-500MP: it selects DIG on the radio itself.",
                      "Never select a CW mode in qFT8. The radio transmits continuously in CW and CW-R."],
            "tci_driver": "lab599", "emulator": True}, {
            "id": "qmx", "name": "QRP Labs QMX+", "default_baud": 115200, "bauds": [115200],
            "qft8_radio_type": "", "notes": ["For the TCI Server: the QMX+ on a USB port."],
            "tci_driver": "hamlib", "emulator": False}],
        "ports": [
            {"path": CAT, "label": "CP2102N USB to UART Bridge …709d3b5f", "present": True},
            {"path": GPS, "label": "CP2102N USB to UART Bridge …d2bb464d", "present": True},
        ],
        "modes": {"bridge": "inactive", "emulator": "inactive", "tci": "inactive", "varanny": "inactive",
                  "hamlib": "inactive", "bridge_error": "", "emulator_error": "", "tci_error": "",
                  "varanny_error": "", "hamlib_error": ""},
        # No radio saved for TCI and Varanny yet: card-state's empty forms.
        "tci": {"name": "", "cat_device": "", "cat_baud": None, "chosen": False, "place": "usb"},
        "radio_tab": {"saved": {}, "ports": [], "sounds": [], "problem": ""},
        "rig_status": {"text": "", "word": "", "name": "", "service": ""},
        # Varanny installed, no callsign saved, off: card-state's form on a
        # card updated to 1.4 (its radio part is the tci part's empty form).
        "varanny": {"call": "", "modem": "TX-500MP HF", "port": 8273, "vara_port": 8300,
                    "rig_port": 4532, "ui_port": 8085, "installed": True, "waiting": "",
                    "radio": {"name": "", "cat_device": "", "cat_baud": None, "chosen": False,
                              "place": "usb"}},
        # Hamlib Streaming installed and off: card-state's form with the
        # settings as they are installed.
        "hamlib": {"installed": True, "version": "", "port": 4532, "bind": "", "tailscale": "",
                   "max_tx": 180, "radio": {"name": "", "cat_device": "", "cat_baud": None,
                                            "chosen": False, "place": "usb"}},
        # TCIBridge (beta) not installed: card-state's form on a card with
        # this release's pin.
        "tcibridge": {"installed": False, "version": "", "pinned": "1.0.6-link705.1",
                      "chosen": False, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                      "fetch_total": None, "rig": "", "port": "", "present": False},
        "bridge": {"name": "TX-500MP", "name_own": "link705", "name_set": True,
                   "has_password": True, "tx_volume": 70},
        "qft8": {"installed": True, "fetch": "done", "fetch_reason": "", "version": "3.39",
                 "previous": "", "tested": "3.39", "latest": "3.39", "latest_age": 30,
                 "unpacked": True, "fetch_bytes": None, "fetch_total": None, "present": True},
        # An up-to-date card made from the image, with updates switched on.
        "update": {"version": "1.3", "latest": "1.3", "tag": "v1.3-build.1", "has_file": True,
                   "latest_age": 30, "notes": "", "newer": False, "installer_card": False,
                   "fetch": "", "fetch_reason": "", "fetch_bytes": None, "fetch_total": None,
                   "pending": False, "switch": True, "betas": False},
        "network": {"on": "ap", "name": "Link-705", "mode": "ap", "ap_name": "Link-705",
                    "ap_password": "abcdefgh", "ap_default_password": True,
                    "saved": [{"id": HOME_UUID, "ssid": "HomeWiFi", "active": False}],
                    "nearby": ["HomeWiFi"], "mdns": "tx-500mp.local"},
        # A card set up with the installer: its SSH login is its owner's.
        "ssh": {"offered": False, "user": "", "on": False, "generated": False},
        # Tailscale switched off: card-state's empty form.
        "tailscale": {"switch": False, "installed": False, "version": "", "tested": "", "latest": "",
                      "latest_age": None, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                      "fetch_total": None, "joined": False, "state": "off", "auth_url": "",
                      "network": "", "name": "", "address": "", "in_force": False,
                      "bridge_bind": "", "ssh_only": "", "qft8_binds": False, "join_reason": "",
                      "key_expiry": "", "dns_name": "", "web_only": False},
        # GPS and the time server switched off: card-state's empty forms.
        "gps": {"switch": False, "answered": False, "sources": [], "best": None, "grid": "",
                "lat": None, "lon": None, "port": "", "boot_ready": True},
        "timeserver": {"switch": False, "tracking": {"synced": False}},
    }


def default_sound():
    """What `sound list` prints with the LiNK500MP plugged in: its sound chip,
    as amixer showed it on the spare card (2026-12-01). Mic's playback side
    is the monitor (it has a capture side, and Speaker is an output)."""
    return [{"card": "Device", "name": "USB PnP Sound Device", "usbid": "0d8c:013c", "port": "1-1.2",
             "controls": [
                 {"name": "Speaker", "index": 0, "playback": 100, "capture": None,
                  "playback_switch": True, "capture_switch": None, "monitor": False},
                 {"name": "Mic", "index": 0, "playback": 0, "capture": 100,
                  "playback_switch": False, "capture_switch": True, "monitor": True},
                 {"name": "Auto Gain Control", "index": 0, "playback": None, "capture": None,
                  "playback_switch": True, "capture_switch": None, "monitor": False}]}]


class FakeCard:
    def __init__(self, state_value=None, results=None, sound_value=None):
        # state_value may also be an exception, which state() then raises.
        self.state_value = default_state() if state_value is None else state_value
        self.results = {} if results is None else results
        self.sound_value = default_sound() if sound_value is None else sound_value
        self.calls = []

    def _call(self, name, *args):
        self.calls.append((name, *args))
        return self.results.get(name, Result(True, "", ""))

    def state(self, clear_failed=False):
        self.calls.append(("state", clear_failed))
        if isinstance(self.state_value, BaseException):
            raise self.state_value
        return copy.deepcopy(self.state_value)

    def set_mode(self, mode):
        return self._call("set_mode", mode)

    def bridge_password(self, action, password=None):
        if password is None:
            return self._call("bridge_password", action)
        return self._call("bridge_password", action, password)

    def qft8_fetch(self):
        return self._call("qft8_fetch")

    def qft8_check(self):
        return self._call("qft8_check")

    def update_check(self):
        return self._call("update_check")

    def update_start(self):
        return self._call("update_start")

    def update_switch(self, want):
        return self._call("update_switch", want)

    def update_betas(self, want):
        return self._call("update_betas", want)

    def qft8_back(self):
        return self._call("qft8_back")

    def qft8_remove(self):
        return self._call("qft8_remove")

    def factory_reset(self):
        return self._call("factory_reset")

    def power(self, action):
        return self._call("power", action)

    def wifi_save(self, name, password):
        return self._call("wifi_save", name, password)

    def wifi_forget(self, connection_uuid):
        return self._call("wifi_forget", connection_uuid)

    def wifi_scan(self):
        return self._call("wifi_scan")

    def wifi_mode(self, mode):
        return self._call("wifi_mode", mode)

    def ssh_login(self, action):
        return self._call("ssh_login", action)

    def ap_save(self, name, password):
        return self._call("ap_save", name, password)

    def radio_save(self, model, radio_port, baud):
        return self._call("radio_save", model, radio_port, baud)

    def rig_status(self):
        self.calls.append(("rig_status",))
        return copy.deepcopy(self.state_value["rig_status"])

    def radio_set(self, model, port, baud, ptt, audio):
        return self._call("radio_set", model, port, baud, ptt, audio)

    def radio_detect(self):
        return self._call("radio_detect")

    def varanny_save_call(self, call):
        return self._call("varanny_save_call", call)

    def find_ports(self):
        return self._call("find_ports")

    def sound_list(self):
        # A result set by the test wins; otherwise sound_value, printed as JSON.
        self.calls.append(("sound_list",))
        if "sound_list" in self.results:
            return self.results["sound_list"]
        return Result(True, json.dumps(self.sound_value) + "\n", "")

    def sound_set(self, card, lines):
        return self._call("sound_set", card, list(lines))

    def sound_tx_level(self, level):
        return self._call("sound_tx_level", level)

    def bridge_name(self, name):
        return self._call("bridge_name", name)

    def tailscale(self, action):
        return self._call("tailscale", action)

    def tcibridge(self, action):
        return self._call("tcibridge", action)

    def gps(self, action):
        return self._call("gps", action)

    def gps_port(self, path):
        return self._call("gps_port", path)

    def named(self, name):
        """The recorded calls of one method."""
        return [c for c in self.calls if c[0] == name]


class Client:
    """Flask's test client, sending the card's own Host and Origin unless a
    test says otherwise. A header given as None is left out."""

    DEFAULT = {"Host": "tx-500mp.local", "Origin": "http://tx-500mp.local"}

    def __init__(self, app):
        self._client = app.test_client()

    def open(self, method, path, headers=None, **kw):
        h = dict(self.DEFAULT)
        h.update(headers or {})
        h = {k: v for k, v in h.items() if v is not None}
        return self._client.open(path, method=method, headers=h, **kw)

    def get(self, path, **kw):
        return self.open("GET", path, **kw)

    def post(self, path, raw=False, **kw):
        """A form, as a browser sends it: a form's answer leads to its
        one-time address (/shown/...), which is followed, as the browser
        does, with the same Host. raw: the form's own answer, not followed."""
        r = self.open("POST", path, **kw)
        where = r.headers.get("Location", "")
        if raw or r.status_code != 303 or not where.startswith("/shown/"):
            return r
        host = (kw.get("headers") or {}).get("Host")
        return self.get(where, headers={"Host": host} if host else None)


@pytest.fixture
def card():
    return FakeCard()


@pytest.fixture
def make_client(card):
    """make_client(emulator_ready=False): a client for a program on `card`."""
    from link705web.app import create_app

    def make(**kw):
        return Client(create_app(card, **kw))
    return make


@pytest.fixture
def client(make_client):
    return make_client()
