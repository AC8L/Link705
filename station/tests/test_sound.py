"""The sound levels of the radio's own device, on pretend sound cards.

amixer and alsactl are pretend ones, alone on PATH with the few programs the
launchers need, so that no real mixer is ever asked. They log each call, answer
from tmp_path/"mixer.json" and change it. The sound cards are in a root of
their own. Where the card's own scripts have the rule, they are run on the same
pretend cards and must do the same.
"""
import copy
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading

import pytest
from conftest import ROOT
from test_runner import SERVE, served, shack, stop  # noqa: F401 (shack: a fixture)

from link705station import runner, sound, state
from link705station.station import Station
from link705web.app import create_app, sound_devices
from link705web.card import Refused, Result

HELPERS = ROOT / "deploy" / "helpers"
LEVELS = ROOT / "deploy" / "qft8-bridge-levels.sh"
BASH = shutil.which("bash")
WHOLE_PATH = os.environ["PATH"]

PROGRAM = """\
import json, os, sys, time
TOP = {top!r}
name, args = sys.argv[1], sys.argv[2:]
with open(TOP + "/calls", "a") as f:
    f.write(json.dumps([name, *args]) + "\\n")
def there(what):
    return os.path.exists(TOP + "/" + what)
if there("hang"):
    time.sleep(60)
if there("busy"):
    sys.exit(name + ": Device or resource busy")
with open(TOP + "/mixer.json") as f:
    mixer = json.load(f)
def keep(data, path):
    with open(path, "w") as f:
        json.dump(data, f)
def spec(c):
    quote = '"' if "'" in c["name"] else "'"
    return quote + c["name"] + quote + "," + str(c["index"])
def head(c):
    return "Simple mixer control '%s',%s" % (c["name"], c["index"])

if name == "alsactl":
    path, verb, card = args[1:]
    number = os.path.basename(os.readlink(TOP + "/root/proc/asound/" + card))[4:]
    if there("store-fails"):
        sys.exit("alsactl: cannot open file")
    if verb == "store":
        # Made here, with the umask alsactl was given; one that is there
        # keeps its mode. The mode is noted before anything is written.
        with open(path, "w") as f:
            with open(TOP + "/modes", "a") as modes:
                modes.write("%o\\n" % (os.fstat(f.fileno()).st_mode & 0o777))
            json.dump({{card: mixer[number]}}, f)
    else:
        with open(path) as f:
            mixer[number] = json.load(f)[card]
        keep(mixer, TOP + "/mixer.json")
    sys.exit()

number, args = args[1], args[2:]
controls = mixer.get(number)
if controls is None:
    sys.exit("amixer: Invalid card number.")
if args == ["scontrols"]:
    for c in controls:
        print(head(c))
    sys.exit()
quiet = args[0] == "-q"
verb, wanted, *change = args[quiet:]
c = next((c for c in controls if spec(c) == wanted), None)
if c is None or c.get("fault") == verb:
    sys.exit("amixer: Unable to find simple control " + wanted)
if verb == "sset":
    side, value = change
    for channel in c["channels"]:
        if value.endswith("%"):
            channel[side[0]] = int(value[:-1])
        else:
            channel[side[0] + "s"] = value in ("unmute", "cap")
    keep(mixer, TOP + "/mixer.json")
    sys.exit()
print(head(c))
if c.get("fault") != "caps":
    print("  Capabilities: " + c["caps"])
print("  Playback channels: Mono\\n  Limits: Playback 0 - 100 Capture 0 - 100")
names = ["Mono"] if len(c["channels"]) == 1 else ["Front Left", "Front Right"]
if len(names) > 1:
    print("  Mono:")
for name, channel in zip(names, c["channels"]):
    line = "  " + name + ":"
    for side, word in (("p", "Playback"), ("c", "Capture")):
        level, on = channel.get(side), channel.get(side + "s")
        if level is None and on is None:
            continue
        line += " " + word
        if level is not None:
            line += " %d [%d%%] [0.00dB]" % (level, level)
        if on is not None:
            line += " [on]" if on else " [off]"
    print(line)
"""


