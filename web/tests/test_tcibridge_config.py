"""Tests for deploy/helpers/tcibridge-config.py: TCIBridge's config.json read
as untrusted input (its folder belongs to the user TCIBridge runs as), the
device its port means, and the settings of a first start."""
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "deploy" / "helpers" / "tcibridge-config.py"

GOOD = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP",
        "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B", "baud_rate": 9600,
        "ptt_type": "RIG", "audio_device": "DigirigZero (plughw:DigirigZero,0)", "rigctld_port": 4532}


def run(*args, env=None):
    keep = {k: v for k, v in os.environ.items() if k in ("PATH", "HOME")}
    return subprocess.run([sys.executable, "-I", str(SCRIPT), *map(str, args)], capture_output=True,
                          text=True, env=dict(keep, **(env or {})), timeout=20)


def write(tmp_path, data, name="config.json"):
    p = tmp_path / name
    p.write_text(data if isinstance(data, str) else json.dumps(data))
    return p


def test_check_prints_the_settings_in_one_form(tmp_path):
    # As TCIBridge writes it, and with the keys in another order: the same output.
    a = run("check", write(tmp_path, GOOD))
    b = run("check", write(tmp_path, json.dumps(dict(reversed(GOOD.items())), indent=8), "b.json"))
    assert a.returncode == 0 and b.returncode == 0, a.stderr + b.stderr
    assert a.stdout == b.stdout and a.stdout.endswith("}\n")
    assert json.loads(a.stdout) == GOOD
    assert run("check", write(tmp_path, a.stdout, "c.json")).stdout == a.stdout


def test_check_accepts_some_of_the_keys(tmp_path):
    r = run("check", write(tmp_path, {"rigctld_port": 4532}))
    assert r.returncode == 0 and json.loads(r.stdout) == {"rigctld_port": 4532}
    r = run("check", write(tmp_path, dict(GOOD, serial_port="", audio_device="")))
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
    r = run("check", write(tmp_path, text))
    assert r.returncode == 1, (text, r.stdout)
    assert r.stdout == "" and r.stderr.startswith("tcibridge-config: ")


def test_check_refuses_a_file_over_4096_bytes(tmp_path):
    ok = json.dumps(GOOD)
    assert run("check", write(tmp_path, ok + " " * (4096 - len(ok)))).returncode == 0
    assert run("check", write(tmp_path, ok + " " * (4097 - len(ok)))).returncode == 1


def test_check_of_a_missing_file_is_exit_3(tmp_path):
    r = run("check", tmp_path / "config.json")
    assert r.returncode == 3 and r.stdout == ""
    assert run("check", tmp_path / "gone" / "config.json").returncode == 3


def test_check_follows_no_link(tmp_path):
    real = write(tmp_path, GOOD, "real.json")
    link = tmp_path / "config.json"
    link.symlink_to(real)
    r = run("check", link)
    assert r.returncode == 1 and r.stdout == ""
    # Nor a folder that is a link.
    (tmp_path / "d").mkdir()
    write(tmp_path / "d", GOOD)
    (tmp_path / "l").symlink_to(tmp_path / "d")
    assert run("check", tmp_path / "d" / "config.json").returncode == 0
    r = run("check", tmp_path / "l" / "config.json")
    assert r.returncode == 1 and r.stdout == ""


def test_check_never_waits_for_a_fifo_and_reads_no_folder(tmp_path):
    os.mkfifo(tmp_path / "config.json")
    assert run("check", tmp_path / "config.json").returncode == 1
    (tmp_path / "dir.json").mkdir()
    assert run("check", tmp_path / "dir.json").returncode == 1


