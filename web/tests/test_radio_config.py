"""Tests for deploy/helpers/radio-config.py: the card's saved radio
(radio.json) and TCIBridge's config.json, both read as untrusted input, the
launchers' lines, the Radio tab's lists and the conversions between them."""
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "deploy" / "helpers" / "radio-config.py"

GOOD = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP",
        "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B", "baud_rate": 9600,
        "ptt_type": "RIG", "audio_device": "DigirigZero (plughw:DigirigZero,0)", "rigctld_port": 4532}


def run(*args, env=None, stdin=""):
    keep = {k: v for k, v in os.environ.items() if k in ("PATH", "HOME")}
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, args)], capture_output=True, input=stdin,
                          text=True, encoding="utf-8", env=dict(keep, **(env or {})), timeout=20)


def write(tmp_path, data, name="config.json"):
    p = tmp_path / name
    p.write_text(data if isinstance(data, str) else json.dumps(data))
    return p


def test_check_prints_the_settings_in_one_form(tmp_path):
    # As TCIBridge writes it, and with the keys in another order: the same output.
    a = run("check", write(tmp_path, GOOD), "--tcibridge")
    b = run("check", write(tmp_path, json.dumps(dict(reversed(GOOD.items())), indent=8), "b.json"), "--tcibridge")
    assert a.returncode == 0 and b.returncode == 0, a.stderr + b.stderr
    assert a.stdout == b.stdout and a.stdout.endswith("}\n")
    assert json.loads(a.stdout) == GOOD
    assert run("check", write(tmp_path, a.stdout, "c.json"), "--tcibridge").stdout == a.stdout


def test_check_accepts_some_of_the_keys(tmp_path):
    r = run("check", write(tmp_path, {"rigctld_port": 4532}), "--tcibridge")
    assert r.returncode == 0 and json.loads(r.stdout) == {"rigctld_port": 4532}
    r = run("check", write(tmp_path, dict(GOOD, serial_port="", audio_device="")), "--tcibridge")
    assert r.returncode == 0, r.stderr


@pytest.mark.parametrize("text", [
    "", "{", "[1, 2]", '"text"', "null", "{} trailing",
    json.dumps(dict(GOOD, extra=1)),
    json.dumps(dict(GOOD, rig_model=True)),
    json.dumps(dict(GOOD, rig_model="2060")),
    json.dumps(dict(GOOD, rig_model=0)),
    json.dumps(dict(GOOD, rig_model=100000)),
    json.dumps(dict(GOOD, rig_model=2060.5)),
    json.dumps(dict(GOOD, rig_name="x" * 101)),
    json.dumps(dict(GOOD, rig_name="a;b")),
    json.dumps(dict(GOOD, rig_name="a,b")),
    json.dumps(dict(GOOD, rig_name="a\nb")),
    json.dumps(dict(GOOD, rig_name=5)),
    json.dumps(dict(GOOD, serial_port="ttyUSB0")),
    json.dumps(dict(GOOD, serial_port="/dev/tty USB0")),
    json.dumps(dict(GOOD, serial_port="/dev/" + "x" * 255)),
    json.dumps(dict(GOOD, serial_port="/dev/tty\u00e9")),
    json.dumps(dict(GOOD, baud_rate=299)),
    json.dumps(dict(GOOD, baud_rate=4000001)),
    json.dumps(dict(GOOD, baud_rate="9600")),
    json.dumps(dict(GOOD, ptt_type="RTS CTS")),
    json.dumps(dict(GOOD, ptt_type="")),
    json.dumps(dict(GOOD, ptt_type="x" * 17)),
    json.dumps(dict(GOOD, audio_device="x" * 201)),
    json.dumps(dict(GOOD, audio_device="a\tb")),
    json.dumps(dict(GOOD, rigctld_port=1023)),
    json.dumps(dict(GOOD, rigctld_port=65536)),
    json.dumps(dict(GOOD, rigctld_port=None)),
    '{"rig_model": 2060, "rig_model": 1}',
])
def test_check_refuses(tmp_path, text):
    r = run("check", write(tmp_path, text), "--tcibridge")
    assert r.returncode == 1, (text, r.stdout)
    assert r.stdout == "" and r.stderr.startswith("radio-config: ")


def test_check_refuses_a_file_over_4096_bytes(tmp_path):
    ok = json.dumps(GOOD)
    assert run("check", write(tmp_path, ok + " " * (4096 - len(ok))), "--tcibridge").returncode == 0
    assert run("check", write(tmp_path, ok + " " * (4097 - len(ok))), "--tcibridge").returncode == 1


def test_check_of_a_missing_file_is_exit_3(tmp_path):
    r = run("check", tmp_path / "config.json", "--tcibridge")
    assert r.returncode == 3 and r.stdout == ""
    assert run("check", tmp_path / "gone" / "config.json", "--tcibridge").returncode == 3