def control(name, caps, *channels, index=0, **more):
    return {"name": name, "index": index, "caps": caps, "channels": list(channels), **more}


BOTH = "pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined"
SPEAKER = control("Speaker", "pvolume pswitch pswitch-joined", {"p": 29, "ps": True}, {"p": 100, "ps": True})
MIC = control("Mic", BOTH, {"p": 30, "ps": True, "c": 0, "cs": False})
AGC = control("Auto Gain Control", "pswitch pswitch-joined", {"ps": True})
CODEC = [SPEAKER, MIC, AGC]

# Sound devices, whole ones and ones with a control that cannot be read.
DEVICES = {
    "a codec as it comes": CODEC,
    "nothing to change": [
        control("Speaker", "pvolume pswitch", {"p": 100, "ps": True}),
        control("Mic", BOTH, {"p": 0, "ps": False, "c": 100, "cs": True}),
        control("Auto Gain Control", "pswitch", {"ps": False})],
    "one control for both ways": [control("PCM", BOTH, {"p": 10, "ps": False, "c": 20, "cs": False})],
    "both ways and a switch only": [
        control("PCM", BOTH, {"p": 10, "ps": False, "c": 20, "cs": False}),
        control("Loopback", "pswitch", {"ps": True}), control("Source", "enum"),
        control("Old", "volume volume-joined")],
    "a control that is not read": [{**MIC}, {**SPEAKER, "fault": "sget"}],
    "one without capabilities": [{**MIC}, {**SPEAKER}, control("X", "pvolume", {"p": 1}, fault="caps")],
    "a name with both quotes": [{**MIC}, control("a'b\"c", "pvolume", {"p": 1})],
    "a control twice": [{**MIC}, {**SPEAKER}, {**SPEAKER}],
    "names that would run": [
        control("$(touch x); 'y'", "pvolume", {"p": 1}), control("-c 0", "cvolume", {"c": 1}, index=3),
        control("Mic Boost, (+20 dB)", "cvolume cswitch", {"c": 1, "cs": False})],
    "one source at a time": [
        control("Line", "cvolume cswitch cswitch-joined cswitch-exclusive", {"c": 5, "cs": False})],
    "gain controls": [
        control("AGC", BOTH, {"p": 5, "ps": True, "c": 5, "cs": True}),
        control("agc", "cswitch cswitch-exclusive", {"cs": True}, index=1),
        control("Agc 2", "cvolume cswitch", {"c": 100, "cs": True})],
    "a set that fails": [{**SPEAKER, "fault": "sset"}, {**MIC}],
}
each_device = pytest.mark.parametrize("controls", DEVICES.values(), ids=DEVICES.keys())


