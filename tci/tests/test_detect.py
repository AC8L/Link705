"""The radio detector: candidates, asking a port, the pick, the CLI.

Everything runs on a fake tree under tmp_path (dev, proc, sys) and a fake
port opener; no real port is opened.
"""
import errno
import importlib.util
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
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [(c.place, os.path.basename(c.port)) for c in cands] == [
        ("usb", "usb-Aardvark-if00"), ("usb", QMX_NAME),
        ("radio A", "ttySC0"), ("radio B", "ttySC1")]


def test_hat_ports_are_labelled_radio_a_and_radio_b_with_capitals(tree):
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [c.label for c in cands if c.place != "usb"] == [
        "Digirig Zero · Radio A", "Digirig Zero · Radio B"]


def test_hat_without_its_sound_card_is_not_a_candidate(tree):
    (tree / "proc/asound/DigirigZero").rmdir()
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb"]


def test_no_hat_ports(tree):
    (tree / "dev/ttySC0").unlink()
    (tree / "dev/ttySC1").unlink()
    (tree / "proc/asound/DigirigZero").rmdir()
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb"]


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
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands[:1], root=str(tree), opener=op)
    f = out[0]
    assert (f.profile, f.how, f.sound, f.channel, f.baud) == \
        ("qmx", "usb-name", "Transceiver", "mono", 115200)
    assert op.log["opens"] == [] and op.writes == []


def test_a_radio_with_no_sound_card_is_not_served(tree, profiles):
    (tree / "sys/class/sound/card1/id").unlink()
    cands = detect.candidates(str(tree), serial_dir(tree))
    f = detect.detect(profiles, cands[:1], str(tree), FakeOpener())[0]
    assert f.how == "no sound card" and f.profile == "qmx"
    assert detect.pick([f]) is None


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
    cands = detect.candidates(str(tree), serial_dir(tree))
    busy = serial_dir(tree) + "/usb-A_busy-if00"
    noperm = serial_dir(tree) + "/usb-B_noperm-if00"
    sc0 = str(tree / "dev/ttySC0")
    op = FakeOpener(errors={busy: OSError(errno.EBUSY, "Device or resource busy"),
                            noperm: OSError(errno.EACCES, "Permission denied")},
                    answers={(sc0, 9600): b"ID019;"})
    out = detect.detect(profiles, cands, str(tree), op)
    hows = {os.path.basename(f.port): f.how for f in out}
    assert hows["usb-A_busy-if00"] == "busy"
    assert hows["usb-B_noperm-if00"] == "could not open"
    assert hows[QMX_NAME] == "usb-name"
    assert hows["ttySC0"] == "answered" and hows["ttySC1"] == "no answer"
    assert detect.pick(out).port == serial_dir(tree) + "/" + QMX_NAME


def test_a_skipped_gps_port_is_never_opened(tree, profiles):
    link(tree / "dev/serial/by-id/usb-Gps-if00", "../../ttyACM0")
    cands = detect.candidates(str(tree), serial_dir(tree))
    gps = serial_dir(tree) + "/usb-Gps-if00"
    op = FakeOpener()
    out = detect.detect(profiles, cands, str(tree), op, skip=frozenset({gps}))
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
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, str(tree), op)
    f = next(f for f in out if f.port == port)
    assert (f.how, f.detail, f.profile) == ("gps", "a u-blox, known by its USB maker", "")
    assert port not in [o[0] for o in op.log["opens"]]


def test_the_qmx_second_port_is_a_gps_not_a_second_qmx(tree, profiles):
    second = QMX_NAME.replace("-if00", "-if02")
    link(tree / "dev/serial/by-id" / second, "../../ttyACM0")
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, str(tree), op)
    f = next(f for f in out if f.port.endswith(second))
    assert (f.how, f.detail, f.profile) == ("gps", "the QMX+'s second port", "")
    assert f.port not in [o[0] for o in op.log["opens"]]
    assert detect.pick(out).port == serial_dir(tree) + "/" + QMX_NAME


def test_hat_radio_a_is_left_and_b_is_right(tree, profiles):
    sc0, sc1 = str(tree / "dev/ttySC0"), str(tree / "dev/ttySC1")
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener(answers={(sc0, 9600): b"ID019;", (sc1, 9600): b"ID505;"})
    out = {f.place: f for f in detect.detect(profiles, cands, str(tree), op)}
    a, b = out["radio A"], out["radio B"]
    assert (a.profile, a.channel, a.sound, a.how) == ("tx500mp", "left", "DigirigZero", "answered")
    assert (b.profile, b.channel, b.sound) == ("tx500mp", "right", "DigirigZero")
    assert a.baud == 9600 and a.detail == "ID019; at 9600"


