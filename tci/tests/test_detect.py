"""The radio detector: candidates, asking a port, the pick, the CLI.

Everything runs on a fake tree under tmp_path (dev, proc, sys) and a fake
port opener; no real port is opened.
"""
import errno
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

from link705tci import detect

REPO = Path(__file__).resolve().parents[2]
RADIOS = REPO / "deploy" / "radios"
TCI = REPO / "tci"
QMX_NAME = "usb-QRP_Labs_QMX_Transceiver-if00"


class FakePort:
    def __init__(self, log, port, baud, replies):
        self.log, self.port, self.baud = log, port, baud
        self.replies = replies          # bytes the port sends after each write
        self.queue = b""

    def write(self, data):
        self.log["writes"].append((self.port, self.baud, bytes(data)))
        self.queue += self.replies

    def read(self, n):
        out, self.queue = self.queue[:n], self.queue[n:]
        return out

    def close(self):
        self.log["closed"] += 1


class FakeOpener:
    """answers: {(port, baud): bytes sent after a write}. Missing: silence."""

    def __init__(self, answers=None, errors=None, preload=None):
        self.answers = answers or {}
        self.errors = errors or {}
        self.preload = preload or {}
        self.log = {"opens": [], "writes": [], "closed": 0}

    def __call__(self, port, baud, **kw):
        self.log["opens"].append((port, baud))
        if port in self.errors:
            raise self.errors[port]
        p = FakePort(self.log, port, baud, self.answers.get((port, baud), b""))
        p.queue = self.preload.get(port, b"")
        return p

    @property
    def writes(self):
        return [w[2] for w in self.log["writes"]]


def link(path, target):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.symlink_to(target)


@pytest.fixture
def tree(tmp_path):
    root = tmp_path
    by_id = root / "dev/serial/by-id"
    by_id.mkdir(parents=True)
    (root / "dev/ttyACM0").touch()
    link(by_id / QMX_NAME, "../../ttyACM0")
    (root / "dev/ttySC0").touch()
    (root / "dev/ttySC1").touch()
    (root / "proc/asound/DigirigZero").mkdir(parents=True)
    hub = root / "sys/devices/usb1/1-1"
    (hub / "1-1:1.0").mkdir(parents=True)
    (hub / "1-1:1.3").mkdir(parents=True)
    link(root / "sys/class/tty/ttyACM0/device", hub / "1-1:1.0")
    link(root / "sys/class/sound/card1/device", hub / "1-1:1.3")
    (root / "sys/class/sound/card1/id").write_text("Transceiver\n")
    return root


@pytest.fixture
def profiles():
    return detect.load_profiles(str(RADIOS))


def prof(profiles, pid):
    return next(p for p in profiles if p.id == pid)


def serial_dir(tree):
    return str(tree / "dev/serial/by-id")


def found(port, place="usb", profile="", how="no answer", **kw):
    d = dict(port=port, place=place, label=port, profile=profile, how=how,
             detail="", baud=0, sound="", channel="")
    d.update(kw)
    return detect.Found(**d)


# --- profiles and candidates -------------------------------------------------

def test_load_profiles_reads_usb_name_id_replies_and_hat(profiles):
    assert [p.id for p in profiles] == ["qmx", "tx500mp"]
    tx, qmx = prof(profiles, "tx500mp"), prof(profiles, "qmx")
    assert tx.id_replies == ["ID019;", "ID505;"]
    assert tx.hat is True and tx.id_command == "ID;" and tx.bauds == [9600]
    assert qmx.usb_name == "QRP_Labs_QMX"
    assert qmx.hat is False and qmx.id_replies == [] and qmx.hamlib_model == "2057"
    assert qmx.default_baud == 115200 and qmx.tci_driver == "hamlib"


def test_load_profiles_skips_models_without_a_tci_driver(tmp_path):
    (tmp_path / "ic705.model").write_text("NAME=IC-705\nBAUDS=19200\n")
    (tmp_path / "x.model").write_text("NAME=X\nTCI_DRIVER=lab599\nBAUDS=9600\n")
    assert [p.id for p in detect.load_profiles(str(tmp_path))] == ["x"]