class Bench:
    """Pretend sound cards, and the station's folders."""

    def __init__(self, shack, monkeypatch):
        self.shack, self.top, self.paths = shack, shack.top, shack.paths
        self.root, self.bin = self.top / "root", self.top / "bin"
        self.bin.mkdir()
        (self.top / "program.py").write_text(PROGRAM.format(top=str(self.top)))
        for name in ("amixer", "alsactl"):
            program = self.bin / name
            program.write_text("#!/bin/sh\nexec %s -I %s %s \"$@\"\n" % (
                shlex.quote(sys.executable), shlex.quote(str(self.top / "program.py")), name))
            program.chmod(0o755)
        for name in ("cat", "mkdir", "ps", "rm", "sleep"):
            (self.bin / name).symlink_to(shutil.which(name))
        monkeypatch.setenv("PATH", str(self.bin))
        monkeypatch.setattr(sound, "ROOT", str(self.root))
        for name in ("PUT_BACK_LIMIT", "RESTORE_LIMIT", "LIST_LIMIT", "SET_LIMIT"):
            monkeypatch.setattr(sound, name, 60)
        self.mixer = {}
        self.station = Station(self.paths, runner.Runner(self.paths))
        self.card(0, "Built", [SPEAKER], usbid=None)
        self.card(1, "Codec", CODEC)
        self.card(2, "Other", CODEC, port="1-1.4")
        self.forget()

    def card(self, number, name, controls, usbid="0d8c:013c", port="1-1.2", product="USB PnP Sound Device\n"):
        folder = self.root / "proc/asound" / f"card{number}"
        folder.mkdir(parents=True)
        (folder / "id").write_text(name + "\n")
        (folder.parent / name).symlink_to(folder.name)
        if usbid is not None:
            (folder / "usbid").write_text(usbid + "\n")
            interface = self.root / "sys/devices/usb1" / port / f"{port}:1.0"
            (interface / "sound").mkdir(parents=True)
            (interface.parent / "product").write_text(product)
            (interface / "sound" / "device").symlink_to("..")
            links = self.root / "sys/class/sound"
            links.mkdir(parents=True, exist_ok=True)
            (links / f"card{number}").symlink_to(interface / "sound")
        self.has(number, controls)

    def has(self, number, controls):
        self.mixer[str(number)] = copy.deepcopy(controls)
        (self.top / "mixer.json").write_text(json.dumps(self.mixer))

    def now(self, number=1):
        return json.loads((self.top / "mixer.json").read_text())[str(number)]

    def radio(self, device="Codec"):
        (self.paths.settings / "radio.json").write_text(json.dumps(
            {"rig_model": 2060, "rig_name": "x", "serial_port": "/dev/ttyUSB0", "baud_rate": 9600,
             "ptt_type": "RIG", "audio_device": device}))

    def saved(self, *ids):
        (self.paths.settings / "sound-saved").write_text("".join(f"{i}\n" for i in ids))

    def fault(self, name):
        (self.top / name).write_text("")

    def calls(self):
        return [json.loads(line) for line in (self.top / "calls").read_text().splitlines()]

    def sets(self):
        return [call[5:] for call in self.calls() if "sset" in call]

    def forget(self):
        (self.top / "calls").write_text("")

    def list(self):
        result = self.station.sound_list()
        assert type(result) is Result and result.ok and result.err == ""
        return json.loads(result.out)

    def shell(self, script, *args, given="", etc=()):
        """A script of the card on the same sound cards."""
        folder = self.root / "etc/link705"
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "sound-saved").write_text("".join(f"{i}\n" for i in etc))
        return subprocess.run(
            [BASH, str(script), *args], input=given, capture_output=True, text=True, cwd=self.top,
            env={"PATH": f"{self.bin}:{WHOLE_PATH}", "LINK705_ROOT": str(self.root),
                 "LINK705_LIB": str(HELPERS), "LINK705_RUN": str(self.top / "card-run"),
                 "QFT8_AMIXER": str(self.bin / "amixer")})


@pytest.fixture
def bench(shack, monkeypatch):  # noqa: F811
    assert BASH, "the card's scripts need bash"
    return Bench(shack, monkeypatch)


@pytest.fixture
def no_program(bench):
    """Until the bench is cleared away, which looks for processes."""
    def nothing(*args, **kwargs):
        raise AssertionError("a program was run")
    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(subprocess, "Popen", nothing)
        yield


@pytest.fixture
def usual_umask():
    before = os.umask(0o022)
    yield
    os.umask(before)


# --- what a control is --------------------------------------------------------

ROLES = [
    [],
    [("pvolume pswitch", "Speaker"), (BOTH, "Mic"), ("pswitch", "Auto Gain Control")],
    [(BOTH, "PCM")],
    [(BOTH, "PCM"), ("pswitch", "Loopback"), ("enum", "Source"), ("volume", "Old")],
    [("cvolume cswitch cswitch-joined cswitch-exclusive", "Line"), ("cvolume pswitch", "Mic")],
    [("pvolume", "a"), ("cvolume", "b"), ("pvolume cvolume", "c"), ("pvolume cswitch", "d")],
    [(BOTH, "agc"), ("pvolume", "AUTO gain Control"), (BOTH, "AGC 2"), (BOTH, " AGC"), (BOTH, "Mic")],
    [("pvolume-joined", "a"), ("pswitch cswitch", "b"), ("", "c"), (BOTH, "it's \"$x\"")],
]