def test_check_follows_no_link(tmp_path):
    real = write(tmp_path, GOOD, "real.json")
    link = tmp_path / "config.json"
    link.symlink_to(real)
    r = run("check", link, "--tcibridge")
    assert r.returncode == 1 and r.stdout == ""
    # Nor a folder that is a link.
    (tmp_path / "d").mkdir()
    write(tmp_path / "d", GOOD)
    (tmp_path / "l").symlink_to(tmp_path / "d")
    assert run("check", tmp_path / "d" / "config.json", "--tcibridge").returncode == 0
    r = run("check", tmp_path / "l" / "config.json", "--tcibridge")
    assert r.returncode == 1 and r.stdout == ""


def test_check_never_waits_for_a_fifo_and_reads_no_folder(tmp_path):
    os.mkfifo(tmp_path / "config.json")
    assert run("check", tmp_path / "config.json", "--tcibridge").returncode == 1
    (tmp_path / "dir.json").mkdir()
    assert run("check", tmp_path / "dir.json", "--tcibridge").returncode == 1


def test_check_wants_a_whole_path(tmp_path):
    assert run("check", "config.json", "--tcibridge").returncode == 2


def test_get(tmp_path):
    p = write(tmp_path, GOOD)
    assert run("get", p, "rig_model").stdout == "2060\n"
    assert run("get", p, "rig_name").stdout == "Lab599 TX-500MP\n"
    assert run("get", p, "baud_rate").stdout == "9600\n"
    r = run("get", write(tmp_path, {"rigctld_port": 4532}, "few.json"), "rig_model")
    assert r.returncode == 1 and r.stdout == ""
    assert run("get", p, "password").returncode == 2
    assert run("get", write(tmp_path, "{", "bad.json"), "rig_model").returncode == 1
    assert run("get", tmp_path / "none.json", "rig_model").returncode == 3


@pytest.mark.parametrize("port,device", [
    ("/run/link705-tci/ports/Digirig_Zero-Radio_A", "/dev/ttySC0"),
    ("/run/link705-tci/ports/Digirig_Zero-Radio_B", "/dev/ttySC1"),
    ("/run/link705-tci/ports/usb-QRP_Labs_QMX-if00", "/dev/serial/by-id/usb-QRP_Labs_QMX-if00"),
    ("/dev/ttyUSB0", "/dev/ttyUSB0"),
    ("/dev/serial/by-id/usb-X", "/dev/serial/by-id/usb-X"),
    ("", ""),
])
def test_device(tmp_path, port, device):
    r = run("device", write(tmp_path, dict(GOOD, serial_port=port)))
    assert r.returncode == 0 and r.stdout == device + "\n"


def test_device_follows_the_places_tcibridge_ports_is_given(tmp_path):
    # tcibridge-ports reads the same three names: the links it makes and the
    # devices named here stay the same things (the bench's pretend radio).
    env = {"TCIBRIDGE_HAT_A": "/dev/pts/3", "TCIBRIDGE_HAT_B": "/dev/pts/4", "TCIBRIDGE_BY_ID": "/tmp/by-id"}
    for port, device in (("/run/link705-tci/ports/Digirig_Zero-Radio_A", "/dev/pts/3"),
                         ("/run/link705-tci/ports/Digirig_Zero-Radio_B", "/dev/pts/4"),
                         ("/run/link705-tci/ports/usb-X", "/tmp/by-id/usb-X"),
                         ("/dev/ttyUSB0", "/dev/ttyUSB0")):
        r = run("device", write(tmp_path, dict(GOOD, serial_port=port)), env=env)
        assert r.returncode == 0 and r.stdout == device + "\n", (port, r.stdout, r.stderr)


def test_device_without_a_port_or_a_good_file(tmp_path):
    r = run("device", write(tmp_path, {"rigctld_port": 4532}))
    assert r.returncode == 0 and r.stdout == "\n"
    assert run("device", write(tmp_path, "{", "bad.json")).returncode == 1
    assert run("device", tmp_path / "none.json").returncode == 3


PORTS = "/run/link705-tci/ports"


def test_usage():
    assert run().returncode == 2
    assert run("explode").returncode == 2


# ---- the card's saved radio (radio.json) ----

RADIOS = REPO / "deploy" / "radios"
TX = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1",
      "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}
QMX_PORT = "/dev/serial/by-id/usb-QRP_Labs_QMX-if00"
QMX = {"rig_model": 2057, "rig_name": "QRP Labs QMX/QMX+", "serial_port": QMX_PORT,
       "baud_rate": 115200, "ptt_type": "RIG", "audio_device": "Transceiver"}
ICOM = dict(QMX, rig_model=3073, rig_name="Icom IC-7300")
HAT_REASON = "the Digirig Zero's sound card goes with Radio A or Radio B"
MODELS = "1\tHamlib Dummy\nnot a model\n2057\tQRP Labs QMX/QMX+\n2060\tLab599 TX-500MP\n3073\tIcom IC-7300\n"
ARECORD = """**** List of CAPTURE Hardware Devices ****
card 0: DigirigZero [Digirig Zero], device 0: Digirig Zero wm8960-hifi-0 [Digirig Zero wm8960-hifi-0]
  Subdevices: 1/1
  Subdevice #0: subdevice #0
card 1: Transceiver [QMX Transceiver], device 0: USB Audio [USB Audio]
  Subdevices: 1/1
"""