def test_candidates_order_usb_sorted_then_radio_a_then_b(tree):
    link(tree / "dev/serial/by-id/usb-Aardvark-if00", "../../ttyACM0")
    cands, notes = detect.candidates(str(tree), serial_dir(tree))
    assert [(c.place, os.path.basename(c.port)) for c in cands] == [
        ("usb", "usb-Aardvark-if00"), ("usb", QMX_NAME),
        ("radio A", "ttySC0"), ("radio B", "ttySC1")]
    assert notes == []


def test_hat_ports_are_labelled_radio_a_and_radio_b_with_capitals(tree):
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    assert [c.label for c in cands if c.place != "usb"] == [
        "Digirig Zero · Radio A", "Digirig Zero · Radio B"]


def test_hat_without_its_sound_card_is_not_a_candidate(tree):
    (tree / "proc/asound/DigirigZero").rmdir()
    cands, notes = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb"]
    assert any("Digirig Zero sound card missing" in n for n in notes)


def test_no_hat_ports_no_note(tree):
    (tree / "dev/ttySC0").unlink()
    (tree / "dev/ttySC1").unlink()
    (tree / "proc/asound/DigirigZero").rmdir()
    cands, notes = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb"] and notes == []


# --- the sound card ------------------------------------------------------------

def test_pair_sound_same_usb_device(tree):
    assert detect.pair_sound("ttyACM0", str(tree)) == "Transceiver"


def test_pair_sound_falls_back_to_the_hub(tree):
    hub = tree / "sys/devices/usb2"
    (hub / "1-2/1-2:1.0").mkdir(parents=True)
    (hub / "1-3/1-3:1.0").mkdir(parents=True)
    link(tree / "sys/class/tty/ttyACM1/device", hub / "1-2/1-2:1.0")
    link(tree / "sys/class/sound/card2/device", hub / "1-3/1-3:1.0")
    (tree / "sys/class/sound/card2/id").write_text("Device\n")
    assert detect.pair_sound("ttyACM1", str(tree)) == "Device"


def test_pair_sound_for_a_usb_serial_tty_pairs_by_hub(tree):
    # ttyUSB0 sits one level deeper than ttyACM0: .../1-1.1/1-1.1:1.0/ttyUSB0
    hub = tree / "sys/devices/usb3/3-1"
    (hub / "3-1.1/3-1.1:1.0/ttyUSB0").mkdir(parents=True)
    (hub / "3-1.2/3-1.2:1.0").mkdir(parents=True)
    link(tree / "sys/class/tty/ttyUSB0/device", hub / "3-1.1/3-1.1:1.0")
    link(tree / "sys/class/sound/card3/device", hub / "3-1.2/3-1.2:1.0")
    (tree / "sys/class/sound/card3/id").write_text("Device\n")
    assert detect.pair_sound("ttyUSB0", str(tree)) == "Device"


def test_pair_sound_for_a_usb_serial_tty_on_the_same_device(tree):
    dev = tree / "sys/devices/usb4/4-1"
    (dev / "4-1:1.0/ttyUSB1").mkdir(parents=True)
    (dev / "4-1:1.1").mkdir(parents=True)
    link(tree / "sys/class/tty/ttyUSB1/device", dev / "4-1:1.0")
    link(tree / "sys/class/sound/card4/device", dev / "4-1:1.1")
    (tree / "sys/class/sound/card4/id").write_text("Same\n")
    assert detect.pair_sound("ttyUSB1", str(tree)) == "Same"


def test_pair_sound_none_when_there_is_no_card(tree):
    link(tree / "sys/class/tty/ttyACM2/device", tree / "sys/devices/other/9-9/9-9:1.0")
    (tree / "sys/devices/other/9-9/9-9:1.0").mkdir(parents=True, exist_ok=True)
    assert detect.pair_sound("ttyACM2", str(tree)) == ""
    assert detect.pair_sound("ttyNOPE", str(tree)) == ""