@pytest.mark.parametrize("word", ["full", "partial"])
def test_roles_agree_with_card_lib(word):
    for controls in ROLES:
        said = subprocess.run(
            [BASH, "-c", '. "$1" && sound_roles "$2"', "sh", str(HELPERS / "card-lib.sh"), word],
            input="".join(f"{caps}\t{name}\n" for caps, name in controls),
            capture_output=True, text=True, check=True)
        assert said.stderr == ""
        roles = said.stdout.split()
        assert len(roles) == len(controls)
        assert sound.roles(controls, word == "full") == roles, controls


# --- which device -------------------------------------------------------------

def test_only_the_saved_radios_device_is_touched(bench):
    bench.radio()
    sound.put_back(bench.paths)
    assert [d["card"] for d in bench.list()] == ["Codec"]
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"]).ok
    sound.put_back(bench.paths)
    calls = bench.calls()
    assert {c[2] for c in calls if c[0] == "amixer"} == {"1"}
    assert {c[-1] for c in calls if c[0] == "alsactl"} == {"Codec"}
    assert bench.now(0) == [SPEAKER] and bench.now(2) == CODEC


def none_of_it(bench):
    assert bench.station.sound_list() == Result(True, "[]\n", "")
    for card in ("Codec", "Built", "DigirigZero"):
        assert type(bench.station.sound_set(card, ["Speaker\t0\tplayback\t60"])) is Refused
    sound.put_back(bench.paths)
    assert not (bench.paths.settings / "sound-saved").exists()
    assert not (bench.paths.settings / "sound.state").exists()


def test_no_radio_saved_runs_no_program(bench, no_program):
    none_of_it(bench)
    radio = bench.paths.settings / "radio.json"
    for text in ("", "{", "[]", "{}", '{"audio_device": 1}', '{"audio_device": "../Codec"}',
                 '{"audio_device": ""}', '{"audio_device": "card1"}', "\udcff"):
        radio.write_bytes(text.encode("utf-8", "surrogateescape"))
        none_of_it(bench)


def test_a_device_that_is_not_there_runs_no_program(bench, no_program):
    bench.radio("Gone")
    none_of_it(bench)


def test_a_built_in_card_is_not_touched(bench, no_program):
    bench.radio("Built")
    none_of_it(bench)


def test_the_hat_is_never_the_device(bench, no_program):
    # Not even one that says it is a USB device.
    bench.card(3, "DigirigZero", CODEC, port="1-1.5")
    bench.radio("DigirigZero")
    none_of_it(bench)


def test_the_mac_changes_no_level(bench, no_program):
    bench.radio()
    bench.shack.kind("mac")
    bench.paths = bench.shack.paths
    bench.station = Station(bench.paths, runner.Runner(bench.paths))
    none_of_it(bench)


# --- before a start -----------------------------------------------------------

def test_defaults_until_the_owner_saves(bench, capfd):
    bench.radio()
    sound.put_back(bench.paths)
    assert bench.sets() == [["'Speaker',0", "playback", "100%"],
                            ["'Mic',0", "playback", "0%"], ["'Mic',0", "playback", "mute"],
                            ["'Mic',0", "capture", "100%"], ["'Mic',0", "capture", "cap"],
                            ["'Auto Gain Control',0", "playback", "mute"]]
    said = capfd.readouterr().out.splitlines()
    assert len(said) == 6 and said[0] == "sound: Codec, control Speaker: playback set to 100 %"
    bench.forget()
    sound.put_back(bench.paths)
    assert bench.sets() == [] and capfd.readouterr().out == ""
    # Until he saves; and then another device still starts with them.
    bench.saved("Codec")
    bench.radio("Other")
    sound.put_back(bench.paths)
    assert len(bench.sets()) == 6 and bench.now(2) == bench.now(1)
    assert not [c for c in bench.calls() if c[0] == "alsactl"]