@pytest.fixture
def card(tmp_path):
    """A stand-in root: the hat, a QMX+ with its two ports, both sound cards."""
    root = tmp_path / "root"
    dev, by_id, asound = root / "dev", root / "dev/serial/by-id", root / "proc/asound"
    by_id.mkdir(parents=True)
    asound.mkdir(parents=True)
    for name in ("ttySC0", "ttySC1", "ttyACM0", "ttyACM1"):
        (dev / name).write_text("")
    (by_id / "usb-QRP_Labs_QMX-if00").symlink_to("../../ttyACM0")
    (by_id / "usb-QRP_Labs_QMX-if02").symlink_to("../../ttyACM1")
    for n, name in enumerate(("DigirigZero", "Transceiver")):
        (asound / ("card%d" % n)).mkdir()
        (asound / name).symlink_to("card%d" % n)
    (asound / "cards").write_text("")
    (asound / "seq").mkdir()
    return root


def add_usb_port(root, name, tty, vendor):
    """A by-id port whose USB maker's id is told by /sys."""
    (root / "dev" / tty).write_text("")
    (root / "dev/serial/by-id" / name).symlink_to("../../" + tty)
    usb = root / "sys/devices/usb1/1-1.3"
    (usb / "1-1.3:1.0").mkdir(parents=True)
    (usb / "idVendor").write_text(vendor + "\n")
    (root / "sys/class/tty" / tty).mkdir(parents=True)
    (root / "sys/class/tty" / tty / "device").symlink_to(usb / "1-1.3:1.0")


def env_of(tmp_path, root, data):
    return run("env", write(tmp_path, data, "radio.json"), "--radios", RADIOS, "--root", root)


def lines_of(r):
    assert r.returncode == 0, r.stderr
    return dict(line.split("=", 1) for line in r.stdout.splitlines())


def choices(tmp_path, root, data, *more):
    r = run("choices", write(tmp_path, data, "radio.json"), "--root", root, *more)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)


def values(entries):
    return [e["value"] for e in entries]


def make(tmp_path, root, radio, *more):
    models = write(tmp_path, MODELS, "models.txt")
    return run("make", *(radio[k] for k in ("rig_model", "serial_port", "baud_rate", "ptt_type", "audio_device")),
               "--models", models, "--root", root, *more)


def test_check_of_the_cards_file_has_six_keys(tmp_path):
    r = run("check", write(tmp_path, dict(reversed(TX.items()))))
    assert r.returncode == 0 and r.stdout == json.dumps(TX, indent=2) + "\n"
    r = run("check", write(tmp_path, dict(TX, rigctld_port=4532)))
    assert r.returncode == 1 and r.stdout == "" and "rigctld_port" in r.stderr
    assert run("check", tmp_path / "none.json").returncode == 3


def test_env_for_the_tx500mp_on_radio_b(tmp_path, card):
    r = env_of(tmp_path, card, TX)
    assert r.returncode == 0, r.stderr
    assert r.stdout.splitlines() == [
        "TCI_RADIO=tx500mp", "CAT_DRIVER=lab599", "CAT_DEVICE=/dev/ttySC1",
        "CAT_BAUD=9600", "HAMLIB_MODEL=2060", "HAMLIB_DIGU=", "HAMLIB_DIGL=",
        "TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0", "TCI_AUDIO_CHANNEL=right",
        "TCI_DEVICE_NAME=Lab599 TX-500MP", "CAT_PTT=RIG"]
    assert lines_of(env_of(tmp_path, card, dict(TX, serial_port="/dev/ttySC0")))["TCI_AUDIO_CHANNEL"] == "left"
    # Another sound card on the hat's port has no sides.
    assert lines_of(env_of(tmp_path, card, dict(TX, audio_device="Transceiver")))["TCI_AUDIO_CHANNEL"] == "mono"


def test_env_for_the_qmx_takes_its_profiles_modes(tmp_path, card):
    got = lines_of(env_of(tmp_path, card, QMX))
    assert got == {"TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "CAT_DEVICE": QMX_PORT, "CAT_BAUD": "115200",
                   "HAMLIB_MODEL": "2057", "HAMLIB_DIGU": "PKTLSB", "HAMLIB_DIGL": "none",
                   "TCI_AUDIO_DEVICE": "plughw:CARD=Transceiver,DEV=0", "TCI_AUDIO_CHANNEL": "mono",
                   "TCI_DEVICE_NAME": "QRP Labs QMX/QMX+", "CAT_PTT": "RIG"}


