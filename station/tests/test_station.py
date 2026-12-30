"""The actions of the pages, with the runner around pretend launchers.

The pretend detector prints what the test wrote to tmp_path/"found"; it opens
nothing. radio-config is the card's own, with the pretend Mac's ports and
sounds.
"""
import inspect
import json
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time

import pytest
from conftest import ROOT
from test_runner import SERVE, SOON, running, served, shack, until  # noqa: F401 (shack: a fixture)

from link705station import paths as P
from link705station import procs, runner, state, station, system
from link705station.station import Station
from link705web.card import Card, NothingFound, Refused, Result

DETECTOR = """\
import os, time
TOP = {top!r}
def main(argv):
    with open(TOP + "/log", "a") as f:
        f.write("detect\\n")
    with open(TOP + "/asked", "w") as f:
        f.write("\\n".join(argv))
    while os.path.exists(TOP + "/hold"):
        time.sleep(0.02)
    with open(TOP + "/found") as f:
        code, _, text = f.read().partition("\\n")
    print(text, end="")
    return int(code)
"""
# What the pretend tool of the Mac does for "sounds" and "ports DIR".
TOOL = """\
case "$1" in
  sounds) cat "$top/sounds" ;;
  # A port that stays is never away: the runner refreshes beside the pages.
  ports) for p in "$2"/*; do grep -qw "${p##*/}" "$top/ports" || rm -f "$p"; done
         for p in $(cat "$top/ports"); do [ -L "$2/$p" ] || ln -s "$top/dev/$p" "$2/$p" 2>/dev/null; done ;;
esac
"""
# At every return to receive: what served before serves no more (see served).
GONE = 'rm -f "$top/ready"\n'
# Said by a launcher: which model is saved when it is called.
SAVED = 'echo "saved $(sed -n "s/.*rig_model.: //p" "$LINK705_RADIO_FILE" 2>/dev/null)" >> "$top/log"\n'


class Desk:
    """What the pages call, and the shack behind it."""

    def __init__(self, shack):
        self.shack, self.paths = shack, shack.paths
        self.runner = runner.Runner(shack.paths)
        self.station = Station(shack.paths, self.runner)

    def file(self, name):
        return self.paths.settings / name

    def port(self, name="cat"):
        return str(self.paths.run / "ports" / name)

    def radio(self):
        try:
            return json.loads(self.file("radio.json").read_text())
        except FileNotFoundError:
            return None

    def save(self, model="2060", port=None, baud="9600", ptt="RIG", audio="Codec"):
        return self.station.radio_set(model, port or self.port(), baud, ptt, audio)

    def finds(self, code=0, port=None, **more):
        lines = {"TCI_RADIO": "tx500mp", "CAT_DEVICE": port or self.port(), "CAT_BAUD": "9600",
                 "TCI_AUDIO_DEVICE": "plughw:CARD=Codec,DEV=0",
                 "TCI_DEVICE_NAME": "Lab599 TX-500MP", **more}
        text = "".join(f"{k}={v}\n" for k, v in lines.items()) if code == 0 else ""
        (self.shack.top / "found").write_text(f"{code}\n{text}")

    def on(self, service="tci"):
        assert self.station.set_mode(service).ok
        served(self.shack, f"{service}-run")

    def log(self, without=("put_back", "refresh")):
        return [line for line in self.shack.log() if line not in without]

    def forget(self):
        (self.shack.top / "log").write_text("")


def furnish(shack):  # noqa: F811
    """What the actions need in HOME: radio-config, the radios, the models and
    a pretend detector, which finds nothing."""
    top, home = shack.top, shack.home
    for service in runner.SERVICES:
        shack.does(f"{service}-run-rx", GONE)
    program = home / "lib" / "radio-config"
    program.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} -I '
                       f'{shlex.quote(str(ROOT / "deploy/helpers/radio-config.py"))} "$@"\n')
    program.chmod(0o755)
    shutil.copytree(ROOT / "deploy" / "radios", home / "share" / "radios")
    (home / "share" / "hamlib-models.txt").write_text("2060\tLab599 TX-500MP\n2057\tQRPLabs QMX\n")
    package = home / "lib" / "tci" / "link705tci"
    package.mkdir(parents=True)
    (package / "__init__.py").write_text("")
    (package / "detect.py").write_text(DETECTOR.format(top=str(top)))
    (top / "found").write_text("3\n")