@each_device
@pytest.mark.parametrize("saved", [(), ("Codec",)], ids=["not saved", "saved"])
def test_the_changes_are_those_of_bridge_levels(bench, controls, saved):
    bench.has(1, controls)
    shutil.rmtree(bench.root / "proc/asound/card2")
    (bench.root / "proc/asound/Other").unlink()
    bench.shell(LEVELS, etc=saved)
    theirs, after = bench.sets(), bench.now()
    bench.has(1, controls)
    bench.forget()
    bench.radio()
    bench.saved(*saved)
    (bench.paths.settings / "sound.state").write_text(json.dumps({"Codec": controls}))
    sound.put_back(bench.paths)
    assert (bench.sets(), bench.now()) == (theirs, after)


def test_an_unsure_control_keeps_its_playback_side(bench):
    bench.radio()
    bench.has(1, DEVICES["a control that is not read"])
    sound.put_back(bench.paths)
    assert bench.now()[0]["channels"] == [{"p": 30, "ps": True, "c": 100, "cs": True}]


def test_saved_levels_are_put_back_before_each_start(bench):
    bench.radio()
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60", "Mic\t0\tplayback\t40"]).ok
    file = str(bench.paths.settings / "sound.state")
    assert bench.calls()[-1] == ["alsactl", "-f", file, "store", "Codec"]
    for _ in range(2):
        bench.has(1, CODEC)                             # as after a new start of the computer
        bench.forget()
        sound.put_back(bench.paths)
        assert bench.calls()[0] == ["alsactl", "-f", file, "restore", "Codec"]
        assert bench.sets() == [["'Mic',0", "playback", "0%"], ["'Mic',0", "playback", "mute"]]
        assert [c["p"] for c in bench.now()[0]["channels"]] == [60, 60]


def test_a_restore_that_fails_still_has_the_monitor_off(bench, capfd):
    bench.radio()
    bench.saved("Codec")                                # and no sound.state
    sound.put_back(bench.paths)
    assert bench.sets() == [["'Mic',0", "playback", "0%"], ["'Mic',0", "playback", "mute"]]
    assert "sound: the saved levels of Codec could not be put back" in capfd.readouterr().out


def test_a_list_of_saved_devices_that_cannot_be_read_changes_nothing(bench, capfd, no_program):
    bench.radio()
    (bench.paths.settings / "sound-saved").mkdir()
    sound.put_back(bench.paths)
    said = capfd.readouterr().out
    assert said.count("\n") == 1 and "sound-saved cannot be read: no sound levels were changed" in said


def test_a_save_and_a_start_wait_for_each_other(bench, monkeypatch, capfd):
    bench.radio()
    held, done = threading.Event(), threading.Event()

    def other():
        with sound.lock(bench.paths, 60) as mine:
            assert mine
            held.set()
            done.wait(60)
    thread = threading.Thread(target=other)
    thread.start()
    try:
        assert held.wait(60)
        monkeypatch.setattr(sound, "PUT_BACK_LIMIT", 0.2)
        monkeypatch.setattr(sound, "SET_LIMIT", 0.2)
        sound.put_back(bench.paths)
        assert "the levels are being saved" in capfd.readouterr().out
        assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"]) == Result(
            False, "", "sound: another action is in progress; try again in a moment")
    finally:
        done.set()
        thread.join()
    assert bench.calls() == []


def test_without_a_lock_nothing_is_saved(bench):
    bench.radio()
    (bench.paths.run / "sound.lock").mkdir()
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"]) == Result(
        False, "", f"sound: cannot use the lock in {bench.paths.run}")
    assert bench.calls() == []