# --- the QMX is known by name --------------------------------------------------

def test_qmx_is_known_by_its_usb_name_without_an_open(tree, profiles):
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands[:1], may_open=True, root=str(tree), opener=op)
    f = out[0]
    assert (f.profile, f.how, f.sound, f.channel, f.baud) == \
        ("qmx", "usb-name", "Transceiver", "mono", 115200)
    assert op.log["opens"] == [] and op.writes == []


def test_a_radio_with_no_sound_card_is_not_served(tree, profiles):
    (tree / "sys/class/sound/card1/id").unlink()
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    f = detect.detect(profiles, cands[:1], True, str(tree), FakeOpener())[0]
    assert f.how == "no sound card" and f.profile == "qmx"
    assert detect.pick([f], "") is None


# --- asking a port -------------------------------------------------------------

def test_ask_writes_only_the_id_command(profiles):
    op = FakeOpener(answers={("/p", 9600): b"ID019;"})
    assert detect.ask("/p", profiles, op, wait=0.05) == ("tx500mp", "answered", "ID019; at 9600", 9600)
    assert op.writes == [b"ID;"]


def test_ask_writes_one_id_command_per_baud(profiles):
    tx = prof(profiles, "tx500mp")
    two = detect.Profile(**{**tx.__dict__, "bauds": [9600, 19200]})
    op = FakeOpener()
    assert detect.ask("/p", [two], op, wait=0.02)[1] == "no answer"
    assert op.writes == [b"ID;", b"ID;"]
    assert [o[1] for o in op.log["opens"]] == [9600, 19200]
    assert op.log["closed"] == 2


def test_ask_accepts_either_tx500mp_reply(profiles):
    for reply in (b"ID019;", b"ID505;"):
        op = FakeOpener(answers={("/p", 9600): reply})
        r = detect.ask("/p", profiles, op, wait=0.05)
        assert r[:2] == ("tx500mp", "answered")


def test_ask_marks_nmea_as_gps_and_writes_nothing_more(profiles):
    nmea = b"$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47\r\n"
    op = FakeOpener(answers={("/p", 9600): nmea})
    assert detect.ask("/p", profiles, op, wait=0.05)[1] == "gps"
    assert op.writes == [b"ID;"]            # one question, then nothing more
    op2 = FakeOpener(preload={"/p": nmea})  # already streaming when opened
    assert detect.ask("/p", profiles, op2, wait=0.05)[1] == "gps"
    assert op2.writes == []


def test_ask_does_not_take_an_echo_for_an_answer(profiles):
    op = FakeOpener(answers={("/p", 9600): b"ID;"})
    assert detect.ask("/p", profiles, op, wait=0.05)[:2] == ("", "no answer")
    op = FakeOpener(answers={("/p", 9600): b"ID;ID019;"})
    assert detect.ask("/p", profiles, op, wait=0.05)[:2] == ("tx500mp", "answered")


def test_ask_stops_reading_at_256_bytes(profiles):
    class Flood(FakePort):
        def read(self, n):
            self.log["read"] = self.log.get("read", 0) + n
            return b"x" * n
    log = {"opens": [], "writes": [], "closed": 0}
    op = lambda port, baud, **kw: Flood(log, port, baud, b"")
    assert detect.ask("/p", profiles, op, wait=5)[1] == "no answer"
    assert log["read"] <= 256 + 1024 + 256       # drain bounded, then 256 bytes


def test_ask_names_a_radio_no_profile_knows(profiles):
    op = FakeOpener(answers={("/p", 9600): b"ID999;"})
    assert detect.ask("/p", profiles, op, wait=0.05)[:2] == ("", "unknown radio")


# --- detect --------------------------------------------------------------------