def test_env_for_a_model_without_a_profile(tmp_path, card):
    got = lines_of(env_of(tmp_path, card, ICOM))
    assert (got["CAT_DRIVER"], got["HAMLIB_MODEL"], got["TCI_RADIO"]) == ("hamlib", "3073", "")
    assert got["HAMLIB_DIGU"] == "" and got["HAMLIB_DIGL"] == ""


@pytest.mark.parametrize("model", [2050, 2060])
@pytest.mark.parametrize("ptt", ["RTS", "DTR", "NONE"])
def test_env_keys_a_lab599_radio_by_cat_whatever_is_saved(tmp_path, card, model, ptt):
    assert lines_of(env_of(tmp_path, card, dict(TX, rig_model=model, ptt_type=ptt)))["CAT_PTT"] == "RIG"


@pytest.mark.parametrize("ptt", ["RIG", "RTS", "DTR", "NONE"])
def test_env_passes_rts_dtr_and_none_for_other_models(tmp_path, card, ptt):
    assert lines_of(env_of(tmp_path, card, dict(ICOM, ptt_type=ptt)))["CAT_PTT"] == ptt


REASONS = [
    (dict(TX, serial_port=""), "no CAT port is set"),
    (dict(TX, audio_device=""), "no sound card is set"),
    (dict(TX, audio_device="Gone"), "the sound card Gone is not there"),
    (dict(TX, audio_device="cards"), "the sound card cards is not there"),
    (dict(TX, audio_device="../../dev"), "the sound card ../../dev is not there"),
    (dict(TX, serial_port=QMX_PORT), HAT_REASON),
]


@pytest.mark.parametrize("data,reason", REASONS)
def test_env_exit_3_and_the_reason(tmp_path, card, data, reason):
    r = env_of(tmp_path, card, data)
    assert (r.returncode, r.stdout, r.stderr) == (3, "", reason + "\n")


def test_env_exit_3_with_no_radio(tmp_path, card):
    no_model = {k: v for k, v in TX.items() if k != "rig_model"}
    r = env_of(tmp_path, card, no_model)
    assert (r.returncode, r.stdout, r.stderr) == (3, "", "no radio set\n")
    r = run("env", tmp_path / "none.json", "--radios", RADIOS, "--root", card)
    assert (r.returncode, r.stdout, r.stderr) == (3, "", "no radio set\n")


def test_env_serves_a_saved_port_that_is_unplugged(tmp_path, card):
    gone = "/dev/serial/by-id/usb-Gone-if00"
    assert lines_of(env_of(tmp_path, card, dict(ICOM, serial_port=gone)))["CAT_DEVICE"] == gone


@pytest.mark.parametrize("damage", ["not JSON", "unknown key", "link", "too large"])
def test_a_damaged_file_is_no_radio(tmp_path, card, damage):
    if damage == "link":
        path = tmp_path / "radio.json"
        path.symlink_to(write(tmp_path, TX, "real.json"))
    else:
        path = write(tmp_path, {"not JSON": "{", "unknown key": json.dumps(dict(TX, extra=1)),
                                "too large": json.dumps(TX).ljust(5000)}[damage], "radio.json")
    assert run("check", path).returncode == 1
    r = run("env", path, "--radios", RADIOS, "--root", card)
    assert (r.returncode, r.stdout, r.stderr) == (3, "", "no radio set\n")
    r = run("choices", path, "--root", card)
    assert r.returncode == 0, r.stderr
    got = json.loads(r.stdout)
    assert got["saved"] == {} and got["problem"] == "" and got["ports"]
    # A Save replaces it.
    r = make(tmp_path, card, TX, "--saved", path)
    assert r.returncode == 0 and json.loads(r.stdout) == TX


def test_choices_lists_ports_and_sound_cards(tmp_path, card):
    (card / "dev/serial/by-id/usb-Acme_Serial_1-if00-port0").symlink_to("../../ttyUSB0")
    got = choices(tmp_path, card, TX)
    assert got == {
        "saved": TX,
        "ports": [{"value": p, "label": p} for p in (
            "/dev/serial/by-id/usb-Acme_Serial_1-if00-port0", QMX_PORT, "/dev/ttySC0", "/dev/ttySC1")],
        "sounds": [{"value": "DigirigZero", "label": "DigirigZero (plughw:DigirigZero,0)"},
                   {"value": "Transceiver", "label": "Transceiver (plughw:Transceiver,0)"}],
        "problem": ""}


def test_a_port_is_labelled_as_tcibridges_page_lists_it(tmp_path, card):
    """With the folder TCIBridge lists on a card, a label is the path of the
    port's name there: the whole of what its page shows."""
    got = choices(tmp_path, card, TX, "--ports-dir", "/run/link705-tci/ports/")
    assert got["ports"] == [
        {"value": QMX_PORT, "label": "/run/link705-tci/ports/usb-QRP_Labs_QMX-if00"},
        {"value": "/dev/ttySC0", "label": "/run/link705-tci/ports/Digirig_Zero-Radio_A"},
        {"value": "/dev/ttySC1", "label": "/run/link705-tci/ports/Digirig_Zero-Radio_B"}]
    # A port of another folder has no name there: its own path.
    folder = tmp_path / "ports"
    folder.mkdir()
    (folder / "usb-X").write_text("")
    got = choices(tmp_path, card, TX, "--serial-dir", folder, "--ports-dir", "/run/link705-tci/ports")
    assert got["ports"][0] == {"value": str(folder / "usb-X"), "label": str(folder / "usb-X")}