def test_var_lib_alsa_is_never_named(bench):
    bench.radio()
    bench.list()
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"]).ok
    sound.put_back(bench.paths)
    settings = str(bench.paths.settings)
    kept = [c for c in bench.calls() if c[0] == "alsactl"]
    file = f"{settings}/sound.state"
    assert [c[1:4] for c in kept] == [["-f", file, "store"], ["-f", file, "restore"]]
    with open(sound.__file__) as f:
        source = f.read()
    assert "/var/" not in source and "asound.state" not in source


# --- the Sound page -----------------------------------------------------------

def test_list_has_the_cards_shape(bench):
    bench.radio()
    devices = bench.list()
    assert devices == [{
        "card": "Codec", "name": "USB PnP Sound Device", "usbid": "0d8c:013c", "port": "1-1.2",
        "controls": [
            {"name": "Speaker", "index": 0, "playback": 29, "capture": None,
             "playback_switch": True, "capture_switch": None, "monitor": False},
            {"name": "Mic", "index": 0, "playback": 30, "capture": 0,
             "playback_switch": True, "capture_switch": False, "monitor": True},
            {"name": "Auto Gain Control", "index": 0, "playback": None, "capture": None,
             "playback_switch": True, "capture_switch": None, "monitor": False}]}]
    drawn = sound_devices(bench.station.sound_list())
    assert [c["name"] for _, c in drawn[0]["rows"]] == ["Speaker", "Mic", "Auto Gain Control"]
    assert drawn[0]["hat"] is False


@each_device
def test_the_list_is_that_of_the_cards_helper(bench, controls):
    bench.radio()
    bench.has(1, controls)
    said = bench.shell(HELPERS / "sound.sh", "list")
    assert said.returncode == 0, said.stderr
    theirs = [d for d in json.loads(said.stdout) if d["card"] == "Codec"]
    assert theirs and bench.list() == theirs
    assert sound_devices(bench.station.sound_list()) is not None


@pytest.mark.parametrize("product, usbid", [
    ("  A\x07 \u00e9 name  \nmore\n", "0d8c:013c"), ("\n", "no"), ("x" * 80, ""), ("\x1b\n", "0D8C:013C")])
def test_a_devices_name_is_that_of_the_cards_helper(bench, product, usbid):
    bench.card(3, "New_1", [], usbid=usbid, port="2-1", product=product)
    bench.radio("New_1")
    theirs = json.loads(bench.shell(HELPERS / "sound.sh", "list").stdout)
    assert bench.list() == [d for d in theirs if d["card"] == "New_1"] != []


def test_a_device_that_does_not_answer_is_listed_without_controls(bench):
    bench.radio()
    bench.fault("busy")
    assert [(d["card"], d["controls"]) for d in bench.list()] == [("Codec", [])]


def test_the_page_draws_the_device_and_no_hat(bench, monkeypatch):
    bench.radio()
    # The state comes from radio-config, which is not what is tested here.
    monkeypatch.setattr(state, "radio_config", lambda *args, **kw: state.Done(1, "", ""))
    client = create_app(card=bench.station, edition="linux").test_client()
    here = {"base_url": "http://localhost:8705", "headers": {"Origin": "http://localhost:8705"}}
    page = client.get("/sound", **here)
    text = page.get_data(as_text=True)
    assert page.status_code == 200
    assert "Codec · USB port 1-1.2" in text and 'value="29"' in text
    for word in ("Digirig", "40-pin", "DIP 8", "Radio A on"):
        assert word not in text
    names = re.findall(r'name="(c\d+_(?:name|index))" value="([^"]*)"', text)
    form = {"card": "Codec", **dict(names), "c0_playback": "55", "c0_pswitch": "on", "c1_capture": "70"}
    page = client.post("/sound/save", data=form, follow_redirects=True, **here)
    text = page.get_data(as_text=True)
    assert page.status_code == 200 and "Saved." in text and 'value="55"' in text
    assert (bench.paths.settings / "sound-saved").read_text() == "Codec\n"