def test_hat_ports_are_asked_only_for_hat_profiles(tree, profiles):
    qmx = prof(profiles, "qmx")
    asking = detect.Profile(**{**qmx.__dict__, "id": "ask", "id_command": "XX;",
                               "id_replies": ["XX1;"], "bauds": [9600], "usb_name": ""})
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    detect.detect([asking], [c for c in cands if c.place != "usb"], str(tree), op)
    assert op.log["opens"] == [] and op.writes == []


def test_a_port_name_with_unsafe_characters_is_listed_not_used(tree, profiles):
    for bad in ("usb-A B-if00", "usb-A'B-if00"):
        link(tree / "dev/serial/by-id" / bad, "../../ttyACM0")
    cands = detect.candidates(str(tree), serial_dir(tree))
    op = FakeOpener()
    out = detect.detect(profiles, cands, str(tree), op)
    bad = [f for f in out if " " in f.port or "'" in f.port]
    assert len(bad) == 2 and all(f.how == "name not usable" for f in bad)
    assert not any(" " in o[0] or "'" in o[0] for o in op.log["opens"])
    assert detect.pick(bad) is None


def test_detect_goes_on_after_a_port_that_fails_while_being_read(tree, profiles):
    link(tree / "dev/serial/by-id/usb-A_flaky-if00", "../../ttyACM0")
    cands = detect.candidates(str(tree), serial_dir(tree))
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
    out = detect.detect(profiles, cands, str(tree), op)
    f = next(x for x in out if x.port == flaky)
    assert f.how == "could not open" and "Input/output error" in f.detail
    assert next(x for x in out if x.port == sc0).how == "answered"
    assert base.log["closed"] >= 1


# --- pick, env -------------------------------------------------------------------

def test_pick_takes_the_first_radio_recognised_usb_then_a_then_b():
    usb = found("/dev/serial/by-id/u", profile="qmx", how="usb-name")
    a = found("/dev/ttySC0", "radio A", "tx500mp", "answered")
    b = found("/dev/ttySC1", "radio B", "tx500mp", "answered")
    assert detect.pick([a, b, usb]) is a   # list order is the precedence
    assert detect.pick([usb, a, b]) is usb
    assert detect.pick([found("/x"), a, b]) is a
    assert detect.pick([found("/x")]) is None


def test_env_for_writes_every_key(tree, profiles):
    cands = detect.candidates(str(tree), serial_dir(tree))
    f = detect.detect(profiles, cands[:1], str(tree), FakeOpener())[0]
    env = detect.env_for(f, prof(profiles, "qmx"))
    assert env == {
        "TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "CAT_DEVICE": f.port,
        "CAT_BAUD": "115200", "HAMLIB_MODEL": "2057", "HAMLIB_DIGU": "PKTLSB",
        "HAMLIB_DIGL": "none", "TCI_AUDIO_DEVICE": "plughw:CARD=Transceiver,DEV=0",
        "TCI_AUDIO_CHANNEL": "mono", "TCI_DEVICE_NAME": "QRP Labs QMX+"}


def test_env_for_uses_the_baud_that_answered(profiles):
    f = found("/dev/ttySC0", "radio A", "tx500mp", "answered", baud=9600,
              sound="DigirigZero", channel="left")
    env = detect.env_for(f, prof(profiles, "tx500mp"))
    assert env["CAT_BAUD"] == "9600" and env["TCI_AUDIO_CHANNEL"] == "left"
    assert env["CAT_DRIVER"] == "lab599"


# --- a computer's sound devices, from the file LINK705_SOUNDS names ----------

def sounds_file(tree, monkeypatch, text):
    p = tree / "sounds"
    p.write_bytes(text if isinstance(text, bytes) else text.encode())
    monkeypatch.setenv("LINK705_SOUNDS", str(p))
    return p


def test_one_device_in_the_sounds_file_is_the_radios(tree, profiles, monkeypatch):
    sounds_file(tree, monkeypatch, "Mac-1\tMaker Name:USB Audio:1\tQMX+ sound\n")
    assert detect.pair_sound("ttyACM0", str(tree)) == "Mac-1"
    # Whatever /sys has, or has not: a computer of this kind has none.
    assert detect.pair_sound("ttyNOPE", str(tree)) == "Mac-1"
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb"]          # the hat's sound card is not in the file
    f = detect.pick(detect.detect(profiles, cands, str(tree), FakeOpener()))
    env = detect.env_for(f, prof(profiles, "qmx"))
    assert env["TCI_AUDIO_DEVICE"] == "plughw:CARD=Mac-1,DEV=0"


def test_two_devices_in_the_sounds_file_are_none(tree, monkeypatch):
    sounds_file(tree, monkeypatch, "Transceiver\ta\tA\nOther\tb\tB\n")
    assert detect.pair_sound("ttyACM0", str(tree)) == ""
    r = run_cli(tree, "ask")
    assert (r.returncode, r.stdout) == (3, ""), r.stderr