def test_a_sound_card_is_labelled_as_tcibridges_page_lists_it(tmp_path, card):
    """"<name> (plughw:<id>,0)", the name being the one arecord -l gives in
    brackets: the short name of /proc/asound/cards."""
    (card / "proc/asound/cards").write_text(
        " 0 [DigirigZero    ]: simple-card - DigirigZero\n"
        "                      DigirigZero\n"
        " 1 [Transceiver    ]: USB-Audio - QMX Transceiver\n"
        "                      QRP Labs QMX Transceiver at usb-3f980000.usb-1.2, full speed\n")
    assert choices(tmp_path, card, QMX)["sounds"] == [
        {"value": "DigirigZero", "label": "DigirigZero (plughw:DigirigZero,0)"},
        {"value": "Transceiver", "label": "QMX Transceiver (plughw:Transceiver,0)"}]
    # A list that cannot be used leaves the ids as the names.
    (card / "proc/asound/cards").write_text(" 1 [Transceiver    ]: USB-Audio - QMX\x1b Transceiver\n")
    assert choices(tmp_path, card, QMX)["sounds"][1]["label"] == "Transceiver (plughw:Transceiver,0)"
    (card / "proc/asound/cards").unlink()
    assert choices(tmp_path, card, QMX)["sounds"][1]["label"] == "Transceiver (plughw:Transceiver,0)"


def test_choices_without_the_hats_sound_card_or_any_port(tmp_path, card):
    (card / "proc/asound/DigirigZero").unlink()
    got = choices(tmp_path, card, QMX)
    assert values(got["ports"]) == [QMX_PORT] and values(got["sounds"]) == ["Transceiver"]
    empty = tmp_path / "empty"
    empty.mkdir()
    r = run("choices", tmp_path / "none.json", "--root", empty)
    assert r.returncode == 0 and json.loads(r.stdout) == {"saved": {}, "ports": [], "sounds": [], "problem": ""}


def test_choices_takes_another_folder_of_ports(tmp_path, card):
    folder = tmp_path / "ports"
    folder.mkdir()
    (folder / "usb-X").write_text("")
    got = choices(tmp_path, card, TX, "--serial-dir", folder)
    assert values(got["ports"]) == [str(folder / "usb-X"), "/dev/ttySC0", "/dev/ttySC1"]


def test_choices_leaves_out_skipped_and_known_gps_ports(tmp_path, card):
    add_usb_port(card, "usb-u-blox_7-if00", "ttyACM2", "1546")
    acme = "/dev/serial/by-id/usb-Acme-if00"
    (card / "dev/ttyUSB0").write_text("")
    (card / "dev/serial/by-id/usb-Acme-if00").symlink_to("../../ttyUSB0")
    hat = ["/dev/ttySC0", "/dev/ttySC1"]
    assert values(choices(tmp_path, card, TX)["ports"]) == [acme, QMX_PORT] + hat
    # Skipped by its name, and by the device behind it.
    for skip in (acme, "/dev/ttyUSB0"):
        assert values(choices(tmp_path, card, TX, "--skip", skip)["ports"]) == [QMX_PORT] + hat
    got = choices(tmp_path, card, TX, "--skip", acme, "--skip", "/dev/ttySC0")
    assert values(got["ports"]) == [QMX_PORT, "/dev/ttySC1"]
    # The GPS's port is no radio's, saved or not.
    got = choices(tmp_path, card, dict(ICOM, serial_port=acme), "--skip", acme)
    assert acme not in values(got["ports"])


def test_choices_keeps_the_saved_port_and_sound_when_they_are_gone(tmp_path, card):
    gone = "/dev/serial/by-id/usb-Gone_Cable-if00"
    got = choices(tmp_path, card, dict(ICOM, serial_port=gone, audio_device="Device"))
    assert {"value": gone, "label": gone} in got["ports"]
    assert {"value": "Device", "label": "Device (plughw:Device,0)"} in got["sounds"]
    for f in ("dev/ttySC0", "dev/ttySC1", "proc/asound/DigirigZero"):
        (card / f).unlink()
    got = choices(tmp_path, card, TX)
    assert got["ports"][-1] == {"value": "/dev/ttySC1", "label": "/dev/ttySC1"}
    assert got["sounds"][-1] == {"value": "DigirigZero", "label": "DigirigZero (plughw:DigirigZero,0)"}