def test_a_save_sets_keeps_and_marks(bench, usual_umask):
    bench.radio()
    bench.saved("Other", "Third")
    done = bench.station.sound_set("Codec", [
        "Speaker\t0\tplayback\t60", "Speaker\t0\tplayback-switch\toff",
        "Mic\t0\tcapture\t0", "Mic\t0\tcapture-switch\ton"])
    assert done == Result(True, "", "") and type(done) is Result
    assert bench.sets() == [["'Speaker',0", "playback", "60%"], ["'Speaker',0", "playback", "mute"],
                            ["'Mic',0", "capture", "0%"], ["'Mic',0", "capture", "cap"]]
    assert bench.calls()[-1][-2:] == ["store", "Codec"]
    file = bench.paths.settings / "sound-saved"
    assert file.read_text() == "Other\nThird\nCodec\n" and file.stat().st_mode & 0o777 == 0o600
    levels = bench.paths.settings / "sound.state"
    assert levels.stat().st_mode & 0o777 == 0o600
    assert (bench.top / "modes").read_text() == "600\n"
    # The station's own umask is as it was.
    (bench.top / "new").write_text("")
    assert (bench.top / "new").stat().st_mode & 0o777 == 0o644
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t61"]).ok
    assert file.read_text() == "Other\nThird\nCodec\n"


def test_a_file_of_levels_others_can_read_is_closed_before_a_save(bench, usual_umask):
    bench.radio()
    levels = bench.paths.settings / "sound.state"
    levels.write_text("{}")
    levels.chmod(0o644)
    assert bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"]).ok
    assert (bench.top / "modes").read_text() == "600\n"
    assert levels.stat().st_mode & 0o777 == 0o600


def test_a_file_of_levels_that_cannot_be_closed_is_not_written(bench, monkeypatch):
    bench.radio()
    levels = bench.paths.settings / "sound.state"
    levels.write_text("{}")

    def refuse(path, mode):
        raise PermissionError(1, "Operation not permitted")
    with monkeypatch.context() as patch:
        patch.setattr(os, "chmod", refuse)
        done = bench.station.sound_set("Codec", ["Speaker\t0\tplayback\t60"])
    assert done == Result(False, "", "sound: the levels are set, but could not be kept for the next start")
    assert levels.read_text() == "{}" and not (bench.paths.settings / "sound-saved").exists()


GOOD = "Speaker\t0\tplayback\t60"
WRONG = {
    "no change": [],
    "201 lines": [GOOD] * 201,
    "an empty line": [GOOD, "", GOOD],
    "no tabs": [GOOD, "Speaker 0 playback 60"],
    "a word too many": [GOOD, GOOD + "\tx"],
    "odd characters": [GOOD, "it's\t\"\\\x01\x1b\u00e9\t~#"],
    "an unknown part": [GOOD, "Speaker\t0\tvolume\t60"],
    "too loud": [GOOD, "Speaker\t0\tplayback\t101", GOOD],
    "not plain digits": [GOOD, "Speaker\t0\tplayback\t060"],
    "digits of another script": [GOOD, "Speaker\t0\tplayback\t\u0661"],
    "a percent sign": [GOOD, "Speaker\t0\tplayback\t60%"],
    "a level with odd characters": [GOOD, "Speaker\t0\tplayback\t$(x) ~a,{b}!"],
    "not on or off": [GOOD, "Speaker\t0\tplayback-switch\tmaybe"],
    "a part it does not have": [GOOD, "Speaker\t0\tcapture\t60"],
    "a switch it does not have": [GOOD, "Speaker\t0\tcapture-switch\ton"],
    "no such control": [GOOD, "Line In\t0\tplayback\t60"],
    "no such index": [GOOD, "Speaker\t1\tplayback\t60"],
}