def test_check_wants_a_whole_path(tmp_path):
    assert run("check", "config.json").returncode == 2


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
    seeded = run("seed", "/run/link705-tci/ports", "Lab599 TX-500MP", "",
                 env=dict(env, CAT_DRIVER="lab599", TCI_RADIO="tx500mp", CAT_DEVICE="/dev/pts/4", CAT_BAUD="9600"))
    assert json.loads(seeded.stdout)["serial_port"] == "/run/link705-tci/ports/Digirig_Zero-Radio_B", seeded.stderr
    seeded = run("seed", "/run/link705-tci/ports", "QRP Labs QMX", "",
                 env=dict(env, CAT_DRIVER="hamlib", HAMLIB_MODEL="2057", CAT_DEVICE="/tmp/by-id/usb-X", CAT_BAUD="115200"))
    assert json.loads(seeded.stdout)["serial_port"] == "/run/link705-tci/ports/usb-X", seeded.stderr


def test_device_without_a_port_or_a_good_file(tmp_path):
    r = run("device", write(tmp_path, {"rigctld_port": 4532}))
    assert r.returncode == 0 and r.stdout == "\n"
    assert run("device", write(tmp_path, "{", "bad.json")).returncode == 1
    assert run("device", tmp_path / "none.json").returncode == 3


PORTS = "/run/link705-tci/ports"


def seed(env, name="", audio=""):
    r = run("seed", PORTS, name, audio, env=env)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)


def test_seed_for_the_tx500mp_on_radio_b():
    env = {"TCI_RADIO": "tx500mp", "CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600"}
    assert seed(env, "Lab599 TX-500MP", "DigirigZero (plughw:DigirigZero,0)") == {
        "rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": PORTS + "/Digirig_Zero-Radio_B",
        "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero (plughw:DigirigZero,0)",
        "rigctld_port": 4532}
    # Without a name from Hamlib's list, the radio's own; Radio A; no sound device found.
    got = seed(dict(env, CAT_DEVICE="/dev/ttySC0"))
    assert got["rig_name"] == "Lab599 TX-500MP" and got["serial_port"] == PORTS + "/Digirig_Zero-Radio_A"
    assert got["audio_device"] == ""


def test_seed_for_a_hamlib_radio_on_usb():
    env = {"TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "HAMLIB_MODEL": "2057", "CAT_BAUD": "115200",
           "CAT_DEVICE": "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"}
    got = seed(env, "QRP Labs QMX", "Transceiver (plughw:Transceiver,0)")
    assert got == {"rig_model": 2057, "rig_name": "QRP Labs QMX",
                   "serial_port": PORTS + "/usb-QRP_Labs_QMX_Transceiver-if00", "baud_rate": 115200,
                   "ptt_type": "RIG", "audio_device": "Transceiver (plughw:Transceiver,0)",
                   "rigctld_port": 4532}
    assert seed(env)["rig_name"] == "Hamlib model 2057"
    assert seed(dict(env, CAT_DEVICE="/dev/ttyUSB0"))["serial_port"] == "/dev/ttyUSB0"


@pytest.mark.parametrize("env", [
    {},
    {"TCI_RADIO": "", "CAT_DRIVER": "", "CAT_DEVICE": "", "CAT_BAUD": ""},
    {"TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "HAMLIB_MODEL": "", "CAT_DEVICE": "/dev/ttyUSB0", "CAT_BAUD": "9600"},
    {"TCI_RADIO": "qmx", "CAT_DRIVER": "hamlib", "HAMLIB_MODEL": "2057", "CAT_DEVICE": "", "CAT_BAUD": "9600"},
    {"TCI_RADIO": "tx500mp", "CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "fast"},
    {"TCI_RADIO": "tx500mp", "CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/tty bad", "CAT_BAUD": "9600"},
    {"TCI_RADIO": "other", "CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600"},
])
def test_seed_names_no_radio_when_the_card_has_none_it_can_name(env):
    assert seed(env, "Some name", "Some (plughw:Some,0)") == {"rigctld_port": 4532}


def test_seed_drops_a_name_or_sound_device_that_would_be_refused():
    env = {"TCI_RADIO": "tx500mp", "CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600"}
    got = seed(env, "bad;name", "a\tb")
    assert got["rig_name"] == "Lab599 TX-500MP" and got["audio_device"] == ""


def test_usage():
    assert run().returncode == 2
    assert run("explode").returncode == 2
    assert run("seed", PORTS).returncode == 2