@pytest.mark.parametrize("data,reason", REASONS + [(TX, ""), (QMX, "")])
def test_choices_problem_is_the_reason_env_gives(tmp_path, card, data, reason):
    got = choices(tmp_path, card, data)
    assert got["problem"] == reason and got["saved"] == data
    assert "" not in values(got["ports"]) + values(got["sounds"])


def test_choices_calls_an_unplugged_radio_with_its_own_sound_card_no_problem(tmp_path, card):
    (card / "dev/serial/by-id/usb-QRP_Labs_QMX-if00").unlink()
    (card / "proc/asound/Transceiver").unlink()
    assert choices(tmp_path, card, QMX)["problem"] == ""         # waited for: its port is not there
    # What plugging it in does not put right is still said.
    assert choices(tmp_path, card, dict(QMX, audio_device=""))["problem"] == "no sound card is set"
    assert choices(tmp_path, card, dict(QMX, audio_device="DigirigZero"))["problem"] == HAT_REASON
    # The port there and the sound card not: not served.
    (card / "dev/serial/by-id/usb-QRP_Labs_QMX-if00").symlink_to("../../ttyACM0")
    assert choices(tmp_path, card, QMX)["problem"] == "the sound card Transceiver is not there"


@pytest.mark.parametrize("radio", [TX, QMX, dict(ICOM, ptt_type="RTS", baud_rate=4800)])
def test_make_accepts_a_listed_radio_and_prints_the_file(tmp_path, card, radio):
    r = make(tmp_path, card, radio)
    assert r.returncode == 0, r.stderr
    assert r.stdout == json.dumps(radio, indent=2) + "\n"
    assert run("check", write(tmp_path, r.stdout, "made.json")).stdout == r.stdout


@pytest.mark.parametrize("change,word", [
    ({"rig_model": 9999}, "model"),
    ({"rig_model": "not"}, "model"),
    ({"rig_model": ""}, "model"),
    ({"serial_port": "/dev/ttyUSB7"}, "port"),
    ({"serial_port": ""}, "port"),
    ({"serial_port": "/dev/serial/by-id/usb-QRP_Labs_QMX-if02"}, "port"),
    ({"audio_device": "Gone"}, "sound"),
    ({"audio_device": ""}, "sound"),
    ({"serial_port": QMX_PORT}, "hat"),
])
def test_make_refuses(tmp_path, card, change, word):
    r = make(tmp_path, card, dict(TX, **change))
    assert (r.returncode, r.stdout, r.stderr) == (1, "", word + "\n")


@pytest.mark.parametrize("change", [{"baud_rate": 1200}, {"baud_rate": "09600"}, {"ptt_type": "CAT"}])
def test_make_with_a_rate_or_method_not_on_the_lists_is_wrong_use(tmp_path, card, change):
    r = make(tmp_path, card, dict(TX, **change))
    assert r.returncode == 2 and r.stdout == ""


def test_make_refuses_a_skipped_port(tmp_path, card):
    r = make(tmp_path, card, TX, "--skip", "/dev/ttySC1")
    assert (r.returncode, r.stderr) == (1, "port\n")


def test_make_accepts_the_saved_port_and_sound_when_they_are_gone(tmp_path, card):
    gone = dict(ICOM, serial_port="/dev/serial/by-id/usb-Gone-if00", audio_device="Device")
    assert make(tmp_path, card, gone).stderr == "port\n"
    r = make(tmp_path, card, gone, "--saved", write(tmp_path, gone, "radio.json"))
    assert r.returncode == 0 and json.loads(r.stdout) == gone


DETECTED = """TCI_RADIO=tx500mp
CAT_DRIVER=lab599
CAT_DEVICE=/dev/ttySC1
CAT_BAUD=9600
HAMLIB_MODEL=
HAMLIB_DIGU=
HAMLIB_DIGL=
TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0
TCI_AUDIO_CHANNEL=right
TCI_DEVICE_NAME=Lab599 TX-500MP
TCI_PIN=
TCI_FOUND_HOW=answered
"""


def test_unset_reads_proc_asound(tmp_path, card):
    # A card: no LINK705_SOUNDS, the sound cards are those of /proc/asound.
    r = env_of(tmp_path, card, TX)
    assert (r.returncode, r.stderr) == (0, "")
    assert r.stdout.splitlines() == [
        "TCI_RADIO=tx500mp", "CAT_DRIVER=lab599", "CAT_DEVICE=/dev/ttySC1", "CAT_BAUD=9600",
        "HAMLIB_MODEL=2060", "HAMLIB_DIGU=", "HAMLIB_DIGL=",
        "TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0", "TCI_AUDIO_CHANNEL=right",
        "TCI_DEVICE_NAME=Lab599 TX-500MP", "CAT_PTT=RIG"]


# ---- a computer's sound devices, from the file LINK705_SOUNDS names ----

UID = "AppleUSBAudioEngine:Maker Name:USB Audio:14100000:1"
SOUNDS = "Transceiver\t" + UID + "\tQMX+ sound\n"


