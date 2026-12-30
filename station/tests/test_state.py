"""The state the pages read, beside the one a card reports.

The card's is card-state.py's own, run in the stand-in root of
web/tests/test_card_state.py. The station's radio-config looks in that root too.
"""
import importlib.util
import json
import os
import shlex
import signal
import sys
import time

import pytest
from conftest import ROOT

from link705station import paths as P
from link705station import state, system
from link705station.runner import Status

_spec = importlib.util.spec_from_file_location("cards_state", ROOT / "web/tests/test_card_state.py")
cards_state = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cards_state)

PORT = "/dev/serial/by-id/usb-Pretend_Radio_1234-if00"
RADIO = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": PORT,
         "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "Codec"}
SERVING = (f"CAT_DRIVER=lab599\nCAT_DEVICE={PORT}\nCAT_BAUD=9600\n"
           "TCI_DEVICE_NAME=Lab599 TX-500MP\n")
OFF = Status("", "inactive", "")


@pytest.fixture
def card(tmp_path):
    (tmp_path / "card").mkdir()
    card = cards_state.Card(tmp_path / "card")
    sounds = card.root / "proc/asound"
    (sounds / "card1").mkdir(parents=True)
    (sounds / "Codec").symlink_to("card1")
    cards_state.write(card.root / PORT[1:], "")
    # No time server answers on this card, whatever chrony the computer that
    # runs the tests has: a computer's station has none either.
    card.fake("chronyc", "exit 1\n")
    return card


@pytest.fixture
def paths(home, tmp_path, card, monkeypatch):
    """Of the deb; nothing of this computer is asked."""
    program = home / "lib" / "radio-config"
    program.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} -I '
                       f'{shlex.quote(str(ROOT / "deploy/helpers/radio-config.py"))} "$@" '
                       f'--root {shlex.quote(str(card.root))}\n')
    program.chmod(0o755)
    monkeypatch.setenv("HOME", str(tmp_path / "me"))
    monkeypatch.setattr(state, "LIMIT", 60)
    monkeypatch.setattr(system, "MAC", False)
    monkeypatch.setattr(system, "host_name", lambda: "Shack")
    monkeypatch.setattr(system, "addresses", lambda: ["100.100.1.3", "192.168.1.30", "2001:db8::30"])
    announcer(monkeypatch, False)
    return P.open_paths(home, tmp_path / "settings", tmp_path / "run")


def announcer(monkeypatch, there, daemon=True):
    monkeypatch.setattr(state, "AVAHI_SOCKET", __file__ if daemon else "/nowhere/socket", raising=False)
    monkeypatch.setattr(state.shutil, "which", lambda name, **kw: "/usr/bin/" + name if there else None)