def test_the_hat_is_there_when_the_sounds_file_has_its_sound_card(tree, monkeypatch):
    sounds_file(tree, monkeypatch, "DigirigZero\tplughw:x\tThe hat\n")
    (tree / "proc/asound/DigirigZero").rmdir()
    cands = detect.candidates(str(tree), serial_dir(tree))
    assert [c.place for c in cands] == ["usb", "radio A", "radio B"]


def test_radio_config_and_the_detector_read_the_sounds_file_alike(tree, monkeypatch):
    spec = importlib.util.spec_from_file_location("radio_config", REPO / "deploy/helpers/radio-config.py")
    radio_config = importlib.util.module_from_spec(spec)
    # No __pycache__ in deploy/helpers: install-card.sh refuses one there.
    monkeypatch.setattr(sys, "dont_write_bytecode", True)
    spec.loader.exec_module(radio_config)

    def both():
        return detect.listed_sounds(), radio_config.sound_cards(str(tree))

    path = sounds_file(tree, monkeypatch,
                       b"two\tfields\n"
                       b"a b\tdev\tlabel\n"
                       b"ctl\tde\x1bv\tlabel\n"
                       b"sep\tdev\tla\xe2\x80\xa8bel\n"
                       b"bytes\t\xff\tlabel\n"
                       b"long\tdev\t" + b"l" * 256 + b"\n"
                       b"id\t a:b c \tfirst \xc3\xa9\n"
                       b"id\tsecond\tsecond\n")
    want = {"id": (" a:b c ", "first \u00e9")}
    assert both() == (want, want)
    path.write_bytes(b"x\td\tl\n" + b"\n" * 65536)          # over the limit
    assert both() == ({}, {})
    path.unlink()
    assert both() == ({}, {})
    (tree / "real").write_text("x\td\tl\n")
    path.symlink_to("real")
    assert both() == ({}, {})
    path.unlink()
    os.mkfifo(path)
    assert both() == ({}, {})
    monkeypatch.delenv("LINK705_SOUNDS")
    assert detect.listed_sounds() is None


# --- the command line --------------------------------------------------------------

def run_cli(tree, *args):
    env = dict(os.environ, PYTHONPATH=str(TCI))
    return subprocess.run(
        [sys.executable, "-m", "link705tci.detect", *args, "--radios", str(RADIOS),
         "--root", str(tree), "--serial-dir", serial_dir(tree)],
        capture_output=True, text=True, env=env)


def test_cli_ask_prints_the_first_radio_recognised_and_exits_3_with_none(tree):
    # the QMX needs no open, so the CLI never touches a real port here
    r = run_cli(tree, "ask", "--skip", "/dev/none")
    # ttySC0/1 are plain files in the fake tree: opening them fails, the QMX is picked
    assert r.returncode == 0, r.stderr
    lines = r.stdout.splitlines()
    assert "TCI_RADIO=qmx" in lines and "CAT_DEVICE=%s/%s" % (serial_dir(tree), QMX_NAME) in lines
    assert not [l for l in lines if l.startswith(("TCI_PIN", "TCI_FOUND_HOW"))]
    (tree / "dev/serial/by-id" / QMX_NAME).unlink()
    r = run_cli(tree, "ask")
    assert r.returncode == 3 and r.stdout == ""


@pytest.mark.parametrize("args", [("ask", "--pin", ""), ("ask", "--found", "/tmp/x"),
                                  ("keep",), ("choose",)])
def test_cli_knows_no_pin_no_found_list_and_no_other_verb(tree, args):
    r = run_cli(tree, *args)
    assert r.returncode == 2 and r.stdout == ""


def test_cli_error_exits_1(tree):
    env = dict(os.environ, PYTHONPATH=str(TCI))
    r = subprocess.run([sys.executable, "-m", "link705tci.detect", "ask", "--radios",
                        "/nonexistent"], capture_output=True,
                       text=True, env=env)
    assert r.returncode == 1 and r.stderr


def test_a_trailing_newline_passes_neither_guard():
    assert not detect.PORT_OK.fullmatch("/dev/ttyUSB0\n") and detect.PORT_OK.fullmatch("/dev/ttyUSB0")
    assert not detect.ENV_OK.fullmatch("qmx\n") and detect.ENV_OK.fullmatch("qmx 1")
    assert not detect._port_ok("/dev/ttyUSB0\n") and detect._port_ok("/dev/ttyUSB0")


def test_env_for_refuses_a_value_with_a_trailing_newline(profiles):
    f = found("/dev/ttySC0\n", "radio A", "tx500mp", "answered", baud=9600)
    with pytest.raises(ValueError):
        detect.env_for(f, prof(profiles, "tx500mp"))