@pytest.mark.parametrize("lines", WRONG.values(), ids=WRONG.keys())
def test_set_refuses_before_it_changes_anything(bench, lines):
    bench.radio()
    ours = bench.station.sound_set("Codec", lines)
    assert type(ours) is Refused and not ours.ok and ours.out == ""
    theirs = bench.shell(HELPERS / "sound.sh", "set", "Codec", given="".join(f"{x}\n" for x in lines))
    assert (theirs.returncode, theirs.stderr) == (2, ours.err + "\n")
    assert bench.sets() == [] and bench.now() == CODEC
    assert not [c for c in bench.calls() if c[0] == "alsactl"]
    assert not (bench.paths.settings / "sound-saved").exists()


def test_another_cards_id_is_refused(bench):
    bench.radio()
    for card in ("Built", "Gone", "DigirigZero", "", "a b", "../x", "a_name_of_16_char", "-c"):
        ours = bench.station.sound_set(card, [GOOD])
        theirs = bench.shell(HELPERS / "sound.sh", "set", card, given=GOOD + "\n")
        assert type(ours) is Refused and (theirs.returncode, theirs.stderr) == (2, ours.err + "\n"), card
    # The card would set this one: it is a USB device too.
    assert bench.station.sound_set("Other", [GOOD]) == Refused(
        False, "", "sound: Other is not a USB sound device that is plugged in, nor the Digirig Zero hat")
    assert bench.sets() == [] and bench.now() == bench.now(2) == CODEC


def test_a_save_that_fails_says_what_of_it(bench):
    bench.radio()
    file = bench.paths.settings / "sound-saved"
    bench.fault("store-fails")
    assert bench.station.sound_set("Codec", [GOOD]) == Result(
        False, "", "alsactl: cannot open file\n"
        "sound: the levels are set, but could not be kept for the next start")
    assert not file.exists()
    (bench.top / "store-fails").unlink()
    bench.has(1, DEVICES["a set that fails"])
    assert bench.station.sound_set("Codec", [GOOD, "Mic\t0\tcapture\t50"]) == Result(
        False, "", "amixer: Unable to find simple control 'Speaker',0\n"
        "sound: could not set: Speaker,0 playback")
    assert bench.now()[1]["channels"][0]["c"] == 50 and file.read_text() == "Codec\n"
    file.unlink()
    file.mkdir()
    assert "but Codec could not be marked as saved" in bench.station.sound_set(
        "Codec", ["Mic\t0\tcapture\t50"]).err
    bench.fault("busy")
    assert bench.station.sound_set("Codec", [GOOD]).err == (
        "sound: amixer could not list the controls of Codec")


def test_one_action_at_a_time(bench):
    bench.radio()
    with bench.station._alone():
        assert bench.station.sound_set("Codec", [GOOD]) == Result(
            False, "", "sound: another action is in progress; try again in a moment")
        assert [d["card"] for d in bench.list()] == ["Codec"]
    assert bench.sets() == []


# --- under the runner ---------------------------------------------------------

@pytest.mark.parametrize("fault", ["", "missing", "busy", "hang"])
def test_a_busy_or_missing_amixer_does_not_stop_the_service(bench, monkeypatch, fault):
    shack = bench.shack
    bench.radio()
    if fault == "missing":
        (bench.bin / "amixer").unlink()
    elif fault:
        bench.fault(fault)
    # The runner with the real put_back, on the pretend sound cards.
    python, option, script = shack.command()
    changed = script.replace("sound.put_back = put_back\n",
                             f"sound.ROOT = {str(bench.root)!r}\n"
                             f"sound.PUT_BACK_LIMIT = {1 if fault == 'hang' else 60}\n")
    assert changed != script
    monkeypatch.setattr(shack, "command", lambda: (python, option, changed))
    process = shack.start()
    served(shack)
    assert shack.log() == ["tci-precheck", "tci-run"]
    if fault:
        assert "sound: amixer could not list the controls of Codec" in shack.said()
        assert bench.sets() == []
    else:
        assert len(bench.sets()) == 6 and "could not" not in shack.said()
    assert stop(process) == 0