@pytest.fixture
def desk(shack, monkeypatch):  # noqa: F811
    top = shack.top
    shack.mac(TOOL)
    furnish(shack)
    (top / "dev").mkdir()
    for name in ("cat", "other"):
        (top / "dev" / name).write_text("")
    (top / "ports").write_text("cat other\n")
    (top / "sounds").write_text("Codec\tthe device\tA codec\n")
    monkeypatch.setattr(runner, "COMMAND", shack.command())
    monkeypatch.setattr(system, "MAC", False)           # its ifconfig is not run
    monkeypatch.setattr(system, "REFRESH_LIMIT", 60)
    monkeypatch.setattr(state, "LIMIT", 60)
    desk = Desk(shack)
    yield desk
    desk.runner.stop()


# --- the methods ------------------------------------------------------------

def methods(cls):
    return {name: list(inspect.signature(f).parameters.values())
            for name, f in inspect.getmembers(cls, inspect.isfunction) if not name.startswith("_")}


HERE = {"state", "rig_status", "set_mode", "radio_set", "radio_detect", "varanny_save_call", "sound_list", "sound_set"}


def test_every_method_of_card_is_there(desk, monkeypatch):
    def plain(parameters):
        return [(p.name, p.kind, p.default) for p in parameters]
    cards, ours = methods(Card), methods(Station)
    assert not issubclass(Station, Card)
    assert set(cards) - set(ours) == set()
    for name, parameters in cards.items():
        assert plain(ours[name]) == plain(parameters), name

    def nothing(*args, **kwargs):
        raise AssertionError("a program was run")
    with monkeypatch.context() as patch:
        patch.setattr(subprocess, "Popen", nothing)
        for name in sorted(set(cards) - HERE):
            values = ["on"] * (len(cards[name]) - 1)
            result = getattr(desk.station, name)(*values)
            assert type(result) is Refused, name
            assert result == Refused(False, "", f"{name}: not in this package")


def test_no_roots_program_is_named():
    for module in (station, state):
        words = re.findall(r"\w+", inspect.getsource(module))
        assert not {"sudo", "systemctl", "nmcli"} & set(words)


# --- set_mode ---------------------------------------------------------------

def test_first_start_is_all_off(desk):
    assert station.saved_mode(desk.paths) == "standby"
    modes = desk.station.state()["modes"]
    assert modes["tci"] == modes["varanny"] == "inactive"


def test_the_mode_is_remembered(desk):
    desk.on("tci")
    assert desk.file("mode").read_text() == "tci\n"
    assert desk.station.state()["modes"]["tci"] == "active"
    assert desk.station.set_mode("standby") == Result(True, "", "")
    assert desk.file("mode").read_text() == "standby\n"
    assert desk.log()[-1] == "tci-run rx"
    assert desk.station.state()["modes"]["tci"] == "inactive"
    desk.file("mode").write_text("bridge\n")
    assert station.saved_mode(desk.paths) == "standby"
    desk.file("mode").unlink()
    assert station.saved_mode(desk.paths) == "standby"


def test_a_mode_of_the_card_only_is_refused(desk):
    desk.on("tci")
    desk.forget()
    for mode in ("bridge", "emulator", "", "tci "):
        assert type(desk.station.set_mode(mode)) is Refused
    assert desk.log() == [] and desk.runner.status().service == "tci"


def test_never_both(desk):
    desk.on("tci")
    desk.forget()
    desk.on("varanny")
    assert desk.log() == ["varanny-precheck", "tci-run ended", "tci-run rx",
                          "varanny-precheck", "varanny-run"]