def sounds_env(tmp_path, text=SOUNDS):
    p = tmp_path / "sounds"
    p.write_bytes(text if isinstance(text, bytes) else text.encode())
    return {"LINK705_SOUNDS": str(p)}


def choices_with(tmp_path, root, data, env):
    r = run("choices", write(tmp_path, data, "radio.json"), "--root", root, env=env)
    assert (r.returncode, r.stderr) == (0, "")
    return json.loads(r.stdout)


def env_with(tmp_path, root, data, env):
    return run("env", write(tmp_path, data, "radio.json"), "--radios", RADIOS, "--root", root, env=env)


def test_sounds_file_gives_the_choices(tmp_path, card):
    # The card's stand-in root has two sound cards: neither is listed.
    env = sounds_env(tmp_path)
    got = choices_with(tmp_path, card, QMX, env)
    assert got["sounds"] == [{"value": "Transceiver", "label": "QMX+ sound"}]
    assert got["problem"] == ""
    # The hat's two ports go with its sound card in the file, not in /proc/asound.
    assert values(got["ports"]) == [QMX_PORT]
    got = choices_with(tmp_path, card, TX, sounds_env(tmp_path, "DigirigZero\tplughw:x\tThe hat\n"))
    assert values(got["ports"]) == [QMX_PORT, "/dev/ttySC0", "/dev/ttySC1"]
    assert got["sounds"] == [{"value": "DigirigZero", "label": "The hat"}]


def test_env_gives_the_files_device(tmp_path, card):
    r = env_with(tmp_path, card, QMX, sounds_env(tmp_path))
    assert (r.returncode, r.stderr) == (0, "")
    assert "TCI_AUDIO_DEVICE=" + UID in r.stdout.splitlines()
    assert "TCI_AUDIO_CHANNEL=mono" in r.stdout.splitlines()


def test_make_takes_an_id_of_the_file_and_saves_the_id(tmp_path, card):
    env = sounds_env(tmp_path, "Other\t" + UID + "\tAnother\n")
    radio = dict(QMX, audio_device="Other")
    models = write(tmp_path, MODELS, "models.txt")
    args = ["make", "2057", QMX_PORT, 115200, "RIG", "Other", "--models", models, "--root", card]
    r = run(*args, env=env)
    assert (r.returncode, r.stderr) == (0, "")
    assert json.loads(r.stdout) == radio
    # A sound card of /proc/asound that the file does not have is refused.
    args[5] = "Transceiver"
    r = run(*args, env=env)
    assert (r.returncode, r.stdout, r.stderr) == (1, "", "sound\n")


def test_a_saved_id_that_is_not_in_the_file_is_not_there(tmp_path, card):
    env = sounds_env(tmp_path, "Other\t" + UID + "\tAnother\n")
    r = env_with(tmp_path, card, QMX, env)
    assert (r.returncode, r.stdout, r.stderr) == (3, "", "the sound card Transceiver is not there\n")
    got = choices_with(tmp_path, card, QMX, env)
    assert got["problem"] == "the sound card Transceiver is not there"
    assert got["sounds"] == [{"value": "Other", "label": "Another"},
                             {"value": "Transceiver", "label": "Transceiver"}]


def test_bad_lines_of_the_sounds_file_are_skipped(tmp_path, card):
    text = (b"Two\tfields\n"
            b"a b\tdev\tlabel\n"
            b"Ctl\tde\x1bv\tlabel\n"
            b"Ctl2\tdev\tla\x0cbel\n"
            b"Crlf\tdev\tlabel\r\n"
            b"Four\tdev\tlabel\tmore\n"
            b"Empty\t\tlabel\n"
            b"NoLabel\tdev\t\n"
            b"Long\t" + b"d" * 256 + b"\tlabel\n"
            b"Bytes\tde\xffv\tlabel\n"
            b"\n"
            b"Good\t" + b"d" * 255 + b"\tfirst\n"
            b"Good\tsecond\tsecond\n"
            b"Last\tdev\tno newline")
    got = choices_with(tmp_path, card, {}, sounds_env(tmp_path, text))
    assert got["sounds"] == [{"value": "Good", "label": "first"}, {"value": "Last", "label": "no newline"}]


def test_a_sounds_file_that_is_a_link_or_missing_is_no_sound(tmp_path, card):
    real = tmp_path / "real"
    real.write_text(SOUNDS)
    (tmp_path / "link").symlink_to(real)
    (tmp_path / "folder").mkdir()
    (tmp_path / "linked-folder").symlink_to(tmp_path)
    os.mkfifo(tmp_path / "fifo")
    (tmp_path / "large").write_text(SOUNDS + "\n" * (65537 - len(SOUNDS)))
    bad = [tmp_path / "link", tmp_path / "none", tmp_path / "folder", tmp_path / "fifo",
           tmp_path / "linked-folder" / "real", tmp_path / "large", "real", ""]
    for path in bad:
        env = {"LINK705_SOUNDS": str(path)}
        assert choices_with(tmp_path, card, {}, env)["sounds"] == [], path
        r = env_with(tmp_path, card, QMX, env)
        assert (r.returncode, r.stderr) == (3, "the sound card Transceiver is not there\n"), path
    # At the limit it is read.
    (tmp_path / "large").write_text(SOUNDS + "\n" * (65536 - len(SOUNDS)))
    assert env_with(tmp_path, card, QMX, {"LINK705_SOUNDS": str(tmp_path / "large")}).returncode == 0