def put(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


def same_shape(ours, cards, at="state"):
    """The same keys and types on every level; null goes with any type."""
    if ours is None or cards is None:
        return
    assert type(ours) is type(cards), at
    if isinstance(ours, dict):
        assert set(ours) == set(cards), at
        for key in ours:
            same_shape(ours[key], cards[key], f"{at}.{key}")
    if isinstance(ours, list) and ours and cards:
        same_shape(ours[0], cards[0], f"{at}[0]")


@pytest.mark.parametrize("now", ["standby", "tci", "varanny"])
def test_state_has_the_cards_keys_and_types(paths, card, now):
    cards_state.write(card.root / "etc/link705/radio.json", json.dumps(RADIO))
    put(paths.settings / "radio.json", json.dumps(RADIO))
    status = OFF
    if now == "tci":
        card.state("active.link705-tci", "active")
        cards_state.write(card.root / "run/link705-tci/serving", SERVING)
        put(paths.run / "tci/serving", SERVING)
        status = Status("tci", "active", "")
    if now == "varanny":
        card.state("active.link705-varanny", "active")
        cards_state.write(card.root / "run/link705-varanny/serving", SERVING)
        cards_state.write(card.root / "run/link705-varanny/waiting", "callsign\n")
        put(paths.run / "varanny/serving", SERVING)
        put(paths.run / "varanny/waiting", "callsign\n")
        status = Status("varanny", "active", "")
    ours, cards = state.read(paths, status), card.run()
    cards_state.check_shape(ours)
    same_shape(ours, cards)
    json.dumps(ours)
    # What both know is the same. A card names a port as TCIBridge's page
    # does there, by the folder TCIBridge lists; a computer by its own path.
    listed = cards["radio_tab"]["ports"]
    assert [p["label"] for p in listed] == ["/run/link705-tci/ports/" + PORT.rpartition("/")[2]]
    assert [p["label"] for p in ours["radio_tab"]["ports"]] == [PORT]
    listed[0]["label"] = PORT
    for key in ("modes", "radio_tab", "rig_status"):
        assert ours[key] == cards[key]
    assert ours["rig_status"]["service"] == ("" if now == "standby" else now)
    assert ours["varanny"]["waiting"] == cards["varanny"]["waiting"]
    # Without a serving file the station looks for the saved port on this
    # computer, not in the stand-in root: only what is served is compared.
    if now == "tci":
        assert ours["tci"] == cards["tci"] and ours["tci"]["chosen"]
    if now == "varanny":
        assert ours["varanny"]["radio"] == cards["varanny"]["radio"]
        assert ours["varanny"]["radio"]["chosen"]


@pytest.mark.parametrize("service", ["tci", "varanny"])
def test_rig_status_is_the_word_of_the_program_that_holds_the_radio(paths, service):
    on = Status(service, "active", "")
    assert state.rig_status(paths, on) == state.NO_RIG_STATUS
    put(paths.run / service / "serving", SERVING)
    served = {"text": "", "word": "", "name": "Lab599 TX-500MP", "service": service}
    assert state.rig_status(paths, on) == served
    for word in ("connected", "disconnected"):
        put(paths.run / service / "rig-status", word + "\n")
        assert state.rig_status(paths, on) == dict(served, word=word)
        assert state.read(paths, on)["rig_status"] == dict(served, word=word)
    # Anything but the two words is no word: another word, a long file, a link.
    for text in ("ok\n", "connected " * 20):
        put(paths.run / service / "rig-status", text)
        assert state.rig_status(paths, on) == served
    (paths.run / service / "rig-status").unlink()
    put(paths.run / "elsewhere", "connected\n")
    (paths.run / service / "rig-status").symlink_to(paths.run / "elsewhere")
    assert state.rig_status(paths, on) == served
    # The files of a run that has ended are nothing while the service is off.
    (paths.run / service / "rig-status").unlink()
    put(paths.run / service / "rig-status", "connected\n")
    assert state.rig_status(paths, OFF) == state.NO_RIG_STATUS
    other = "varanny" if service == "tci" else "tci"
    assert state.rig_status(paths, Status(other, "active", "")) == state.NO_RIG_STATUS


def test_what_a_package_does_not_have_is_the_cards_empty_form(paths, card):
    # card-state.py's own forms, for a card where nothing can be read.
    source = (ROOT / "deploy/helpers/card-state.py").read_text()
    (card.root / PORT[1:]).unlink()
    (card.root / "proc/asound/Codec").unlink()
    module = cards_state.load_cs()
    # The card's installer refuses one beside the helpers.
    assert not (ROOT / "deploy/helpers/__pycache__").exists()
    ours = state.read(paths, OFF)
    assert ours["tailscale"] == module.NO_TAILSCALE
    assert ours["update"] == module.NO_UPDATE
    assert ours["tcibridge"] == module.NO_TCIBRIDGE
    assert ours["gps"] == module.NO_GPS
    assert ours["ssh"] == module.NO_SSH_LOGIN
    assert ours["tci"] == module.TCI_EMPTY
    assert ours["radio_tab"] == module.NO_RADIO_TAB
    assert ours["varanny"] == dict(module.VARANNY_EMPTY, modem="Shack HF", installed=True)
    # No package has Hamlib Streaming: not installed, and never on.
    assert ours["hamlib"] == module.HAMLIB_EMPTY and ours["hamlib"]["installed"] is False
    assert ours["modes"]["hamlib"] == "inactive" and ours["modes"]["hamlib_error"] == ""
    assert ours["timeserver"] == {"switch": False, "tracking": module.NO_TRACKING}
    assert ours["card"] == "rw" and ours["network"]["on"] == "none"
    assert ours["models"] == ours["ports"] == []
    assert '"qft8": safely(qft8, {"installed": False' in source and not ours["qft8"]["installed"]


def test_each_state_is_its_own(paths):
    state.read(paths, OFF)["gps"]["sources"].append("changed")
    assert state.read(paths, OFF)["gps"]["sources"] == []


def test_a_failed_service_with_its_words(paths):
    modes = state.read(paths, Status("varanny", "failed", "the reason\nand more"))["modes"]
    assert modes["varanny"] == "failed" and modes["varanny_error"] == "the reason\nand more"
    assert modes["tci"] == "inactive" and modes["tci_error"] == ""


def test_the_radio_served(paths, tmp_path):
    there = tmp_path / "port"
    there.write_text("")
    put(paths.settings / "radio.json", json.dumps(dict(RADIO, serial_port=str(there))))
    # The --root of radio-config stands before a port's path only to look.
    want = {"name": "Lab599 TX-500MP", "cat_device": str(there), "cat_baud": 9600,
            "chosen": True, "place": "usb"}
    assert state.read(paths, OFF)["tci"] == want        # saved, and its port is there
    there.unlink()
    assert not state.read(paths, OFF)["tci"]["chosen"]
    put(paths.run / "tci/serving", SERVING)
    assert state.read(paths, OFF)["tci"] == dict(want, cat_device=PORT)
    # Waiting for a radio, a launcher writes every key without a value.
    there.write_text("")
    put(paths.run / "tci/serving", "CAT_DRIVER=\nCAT_DEVICE=\nCAT_BAUD=\nTCI_DEVICE_NAME=\n")
    assert not state.read(paths, OFF)["tci"]["chosen"]


def test_varanny_waits_only_while_it_is_on(paths):
    put(paths.run / "varanny/waiting", "radio\n")
    assert state.read(paths, OFF)["varanny"]["waiting"] == ""
    on = Status("varanny", "active", "")
    assert state.read(paths, on)["varanny"]["waiting"] == "radio"
    put(paths.run / "varanny/waiting", "something else\n")
    assert state.read(paths, on)["varanny"]["waiting"] == ""


def test_an_owner_who_edits_a_port_sees_it_in_the_state(paths):
    P.merge_settings(paths.settings / "varanny.env", {
        "VARANNY_PORT": "8274", "VARA_PORT": "no port", "VARANNY_RIG_PORT": "", "XARA_UI_PORT": "99999",
        "VARANNY_CALL": "K1ABC-7"})
    varanny = state.read(paths, OFF)["varanny"]
    assert [varanny[k] for k in ("port", "vara_port", "rig_port", "ui_port")] == [8274, 8300, 4532, 8085]
    assert varanny["call"] == "K1ABC-7"
    for no_call in ("N0CALL", "k1abc", "ABC", "K1ABC-16"):
        P.merge_settings(paths.settings / "varanny.env", {"VARANNY_CALL": no_call})
        assert state.read(paths, OFF)["varanny"]["call"] == ""


def test_the_modems_name_is_the_one_varanny_run_gives(paths, monkeypatch):
    assert state.read(paths, OFF)["varanny"]["modem"] == "Shack HF"
    for name in ("my_computer", "x" * 33):
        monkeypatch.setattr(system, "host_name", lambda: name)
        assert state.read(paths, OFF)["varanny"]["modem"] == "link705 HF"


def test_hosts(paths):
    assert state.read(paths, OFF)["hosts"] == ["localhost", "127.0.0.1"]
    put(paths.settings / "station.conf", "PAGES_LISTEN=everyone\n")
    assert state.read(paths, OFF)["hosts"] == ["localhost", "127.0.0.1"]
    put(paths.settings / "station.conf", "PAGES_LISTEN=network\n")
    assert state.read(paths, OFF)["hosts"] == [
        "localhost", "127.0.0.1", "shack", "shack.local", "100.100.1.3", "192.168.1.30", "2001:db8::30"]


def test_the_address_on_the_tabs(paths, monkeypatch):
    def address(paths=paths):
        return state.read(paths, OFF)["network"]["mdns"]
    assert address() == "192.168.1.30"
    announcer(monkeypatch, True)
    assert address() == "shack.local"
    announcer(monkeypatch, True, daemon=False)          # nobody would answer for it
    assert address() == "192.168.1.30"
    announcer(monkeypatch, False)
    for none_private in ([], ["8.8.8.8", "fd00::1"]):
        monkeypatch.setattr(system, "addresses", lambda: none_private)
        assert address() == "localhost"
    assert address(paths._replace(kind="mac")) == "shack.local"


def test_what_cannot_be_read_is_empty(paths):
    (paths.home / "lib" / "radio-config").write_text("#!/bin/sh\necho no json\n")
    for name in ("varanny.env", "tci.env", "station.conf"):
        (paths.settings / name).unlink(missing_ok=True)
        (paths.settings / name).mkdir()
    ours = state.read(paths, OFF)
    assert ours["radio_tab"] == {"saved": {}, "ports": [], "sounds": [], "problem": ""}
    assert ours["varanny"]["port"] == 8273 and ours["varanny"]["installed"]
    assert ours["hosts"] == ["localhost", "127.0.0.1"]


HAT = {"serial_port": "/dev/ttySC0", "audio_device": "DigirigZero"}


@pytest.fixture
def hat(card):
    """A Pi with the Digirig Zero's driver, which no package brings."""
    sounds = card.root / "proc/asound"
    (sounds / "card2").mkdir()
    (sounds / "DigirigZero").symlink_to("card2")
    for port in ("ttySC0", "ttySC1"):
        cards_state.write(card.root / "dev" / port, "")


def test_the_hat_is_not_offered(paths, hat):
    tab = state.read(paths, OFF)["radio_tab"]
    assert [p["value"] for p in tab["ports"]] == [PORT]
    assert [s["value"] for s in tab["sounds"]] == ["Codec"]


def test_a_saved_hat_is_as_a_radio_that_is_not_there(paths, hat, monkeypatch):
    put(paths.settings / "radio.json", json.dumps(dict(RADIO, **HAT)))
    there = os.path.exists
    monkeypatch.setattr(state.os.path, "exists", lambda p: p == HAT["serial_port"] or there(p))
    ours = state.read(paths, OFF)
    assert ours["radio_tab"]["saved"]["serial_port"] == "/dev/ttySC0"
    assert [p["value"] for p in ours["radio_tab"]["ports"]] == [PORT]
    assert [s["value"] for s in ours["radio_tab"]["sounds"]] == ["Codec"]
    assert ours["radio_tab"]["problem"] == ""
    assert not ours["tci"]["chosen"] and not ours["varanny"]["radio"]["chosen"]


def test_a_launcher_that_serves_the_hat_is_shown_as_it_is(paths):
    put(paths.run / "tci/serving", SERVING.replace(PORT, "/dev/ttySC1"))
    assert state.read(paths, OFF)["tci"]["place"] == "radio B"


def test_a_program_is_not_waited_for_after_its_time(paths, tmp_path):
    """Also when what it started has left its group and holds its output."""
    pid = tmp_path / "pid"
    child = f"import os, time; os.setsid(); open({str(pid)!r}, 'w').write(str(os.getpid())); time.sleep(20)"
    parent = f"import subprocess, sys, time; subprocess.Popen([sys.executable, '-c', {child!r}]); time.sleep(20)"
    began = time.monotonic()
    done = state.run(paths, [sys.executable, "-c", parent], 2)
    took = time.monotonic() - began
    os.kill(int(pid.read_text()), signal.SIGKILL)
    assert done.code == 137 and took < 10