def test_a_failing_precheck_changes_nothing(desk):
    desk.on("tci")
    desk.forget()
    desk.shack.does("varanny-precheck", "echo 'varanny-precheck: the reason' >&2; exit 1\n")
    result = desk.station.set_mode("varanny")
    assert result == Result(False, "", "varanny-precheck: the reason\n"
                            "set-mode: Varanny cannot be started; nothing was changed")
    assert desk.log() == ["varanny-precheck"]
    assert desk.runner.status() == ("tci", "active", "")
    assert station.saved_mode(desk.paths) == "tci"
    (desk.paths.home / "lib" / "tci-precheck").unlink()
    result = desk.station.set_mode("tci")
    assert not result.ok and "tci-precheck: cannot be run: " in result.err
    assert result.err.endswith("set-mode: the TCI server cannot be started; nothing was changed")
    assert "tci-run ended" not in desk.log()


@pytest.mark.parametrize("service", ["tci", "varanny"])
@pytest.mark.parametrize("kind", ["deb", "appimage", "mac"])
def test_switching_on_without_a_radio_opens_no_port(desk, kind, service):
    """Another device may be on it. The service waits for a radio to be saved;
    only Detect asks the ports."""
    desk.shack.kind(kind)
    desk.station = Station(desk.shack.paths, desk.runner)
    desk.finds()                                        # a radio is there
    for saved in (None, "{", '{"rig_model": 2060}'):    # none that can be used
        if saved:
            desk.file("radio.json").write_text(saved)
        desk.forget()
        desk.on(service)
        assert "detect" not in desk.log() and not (desk.shack.top / "asked").exists()
        assert desk.log()[-1] == f"{service}-run"
        assert desk.runner.status() == (service, "active", "")
        assert station.saved_mode(desk.paths) == service
        assert (desk.file("radio.json").read_text() if saved else desk.radio()) == saved
        assert desk.station.set_mode("standby").ok
    assert desk.station.radio_detect().ok
    assert desk.log()[-1] == "detect" and desk.radio()["serial_port"] == desk.port()


def test_switching_on_with_a_radio_saved(desk):
    assert desk.save().ok
    before = desk.file("radio.json").read_bytes()
    desk.on("tci")
    desk.forget()
    desk.on("tci")                                      # again: started afresh
    assert desk.log() == ["tci-precheck", "tci-run ended", "tci-run rx", "tci-precheck", "tci-run"]
    assert desk.file("radio.json").read_bytes() == before


def test_a_mode_that_cannot_be_written(desk, monkeypatch):
    desk.on("tci")

    def full(path, text, mode=0o600):
        raise OSError(28, "No space left on device")
    monkeypatch.setattr(P, "write_whole", full)
    result = desk.station.set_mode("standby")
    monkeypatch.undo()
    assert result == Result(False, "", f"tci: could not write {desk.file('mode')}")
    assert desk.runner.status().service == ""           # off all the same


# --- the radio --------------------------------------------------------------

def test_inputs_are_refreshed_first(desk):
    # Each finds what was plugged in just before.
    (desk.shack.top / "ports").write_text("cat\n")
    tab = desk.station.state()["radio_tab"]
    assert [p["value"] for p in tab["ports"]] == [desk.port()]
    assert tab["sounds"] == [{"value": "Codec", "label": "A codec"}]
    (desk.shack.top / "ports").write_text("other\n")
    (desk.shack.top / "sounds").write_text("New\tthe device\tNew\n")
    assert desk.save(port=desk.port("other"), audio="New").ok
    desk.forget()
    assert type(desk.station.radio_detect()) is NothingFound
    assert desk.log(without=()) == ["refresh", "detect"]
    asked = (desk.shack.top / "asked").read_text().split("\n")
    assert asked == ["ask", "--radios", str(desk.paths.home / "share" / "radios"),
                     "--serial-dir", str(desk.paths.run / "ports")]


def test_on_linux_the_ports_are_the_systems(desk):
    desk.shack.kind("deb")
    linux = Station(desk.shack.paths, desk.runner)
    assert type(linux.radio_detect()) is NothingFound
    # The ports of the Digirig Zero hat are never opened.
    assert (desk.shack.top / "asked").read_text().split("\n")[3:] == [
        "--skip", "/dev/ttySC0", "--skip", "/dev/ttySC1"]
    assert "refresh" not in desk.log(without=())