def test_from_env_maps_the_detectors_answer():
    r = run("from-env", "--radios", RADIOS, stdin=DETECTED)
    assert r.returncode == 0, r.stderr
    assert r.stdout == json.dumps(TX, indent=2) + "\n"
    # As a card's tci.env has it: comments and other keys beside the radio's.
    r = run("from-env", "--radios", RADIOS, stdin=(
        "# TCI_RADIO=tx500mp\nTCI_PORT=40001\nTCI_RADIO=qmx\nCAT_DRIVER=hamlib\nHAMLIB_MODEL=2057\n"
        "CAT_DEVICE=%s\nCAT_BAUD=115200\nTCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0\n" % QMX_PORT))
    assert json.loads(r.stdout) == dict(QMX, rig_name="QRP Labs QMX+")


@pytest.mark.parametrize("text", [
    "", "TCI_RADIO=\nCAT_DEVICE=\nCAT_BAUD=\n", "TCI_RADIO=other\nCAT_DEVICE=/dev/x\nCAT_BAUD=9600\n",
    "TCI_RADIO=tx500mp\nCAT_DEVICE=\nCAT_BAUD=9600\n", "TCI_RADIO=tx500mp\nCAT_DEVICE=/dev/ttySC1\nCAT_BAUD=\n"])
def test_from_env_exit_3_with_no_radio(text):
    r = run("from-env", "--radios", RADIOS, stdin=text)
    assert r.returncode == 3 and r.stdout == ""


def to_tcibridge(tmp_path, data, listing=ARECORD):
    r = run("to-tcibridge", write(tmp_path, data, "radio.json"), PORTS, stdin=listing)
    assert r.returncode == 0, r.stderr
    return r.stdout


def test_to_tcibridge_names_the_port_and_the_sound_his_way(tmp_path):
    text = to_tcibridge(tmp_path, TX)
    assert text == json.dumps(dict(TX, serial_port=PORTS + "/Digirig_Zero-Radio_B",
                                   audio_device="Digirig Zero (plughw:DigirigZero,0)", rigctld_port=4532),
                              indent=2) + "\n"
    assert run("check", write(tmp_path, text), "--tcibridge").stdout == text
    got = json.loads(to_tcibridge(tmp_path, QMX))
    assert got["serial_port"] == PORTS + "/usb-QRP_Labs_QMX-if00"
    assert got["audio_device"] == "QMX Transceiver (plughw:Transceiver,0)"
    # A card that is not listed keeps its id.
    assert json.loads(to_tcibridge(tmp_path, TX, ""))["audio_device"] == "DigirigZero (plughw:DigirigZero,0)"


def test_to_tcibridge_with_no_radio_is_the_port_alone(tmp_path):
    alone = json.dumps({"rigctld_port": 4532}, indent=2) + "\n"
    assert to_tcibridge(tmp_path, {}) == alone and to_tcibridge(tmp_path, "{") == alone
    r = run("to-tcibridge", tmp_path / "none.json", PORTS, stdin=ARECORD)
    assert r.returncode == 0 and r.stdout == alone


@pytest.mark.parametrize("listing", [ARECORD, "", ARECORD.replace("device 0", "device 1")])
@pytest.mark.parametrize("radio", [TX, QMX, dict(TX, serial_port="", audio_device=""),
                                   dict(TX, audio_device="Digirig Zero (plughw:DigirigZero,1)")])
def test_round_trip_is_the_same_file(tmp_path, radio, listing):
    text = to_tcibridge(tmp_path, radio, listing)
    r = run("from-tcibridge", write(tmp_path, text))
    assert r.returncode == 0 and r.stdout == json.dumps(radio, indent=2) + "\n"


def test_from_tcibridge_keeps_what_the_tab_cannot_make(tmp_path):
    def back(**change):
        r = run("from-tcibridge", write(tmp_path, dict(GOOD, **change)))
        assert r.returncode == 0, r.stderr
        return json.loads(r.stdout)
    assert back() == TX
    assert back(serial_port="", audio_device="", rig_model=1) == dict(TX, serial_port="", audio_device="", rig_model=1)
    assert back(audio_device="USB Audio CODEC")["audio_device"] == "USB Audio CODEC"
    assert back(audio_device="X (plughw:Device,1)")["audio_device"] == "X (plughw:Device,1)"


def test_from_tcibridge_refuses_a_bad_file(tmp_path):
    assert run("from-tcibridge", write(tmp_path, "{")).returncode == 1
    assert run("from-tcibridge", tmp_path / "none.json").returncode == 3