def test_detect_goes_on_after_a_port_that_cannot_be_opened(tree, profiles):
    link(tree / "dev/serial/by-id/usb-A_busy-if00", "../../ttyACM0")
    link(tree / "dev/serial/by-id/usb-B_noperm-if00", "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    busy = serial_dir(tree) + "/usb-A_busy-if00"
    noperm = serial_dir(tree) + "/usb-B_noperm-if00"
    sc0 = str(tree / "dev/ttySC0")
    op = FakeOpener(errors={busy: OSError(errno.EBUSY, "Device or resource busy"),
                            noperm: OSError(errno.EACCES, "Permission denied")},
                    answers={(sc0, 9600): b"ID019;"})
    out = detect.detect(profiles, cands, True, str(tree), op)
    hows = {os.path.basename(f.port): f.how for f in out}
    assert hows["usb-A_busy-if00"] == "busy"
    assert hows["usb-B_noperm-if00"] == "could not open"
    assert hows[QMX_NAME] == "usb-name"
    assert hows["ttySC0"] == "answered" and hows["ttySC1"] == "no answer"
    assert detect.pick(out, "").port == serial_dir(tree) + "/" + QMX_NAME


def test_detect_without_may_open_opens_nothing(tree, profiles):
    link(tree / "dev/serial/by-id/usb-Other-if00", "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener(answers={(str(tree / "dev/ttySC0"), 9600): b"ID019;"})
    out = detect.detect(profiles, cands, False, str(tree), op)
    assert op.log["opens"] == [] and op.writes == []
    assert len(out) == len(cands)
    assert not any(f.how == "answered" for f in out)


def test_a_skipped_gps_port_is_never_opened(tree, profiles):
    link(tree / "dev/serial/by-id/usb-Gps-if00", "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    gps = serial_dir(tree) + "/usb-Gps-if00"
    op = FakeOpener()
    out = detect.detect(profiles, cands, True, str(tree), op, skip=frozenset({gps}))
    assert next(f for f in out if f.port == gps).how == "gps"
    assert gps not in [o[0] for o in op.log["opens"]]


UBLOX_NAME = "usb-u-blox_AG_-_www.u-blox.com_u-blox_7_-_GPS_GNSS_Receiver-if00"


def ublox(tree):
    """A u-blox on ttyACM1: its USB device carries the maker's id 1546."""
    dev = tree / "sys/devices/usb1/1-2"
    (dev / "1-2:1.0").mkdir(parents=True)
    (dev / "idVendor").write_text("1546\n")
    (tree / "dev/ttyACM1").touch()
    link(tree / "sys/class/tty/ttyACM1/device", dev / "1-2:1.0")
    link(tree / "dev/serial/by-id" / UBLOX_NAME, "../../ttyACM1")
    return serial_dir(tree) + "/" + UBLOX_NAME


def test_a_ublox_is_known_by_its_usb_maker_and_never_opened(tree, profiles):
    port = ublox(tree)
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, True, str(tree), op)
    f = next(f for f in out if f.port == port)
    assert (f.how, f.detail, f.profile) == ("gps", "a u-blox, known by its USB maker", "")
    assert port not in [o[0] for o in op.log["opens"]]


def test_the_qmx_second_port_is_a_gps_not_a_second_qmx(tree, profiles):
    second = QMX_NAME.replace("-if00", "-if02")
    link(tree / "dev/serial/by-id" / second, "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, True, str(tree), op)
    f = next(f for f in out if f.port.endswith(second))
    assert (f.how, f.detail, f.profile) == ("gps", "the QMX+'s second port", "")
    assert f.port not in [o[0] for o in op.log["opens"]]
    assert detect.pick(out, "").port == serial_dir(tree) + "/" + QMX_NAME


def test_keep_never_picks_up_the_qmx_second_port(tree, profiles):
    (tree / "dev/serial/by-id" / QMX_NAME).unlink()
    link(tree / "dev/serial/by-id" / QMX_NAME.replace("-if00", "-if02"), "../../ttyACM0")
    assert detect.keep({}, profiles, str(tree), serial_dir(tree)) is None


def test_hat_radio_a_is_left_and_b_is_right(tree, profiles):
    sc0, sc1 = str(tree / "dev/ttySC0"), str(tree / "dev/ttySC1")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener(answers={(sc0, 9600): b"ID019;", (sc1, 9600): b"ID505;"})
    out = {f.place: f for f in detect.detect(profiles, cands, True, str(tree), op)}
    a, b = out["radio A"], out["radio B"]
    assert (a.profile, a.channel, a.sound, a.how) == ("tx500mp", "left", "DigirigZero", "answered")
    assert (b.profile, b.channel, b.sound) == ("tx500mp", "right", "DigirigZero")
    assert a.baud == 9600 and a.detail == "ID019; at 9600"


def test_hat_ports_are_asked_only_for_hat_profiles(tree, profiles):
    qmx = prof(profiles, "qmx")
    asking = detect.Profile(**{**qmx.__dict__, "id": "ask", "id_command": "XX;",
                               "id_replies": ["XX1;"], "bauds": [9600], "usb_name": ""})
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    detect.detect([asking], [c for c in cands if c.place != "usb"], True, str(tree), op)
    assert op.log["opens"] == [] and op.writes == []


def test_a_port_name_with_unsafe_characters_is_listed_not_used(tree, profiles):
    for bad in ("usb-A B-if00", "usb-A'B-if00"):
        link(tree / "dev/serial/by-id" / bad, "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, True, str(tree), op)
    bad = [f for f in out if " " in f.port or "'" in f.port]
    assert len(bad) == 2 and all(f.how == "name not usable" for f in bad)
    assert not any(" " in o[0] or "'" in o[0] for o in op.log["opens"])
    assert detect.pick(bad, "") is None


def test_detect_goes_on_after_a_port_that_fails_while_being_read(tree, profiles):
    link(tree / "dev/serial/by-id/usb-A_flaky-if00", "../../ttyACM0")
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    flaky = serial_dir(tree) + "/usb-A_flaky-if00"
    sc0 = str(tree / "dev/ttySC0")

    class Bad(FakePort):
        def read(self, n):
            raise OSError(errno.EIO, "Input/output error")
    base = FakeOpener(answers={(sc0, 9600): b"ID019;"})

    def op(port, baud, **kw):
        if port == flaky:
            return Bad(base.log, port, baud, b"")
        return base(port, baud, **kw)
    out = detect.detect(profiles, cands, True, str(tree), op)
    f = next(x for x in out if x.port == flaky)
    assert f.how == "could not open" and "Input/output error" in f.detail
    assert next(x for x in out if x.port == sc0).how == "answered"
    assert base.log["closed"] >= 1


# --- pick, env -------------------------------------------------------------------

def test_pick_automatic_prefers_usb_then_a_then_b():
    usb = found("/dev/serial/by-id/u", profile="qmx", how="usb-name")
    a = found("/dev/ttySC0", "radio A", "tx500mp", "answered")
    b = found("/dev/ttySC1", "radio B", "tx500mp", "answered")
    assert detect.pick([a, b, usb], "") is a   # list order is the precedence
    assert detect.pick([usb, a, b], "") is usb
    assert detect.pick([found("/x"), a, b], "") is a
    assert detect.pick([found("/x")], "") is None


def test_pick_pinned_needs_confirmation():
    a = found("/dev/ttySC0", "radio A", "", "no answer")
    b = found("/dev/ttySC1", "radio B", "tx500mp", "answered")
    assert detect.pick([a, b], "tx500mp@/dev/ttySC0") is None
    assert detect.pick([a, b], "tx500mp@/dev/ttySC1") is b
    assert detect.pick([a, b], "qmx@/dev/ttySC1") is None


def test_env_for_writes_every_key(tree, profiles):
    cands, _ = detect.candidates(str(tree), serial_dir(tree))
    f = detect.detect(profiles, cands[:1], True, str(tree), FakeOpener())[0]
    env = detect.env_for(f, prof(profiles, "qmx"), "")
    assert env == {
        "TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "CAT_DEVICE": f.port,
        "CAT_BAUD": "115200", "HAMLIB_MODEL": "2057", "HAMLIB_DIGU": "PKTLSB",
        "HAMLIB_DIGL": "none", "TCI_AUDIO_DEVICE": "plughw:CARD=Transceiver,DEV=0",
        "TCI_AUDIO_CHANNEL": "mono", "TCI_DEVICE_NAME": "QRP Labs QMX+",
        "TCI_PIN": "", "TCI_FOUND_HOW": "usb-name"}


def test_env_for_uses_the_baud_that_answered(profiles):
    f = found("/dev/ttySC0", "radio A", "tx500mp", "answered", baud=9600,
              sound="DigirigZero", channel="left")
    env = detect.env_for(f, prof(profiles, "tx500mp"), "tx500mp@/dev/ttySC0")
    assert env["CAT_BAUD"] == "9600" and env["TCI_AUDIO_CHANNEL"] == "left"
    assert env["TCI_PIN"] == "tx500mp@/dev/ttySC0" and env["CAT_DRIVER"] == "lab599"


# --- keep ------------------------------------------------------------------------

def saved_env(tree, profiles, port=None, pin="", radio="tx500mp"):
    return {"TCI_RADIO": radio, "CAT_DRIVER": "lab599",
            "CAT_DEVICE": port or str(tree / "dev/ttySC0"), "CAT_BAUD": "9600",
            "TCI_PIN": pin, "TCI_FOUND_HOW": "answered"}


def test_keep_serves_saved_when_its_port_is_there(tree, profiles):
    saved = saved_env(tree, profiles)
    out = detect.keep(saved, profiles, str(tree), serial_dir(tree))
    assert out["TCI_FOUND_HOW"] == "kept" and out["CAT_DEVICE"] == saved["CAT_DEVICE"]
    assert saved["TCI_FOUND_HOW"] == "answered"     # the input is not changed


def test_keep_picks_up_a_named_usb_radio_but_never_a_hat_radio(tree, profiles):
    gone = saved_env(tree, profiles, port=str(tree / "dev/gone"))
    out = detect.keep(gone, profiles, str(tree), serial_dir(tree))
    assert out["TCI_RADIO"] == "qmx" and out["TCI_FOUND_HOW"] == "usb-name"
    assert out["TCI_AUDIO_DEVICE"] == "plughw:CARD=Transceiver,DEV=0"
    assert detect.keep({}, profiles, str(tree), serial_dir(tree))["TCI_RADIO"] == "qmx"
    # no USB radio: the hat radios are not picked up
    (tree / "dev/serial/by-id" / QMX_NAME).unlink()
    assert detect.keep(gone, profiles, str(tree), serial_dir(tree)) is None


def test_keep_with_a_pin_picks_up_only_the_pin(tree, profiles):
    other = saved_env(tree, profiles, port=str(tree / "dev/gone"),
                      pin="tx500mp@/dev/ttySC0")
    assert detect.keep(other, profiles, str(tree), serial_dir(tree)) is None
    mine = serial_dir(tree) + "/" + QMX_NAME
    pinned = saved_env(tree, profiles, port=str(tree / "dev/gone"), radio="qmx",
                       pin="qmx@" + mine)
    assert detect.keep(pinned, profiles, str(tree), serial_dir(tree))["CAT_DEVICE"] == mine
    elsewhere = dict(pinned, TCI_PIN="qmx@/dev/serial/by-id/usb-other")
    assert detect.keep(elsewhere, profiles, str(tree), serial_dir(tree)) is None


def test_keep_opens_nothing(tree, profiles, monkeypatch):
    def boom(*a, **k):
        raise AssertionError("opened or asked a port")
    monkeypatch.setattr(detect.serialport, "open_port", boom)
    monkeypatch.setattr(detect, "ask", boom)
    link(tree / "dev/serial/by-id/usb-Unnamed-if00", "../../ttyACM0")   # would be asked
    gone = saved_env(tree, profiles, port=str(tree / "dev/gone"))
    assert detect.keep(gone, profiles, str(tree), serial_dir(tree)) is not None
    assert detect.keep(saved_env(tree, profiles), profiles, str(tree), serial_dir(tree)) is not None


# --- the command line --------------------------------------------------------------

def run_cli(tree, *args):
    env = dict(os.environ, PYTHONPATH=str(TCI))
    return subprocess.run(
        [sys.executable, "-m", "link705tci.detect", *args, "--radios", str(RADIOS),
         "--root", str(tree), "--serial-dir", serial_dir(tree)],
        capture_output=True, text=True, env=env)


def test_cli_ask_writes_found_json_and_exits_3_with_none(tree, tmp_path):
    # the QMX needs no open, so the CLI never touches a real port here
    out = tmp_path / "found.json"
    r = run_cli(tree, "ask", "--pin", "", "--found", str(out), "--skip", "/dev/none")
    # ttySC0/1 are plain files in the fake tree: opening them fails, the QMX is picked
    assert r.returncode == 0, r.stderr
    assert "TCI_RADIO=qmx" in r.stdout and "TCI_FOUND_HOW=usb-name" in r.stdout
    data = json.loads(out.read_text())
    assert isinstance(data["at"], int) and data["notes"] == []
    assert data["found"][0]["profile"] == "qmx" and data["found"][0]["how"] == "usb-name"
    assert {"port", "place", "label", "profile", "how", "detail", "baud", "sound",
            "channel"} <= set(data["found"][0])
    # no radio at all: exit 3, the list is still written
    (tree / "dev/serial/by-id" / QMX_NAME).unlink()
    r = run_cli(tree, "ask", "--pin", "", "--found", str(out))
    assert r.returncode == 3 and r.stdout == ""
    assert json.loads(out.read_text())["found"][0]["how"] != "usb-name"


def test_cli_choose_and_keep(tree, tmp_path):
    out = tmp_path / "found.json"
    assert run_cli(tree, "ask", "--pin", "", "--found", str(out)).returncode == 0
    r = run_cli(tree, "choose", "--found", str(out), "--pin", "auto")
    assert r.returncode == 0 and "TCI_RADIO=qmx" in r.stdout
    r = run_cli(tree, "choose", "--found", str(out), "--pin", "tx500mp@/dev/ttySC0")
    assert r.returncode == 3
    envfile = tmp_path / "tci.env"
    envfile.write_text("# c\nTCI_RADIO=tx500mp\nCAT_DEVICE=%s\nCAT_BAUD=9600\n"
                       % (tree / "dev/ttySC0"))
    r = run_cli(tree, "keep", "--saved", str(envfile))
    assert r.returncode == 0 and "TCI_FOUND_HOW=kept" in r.stdout
    r = run_cli(tree, "keep", "--saved", str(tmp_path / "missing.env"))
    assert r.returncode in (0, 3)


def test_cli_error_exits_1(tree):
    env = dict(os.environ, PYTHONPATH=str(TCI))
    r = subprocess.run([sys.executable, "-m", "link705tci.detect", "ask", "--radios",
                        "/nonexistent", "--found", "/tmp/x"], capture_output=True,
                       text=True, env=env)
    assert r.returncode == 1 and r.stderr


def test_a_trailing_newline_passes_neither_guard():
    assert not detect.PORT_OK.fullmatch("/dev/ttyUSB0\n") and detect.PORT_OK.fullmatch("/dev/ttyUSB0")
    assert not detect.ENV_OK.fullmatch("qmx\n") and detect.ENV_OK.fullmatch("qmx 1")
    assert not detect._port_ok("/dev/ttyUSB0\n") and detect._port_ok("/dev/ttyUSB0")


def test_env_for_refuses_a_value_with_a_trailing_newline(profiles):
    f = found("/dev/ttySC0\n", "radio A", "tx500mp", "answered", baud=9600)
    with pytest.raises(ValueError):
        detect.env_for(f, prof(profiles, "tx500mp"), "")