@pytest.fixture
def pi(desk):
    """The desk on a Pi with the Digirig Zero's driver, its files in a root of
    their own."""
    root, port = desk.shack.top / "root", "/dev/serial/by-id/usb-Pretend-if00"
    sounds = root / "proc/asound"
    for number, name in enumerate(("Codec", "DigirigZero")):
        (sounds / f"card{number}").mkdir(parents=True)
        (sounds / name).symlink_to(f"card{number}")
    for path in ("/dev/ttySC0", "/dev/ttySC1", port):
        (root / path[1:]).parent.mkdir(parents=True, exist_ok=True)
        (root / path[1:]).write_text("")
    program = desk.paths.home / "lib" / "radio-config"
    program.write_text(f'#!/bin/sh\nverb=$1; shift\n'
                       f'case "$verb" in make|choices) set -- --root {shlex.quote(str(root))} "$@" ;; esac\n'
                       f'exec {shlex.quote(sys.executable)} -I '
                       f'{shlex.quote(str(ROOT / "deploy/helpers/radio-config.py"))} "$verb" "$@"\n')
    desk.shack.kind("deb")
    desk.paths = desk.shack.paths
    desk.station = Station(desk.paths, desk.runner)
    desk.port = lambda name="": port
    return desk


def test_the_hat_cannot_be_saved(pi):
    pi.on("tci")
    pi.forget()
    for saved in (None, {"rig_model": 2060, "rig_name": "x", "serial_port": "/dev/ttySC0",
                         "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}):
        if saved:                                       # by hand, or from a card
            pi.file("radio.json").write_text(json.dumps(saved))
        for port in ("/dev/ttySC0", "/dev/ttySC1"):
            for audio in ("DigirigZero", "Codec"):
                assert pi.save(port=port, audio=audio) == Refused(False, "", "radio: port")
        assert pi.save(audio="DigirigZero") == Refused(False, "", "radio: sound")
        assert pi.radio() == saved
    assert pi.log() == [] and pi.runner.status() == ("tci", "active", "")
    assert pi.save().ok                                 # another radio can


def test_inputs_that_cannot_be_written_stop_no_page(desk, capfd):
    (desk.paths.run / "inputs.lock").mkdir()
    assert desk.station.state()["card"] == "rw"
    desk.station.state()
    assert capfd.readouterr().out.count("could not be refreshed") == 1  # said once


def test_save_order(desk):
    desk.on("tci")
    desk.forget()
    desk.shack.does("tci-run-rx", GONE + SAVED)
    desk.shack.does("tci-precheck", SAVED)
    assert desk.save() == Result(True, "", "")
    served(desk.shack)
    assert desk.log() == ["tci-run ended", "tci-run rx", "saved ", "tci-precheck", "saved 2060,", "tci-run"]
    assert desk.radio() == {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": desk.port(),
                            "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "Codec"}


def test_a_save_with_all_off_starts_nothing(desk):
    assert desk.save().ok
    assert desk.runner.status().service == "" and desk.log() == []


def test_a_refused_save_stops_nothing(desk):
    desk.on("tci")
    desk.forget()
    for wrong, word in (({"port": "/dev/none"}, "port"), ({"model": "1"}, "model"), ({"audio": "x"}, "sound"),
                        ({"baud": "1"}, "value"), ({"ptt": "--saved"}, "value")):
        result = desk.save(**wrong)
        assert type(result) is Refused and result == Refused(False, "", f"radio: {word}")
    assert desk.log() == [] and desk.radio() is None
    assert desk.runner.status() == ("tci", "active", "")


def test_values_that_cannot_be_checked_stop_nothing(desk):
    desk.on("tci")
    desk.forget()
    (desk.paths.home / "share" / "hamlib-models.txt").unlink()
    result = desk.save()
    assert type(result) is Result and not result.ok
    assert result.err.startswith("radio: the values could not be checked (exit 1); nothing was changed: ")
    assert not desk.save(port="a\0b").ok
    assert desk.log() == [] and desk.radio() is None


def test_a_save_that_cannot_be_written_starts_the_service_again(desk, monkeypatch):
    desk.on("tci")
    desk.forget()
    whole = P.write_whole

    def full(path, text, mode=0o600):
        if path == desk.file("radio.json"):
            raise OSError(28, "No space left on device")
        whole(path, text, mode)
    monkeypatch.setattr(P, "write_whole", full)
    assert desk.save() == Result(False, "", f"tci: could not write {desk.file('radio.json')}")
    served(desk.shack)
    assert desk.log() == ["tci-run ended", "tci-run rx", "tci-precheck", "tci-run"]


def test_detect_found_saves(desk):
    desk.on("tci")
    desk.forget()
    desk.finds(port=desk.port("other"))
    assert desk.station.radio_detect() == Result(True, "", "")
    served(desk.shack)
    assert desk.log() == ["tci-run ended", "tci-run rx", "detect", "tci-precheck", "tci-run"]
    assert desk.radio() == {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": desk.port("other"),
                            "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "Codec"}


def test_detect_nothing_found_keeps_the_radio(desk):
    assert desk.save().ok
    before = desk.file("radio.json").read_bytes()
    desk.on("varanny")
    result = desk.station.radio_detect()
    assert type(result) is NothingFound and result.ok
    assert desk.file("radio.json").read_bytes() == before
    served(desk.shack, "varanny-run")


def test_a_detection_that_fails_starts_the_service_again(desk):
    desk.on("tci")
    desk.finds(1)
    assert desk.station.radio_detect().err == "radio: the detector failed (exit 1); nothing was written"
    served(desk.shack)
    desk.finds(TCI_RADIO="unknown")
    assert desk.station.radio_detect().err == (
        "radio: the radio found could not be saved (radio-config: exit 3); nothing was written")
    served(desk.shack)
    assert desk.radio() is None


def test_a_service_that_failed_is_started_again(desk):
    desk.shack.does("tci-run", "echo 'the reason'; exit 1\n")
    assert desk.station.set_mode("tci").ok
    until(lambda: desk.runner.status().word == "failed" and "the reason" in desk.runner.status().error)
    for clear in (True, False):
        modes = desk.station.state(clear_failed=clear)["modes"]
        assert modes["tci"] == "failed" and "the reason" in modes["tci_error"]
    desk.shack.does("tci-run", SERVE)
    assert desk.save().ok
    served(desk.shack)
    assert desk.runner.status() == ("tci", "active", "")


def test_no_port_is_asked_beside_what_may_still_run(desk, monkeypatch):
    desk.on("tci")
    desk.forget()
    monkeypatch.setattr(runner, "end_leftovers", lambda paths, limit=None, say=None: False)
    assert desk.station.radio_detect().err == "radio: link705-tci could not be stopped"

    def broken(paths, limit=None, say=None):
        raise OSError(5, "Input/output error")
    monkeypatch.setattr(runner, "end_leftovers", broken)
    assert desk.station.radio_detect().err == "radio: link705-tci could not be stopped"
    monkeypatch.undo()
    assert "detect" not in desk.log()


def test_a_lock_that_cannot_be_used(desk):
    (desk.paths.run / "runner.lock").mkdir()
    assert desk.station.radio_detect() == Result(
        False, "", f"radio: cannot use the lock in {desk.paths.run}")
    assert "detect" not in desk.log()


def test_a_detector_keeps_the_lock_when_the_station_is_killed(desk):
    top, paths = desk.shack.top, desk.paths
    (top / "hold").write_text("")
    killed = subprocess.Popen(
        [sys.executable, "-c", f"""
import sys
sys.path[:0] = [{str(ROOT / 'station')!r}, {str(ROOT / 'web')!r}]
from pathlib import Path
from link705station import paths, runner, station
where = paths.Paths(*map(Path, {[str(p) for p in paths[:3]]!r}), "deb")
station.Station(where, runner.Runner(where)).radio_detect()
"""], stdin=subprocess.DEVNULL)
    until((top / "asked").exists)
    killed.kill()
    killed.wait()
    with runner.lock(paths, 0.5) as mine:
        assert not mine                                 # a new runner waits
    (top / "hold").unlink()
    with runner.lock(paths, 60) as mine:
        assert mine


def test_no_port_is_asked_beside_another_program_at_the_radio(desk, monkeypatch):
    monkeypatch.setattr(station, "PORTS_WAIT", 0)
    held, done = threading.Event(), threading.Event()

    def hold():
        with runner.lock(desk.paths):
            held.set()
            done.wait(60)
    other = threading.Thread(target=hold)
    other.start()
    held.wait(60)
    result = desk.station.radio_detect()
    done.set()
    other.join()
    assert result == Result(False, "", "radio: another action is in progress; try again in a moment")
    assert "detect" not in desk.log()


# --- the end of the station -------------------------------------------------

def closed(desk, seconds=60):
    """The station closed, and the action that was at work ended."""
    desk.station.close(time.monotonic() + seconds)
    assert not desk.station._action.acquire(blocking=False)     # none can begin
    assert not running(str(desk.shack.home / "lib"))
    assert desk.runner.status() == ("", "inactive", "")


def test_closed_in_the_precheck_of_a_start(desk):
    desk.shack.does("varanny-precheck", SERVE)
    desk.on("tci")
    action = threading.Thread(target=lambda: desk.station.set_mode("varanny"))
    action.start()
    until(lambda: "varanny-precheck" in desk.log())
    closed(desk)
    action.join(60)
    assert not action.is_alive()
    assert desk.log()[-4:] == ["varanny-precheck", "tci-run ended", "tci-run rx",
                               "varanny-precheck ended"]


def test_closed_while_the_detector_asks(desk):
    """The service that was on is not started again."""
    desk.on("tci")
    (desk.shack.top / "hold").write_text("")
    results = []
    action = threading.Thread(target=lambda: results.append(desk.station.radio_detect()))
    action.start()
    until((desk.shack.top / "asked").exists)
    closed(desk)
    action.join(60)
    assert not results[0].ok
    assert not running(str(desk.shack.home))
    with runner.lock(desk.paths, 0) as mine:
        assert mine                                     # it held the lock
    assert desk.log().count("tci-run") == 1
    assert desk.radio() is None


def test_closed_with_nothing_at_work_ends_no_program(desk, monkeypatch):
    monkeypatch.setattr(procs, "look", lambda *limit: pytest.fail("looked"))
    closed(desk)
    assert desk.save() == Result(
        False, "", "radio: another action is in progress; try again in a moment")


def test_a_program_that_cannot_be_ended_is_not_waited_for(desk, monkeypatch):
    (desk.shack.top / "hold").write_text("")
    action = threading.Thread(target=desk.station.radio_detect)
    action.start()
    until((desk.shack.top / "asked").exists)
    monkeypatch.setattr(procs, "look", lambda *limit: None)
    monkeypatch.setattr(runner, "KILL_WAIT", 0.1)
    began = time.monotonic()
    desk.station.close(began + 0.5)
    assert time.monotonic() - began < SOON
    (desk.shack.top / "hold").unlink()
    action.join(60)


# --- one at a time, the callsign, the files ---------------------------------

def test_two_actions_at_once(desk):
    desk.shack.does("tci-precheck", 'while [ ! -e "$top/go" ]; do sleep 0.02; done\n')
    results = []
    first = threading.Thread(target=lambda: results.append(desk.station.set_mode("tci")))
    first.start()
    until(lambda: "tci-precheck" in desk.log())
    busy = "another action is in progress; try again in a moment"
    before = {p.name: p.read_bytes() for p in desk.paths.settings.iterdir()}
    second = (desk.station.set_mode("standby"), desk.save(), desk.station.radio_detect(),
              desk.station.varanny_save_call("K1ABC"))
    after = {p.name: p.read_bytes() for p in desk.paths.settings.iterdir()}
    assert desk.station.state()["modes"]["tci"] == "inactive"   # the pages are still drawn
    (desk.shack.top / "go").write_text("")
    first.join()
    assert second == tuple(Result(False, "", f"{who}: {busy}")
                           for who in ("set-mode", "radio", "radio", "varanny-save"))
    assert before == after
    assert results == [Result(True, "", "")]


def test_callsign_rules(desk):
    call = desk.station.varanny_save_call
    P.merge_settings(desk.file("varanny.env"), {"VARANNY_PORT": "8274"})
    assert call(" k1abc-7 ") == Result(True, "", "")
    assert P.in_effect(desk.paths, "varanny.env")["VARANNY_CALL"] == "K1ABC-7"
    before = desk.file("varanny.env").read_bytes()
    use, form = "use letters and digits, and an optional -1 to -15", "3 to 7 letters and digits, and an optional -1 to -15"
    for wrong, why in (("N0CALL", "N0CALL is not a callsign"), ("n0call-1", "N0CALL is not a callsign"),
                       ("ABC", "not a callsign: it needs a letter and a digit"),
                       ("123", "not a callsign: it needs a letter and a digit"),
                       ("K1ABC-16", f"not a callsign: {form}"), ("K1", f"not a callsign: {form}"),
                       ("K1ABC-", f"not a callsign: {form}"), ("K1ABC\n", f"not a callsign: {use}"),
                       ("K1 ABC", f"not a callsign: {use}"), ("K1\u00dfA", f"not a callsign: {use}")):
        result = call(wrong)
        assert type(result) is Refused and result.err == f"varanny-save: {why}", wrong
    assert desk.file("varanny.env").read_bytes() == before
    assert call("").ok
    settings = P.in_effect(desk.paths, "varanny.env")
    assert settings["VARANNY_CALL"] == "" and settings["VARANNY_PORT"] == "8274"
    assert desk.log() == []


def test_a_callsign_restarts_varanny_only(desk):
    desk.on("tci")
    desk.forget()
    assert desk.station.varanny_save_call("K1ABC").ok
    assert desk.log() == []
    desk.on("varanny")
    waiting = desk.paths.run / "varanny" / "waiting"
    waiting.write_text("callsign\n")
    desk.forget()
    assert desk.station.varanny_save_call("K1ABC-7").ok
    # What it waited for before is not shown as what it waits for now.
    assert not waiting.exists()
    served(desk.shack, "varanny-run")
    assert desk.log() == ["varanny-run ended", "varanny-run rx", "varanny-precheck", "varanny-run"]


def test_a_callsign_that_cannot_be_written(desk):
    desk.file("varanny.env").unlink(missing_ok=True)
    desk.file("varanny.env").mkdir()
    assert desk.station.varanny_save_call("K1ABC") == Result(
        False, "", f"tci: could not write {desk.file('varanny.env')}")


def test_files_are_0600(desk):
    desk.finds()
    desk.on("tci")
    assert desk.station.radio_detect().ok
    assert desk.station.varanny_save_call("K1ABC").ok
    for name in ("radio.json", "varanny.env", "mode"):
        assert desk.file(name).stat().st_mode & 0o777 == 0o600, name


def test_the_words_are_the_cards():
    """Each text of the station that can reach a page stands in the card's
    source, but for the names a shell variable has there."""
    texts = {
        station.BUSY % "set-mode": "set-mode.sh",
        station.BUSY % "varanny-save": "varanny-save.sh",
        (station.BUSY % "radio").removeprefix("radio: "): "radio.sh",
        station.NO_LOCK.removeprefix("radio: ") % "$LINK705_RUN": "radio.sh",
        station.CANNOT_START % "the TCI server": "set-mode.sh",
        station.CANNOT_START % "Varanny": "set-mode.sh",
        station.NOT_CHECKED.removeprefix("radio: ") % ("$rc", "$why"): "radio.sh",
        station.NOT_STOPPED.removeprefix("radio: ") % "$u": "radio.sh",
        station.DETECTOR_FAILED.removeprefix("radio: ") % "$rc": "radio.sh",
        station.NOT_SAVED.removeprefix("radio: ") % "$rc": "radio.sh",
        station.NOT_WRITTEN % "$f": "tci-lib.sh",
        station.CALL_CHARACTERS: "varanny-save.sh",
        station.CALL_FORM: "varanny-save.sh",
        station.CALL_MIX: "varanny-save.sh",
        station.CALL_NONE: "varanny-save.sh",
    }
    for text, name in texts.items():
        assert text in (ROOT / "deploy" / "helpers" / name).read_text(), text
    assert 'say() { echo "radio: $1" >&2; }' in (ROOT / "deploy/helpers/radio.sh").read_text()
    assert 'refuse() { echo "varanny-save: $1" >&2; exit 2; }' in (
        ROOT / "deploy/helpers/varanny-save.sh").read_text()
    assert state.NOT_RUN % ("{name}", "") == "{name}: cannot be run: "
    assert '{name}: cannot be run: {' in (ROOT / "web/link705web/card.py").read_text()
