"""Tests for deploy/helpers/card-state.py: the state report the web pages read.

Each test runs the script as a subprocess in a stand-in root, with small shell
fakes for findmnt, systemctl, journalctl, nmcli and hostname first on PATH.
Nothing here touches a real serial port, a real network or this machine's
state.
"""
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "deploy" / "helpers" / "card-state.py"

AP_UUID = "1f70507a-0705-4a05-8705-a00000000705"
HOME_UUID = "11111111-2222-3333-4444-555555555555"
CAT_ID = ("/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
          "709d3b5fcc29f111ba05a67efa551895-if00-port0")
GPS_ID = ("/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
          "d2bb464dc629f111bd0bb37efa551895-if00-port0")
TEENSY_ID = "/dev/serial/by-id/usb-Teensyduino_USB_Serial_19768960-if00"

FAKES = {
    "findmnt": 'echo "findmnt $*" >> "$D/calls"\ncat "$D/findmnt.out" 2>/dev/null || echo rw,relatime\n',
    "hostname": ('echo "hostname $*" >> "$D/calls"\n'
                 'if [ "$1" = "-I" ]; then cat "$D/hostname-I" 2>/dev/null; else echo link705; fi\n'),
    # "show -p ... <unit>" answers from active.<unit>, sub.<unit>,
    # restarts.<unit> and entered.<unit> (microseconds), as systemctl does for
    # a unit it does not know when they are missing.
    "systemctl": ('echo "systemctl $*" >> "$D/calls"\n'
                  'if [ "$1" = is-active ]; then cat "$D/active.$2" 2>/dev/null || echo inactive; fi\n'
                  'if [ "$1" = show ]; then\n'
                  '  for u; do :; done\n'
                  '  echo "ActiveState=$(cat "$D/active.$u" 2>/dev/null || echo inactive)"\n'
                  '  echo "SubState=$(cat "$D/sub.$u" 2>/dev/null || echo dead)"\n'
                  '  echo "NRestarts=$(cat "$D/restarts.$u" 2>/dev/null || echo 0)"\n'
                  '  echo "ActiveEnterTimestampMonotonic=$(cat "$D/entered.$u" 2>/dev/null || echo 0)"\n'
                  'fi\n'),
    "journalctl": 'echo "journalctl $*" >> "$D/calls"\ncat "$D/journal" 2>/dev/null\n',
    # avahi's name: busctl answers what busctl.out holds (exit 1 without it),
    # after busctl.sleep seconds if that is there.
    "busctl": ('echo "busctl $*" >> "$D/calls"\n'
               '[ -e "$D/busctl.sleep" ] && sleep "$(cat "$D/busctl.sleep")"\n'
               'cat "$D/busctl.out" 2>/dev/null || exit 1\n'),
    "nmcli": ('echo "nmcli $*" >> "$D/calls"\n'
              'esc() { sed -e \'s/\\\\/\\\\\\\\/g\' -e \'s/:/\\\\:/g\'; }\n'
              'case "$*" in\n'
              '  "-t -f TYPE,UUID connection show") cat "$D/nm.conns" 2>/dev/null ;;\n'
              '  "-g 802-11-wireless.ssid connection show uuid "*) esc < "$D/nm.ssid.$6" 2>/dev/null ;;\n'
              '  "-t -f DEVICE,STATE,CON-UUID device") cat "$D/nm.devices" 2>/dev/null ;;\n'
              '  "-t -f SSID device wifi list --rescan no") esc < "$D/nm.wifi" 2>/dev/null ;;\n'
              'esac\n'),
}


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


class Card:
    """A stand-in root plus a directory of fakes."""

    def __init__(self, tmp):
        self.tmp = tmp
        self.root = tmp / "root"
        self.run_dir = tmp / "run"
        self.fakes = tmp / "fakes"
        self.dev = tmp / "dev"
        self.root.mkdir()
        self.run_dir.mkdir()
        self.fakes.mkdir()
        for name, body in FAKES.items():
            self.fake(name, body)
        self.by_id = self.dev / "by-id"
        self.by_path = self.dev / "by-path"
        self.by_id.mkdir(parents=True)
        self.by_path.mkdir(parents=True)
        write(self.root / "usr/local/share/link705/radios/tx500mp.model",
              (REPO / "deploy/radios/tx500mp.model").read_text())
        write(self.root / "etc/link705/config.json", json.dumps({
            "radio_model": "tx500mp", "cat_device": "", "cat_baud": 9600, "gps_device": "",
            "username": "SECRET-USER", "password": "SECRET-PASS"}))
        self.lib = tmp / "lib"
        self.lib.mkdir()
        # The real radio-config: it opens no port and reads only this root.
        self.script("radio-config", 'exec "%s" -I "%s" "$@"\n'
                    % (sys.executable, REPO / "deploy/helpers/radio-config.py"))
        self.set_ap("Link-705", "abcdefgh")

    def fake(self, name, body):
        p = self.fakes / name
        p.write_text("#!/bin/sh\nD=%s\n%s" % (self.fakes, body))
        p.chmod(0o755)

    def script(self, name, body):
        """A helper in the card's helper directory (LINK705_LIB)."""
        write(self.lib / name, "#!/bin/sh\n" + body).chmod(0o755)

    def saved_radio(self, **kw):
        """radio.json, the TX-500MP on the hat's Radio B unless kw say otherwise,
        with the hat's sound card there."""
        cards = self.root / "proc/asound"
        (cards / "card1").mkdir(parents=True, exist_ok=True)
        if not (cards / "DigirigZero").is_symlink():
            (cards / "DigirigZero").symlink_to("card1")
        radio = dict(SAVED, **kw)
        write(self.root / "etc/link705/radio.json", json.dumps(radio))
        return radio

    def state(self, name, text):
        (self.fakes / name).write_text(text)

    def set_ap(self, name, psk):
        ssid = "".join("%d;" % b for b in name.encode())
        psk = psk.replace("\\", "\\\\").replace(" ", "\\s")
        write(self.root / "etc/NetworkManager/system-connections/link705-ap.nmconnection",
              "[connection]\nid=link705-ap\nuuid=%s\n\n[wifi]\nmode=ap\nssid=%s\n\n"
              "[wifi-security]\nkey-mgmt=wpa-psk\npsk=%s\n" % (AP_UUID, ssid, psk))

    def config(self, **kw):
        p = self.root / "etc/link705/config.json"
        d = json.loads(p.read_text())
        d.update(kw)
        p.write_text(json.dumps(d))

    def port(self, directory, name, device):
        (self.dev / device).touch()
        link = directory / name
        os.symlink(os.path.relpath(self.dev / device, directory), link)
        return str(link)

    def calls(self):
        p = self.fakes / "calls"
        return p.read_text().splitlines() if p.exists() else []

    def run(self, *args, path=None, timeout=60, monotonic=None, env=None):
        r = self.run_raw(*args, path=path, timeout=timeout, monotonic=monotonic, more=env)
        assert r.returncode == 0, r.stderr
        assert r.stderr == ""
        return json.loads(r.stdout)

    def run_raw(self, *args, path=None, timeout=60, monotonic=None, more=None):
        """The run itself (subprocess.CompletedProcess, text), unchecked. more:
        further settings of its environment."""
        env = {
            "PATH": path if path is not None else "%s:/usr/bin:/bin" % self.fakes,
            "LINK705_ROOT": str(self.root),
            "LINK705_RUN": str(self.run_dir),
            "LINK705_LIB": str(self.lib),
            "LINK705_SERIAL_DIRS": "%s %s" % (self.by_id, self.by_path),
        }
        if monotonic is not None:
            env["LINK705_MONOTONIC"] = str(monotonic)
        env.update(more or {})
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=env, capture_output=True,
                              text=True, timeout=timeout)


@pytest.fixture
def card(tmp_path):
    return Card(tmp_path)


SAVED = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1",
         "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}
TOP = {"card", "hosts", "radio", "models", "ports", "modes", "bridge", "qft8", "network",
       "default_login", "default_login_user", "ssh", "tailscale", "tci", "tcibridge", "varanny", "hamlib", "gps",
       "timeserver", "update", "radio_tab", "rig_status"}
SHAPE = {
    "radio": {"model", "cat_device", "cat_baud", "gps_device", "check"},
    "modes": {"bridge", "emulator", "tci", "varanny", "hamlib", "bridge_error", "emulator_error", "tci_error",
              "varanny_error", "hamlib_error"},
    "tci": {"name", "cat_device", "cat_baud", "chosen", "place"},
    "radio_tab": {"saved", "ports", "sounds", "problem"},
    "rig_status": {"text", "word", "name", "service"},
    "varanny": {"call", "modem", "port", "vara_port", "rig_port", "ui_port", "installed", "waiting", "radio"},
    "hamlib": {"installed", "version", "port", "bind", "tailscale", "max_tx", "radio"},
    "bridge": {"name", "name_own", "name_set", "has_password", "tx_volume"},
    "qft8": {"installed", "fetch", "fetch_reason", "version", "previous", "tested", "latest",
             "latest_age", "unpacked", "fetch_bytes", "fetch_total", "present"},
    "update": {"version", "latest", "tag", "has_file", "latest_age", "notes", "newer", "installer_card",
               "fetch", "fetch_reason", "fetch_bytes", "fetch_total", "pending", "switch", "betas"},
    "network": {"on", "name", "mode", "ap_name", "ap_password", "ap_default_password", "saved", "nearby", "mdns"},
    "ssh": {"offered", "user", "on", "generated"},
    "tailscale": {"switch", "installed", "version", "tested", "latest", "latest_age", "fetch",
                  "fetch_reason", "fetch_bytes", "fetch_total", "joined", "state", "auth_url",
                  "network", "name", "address", "in_force", "bridge_bind", "ssh_only", "qft8_binds",
                  "join_reason", "key_expiry", "dns_name", "web_only"},
    "gps": {"switch", "answered", "sources", "best", "grid", "lat", "lon", "port", "boot_ready", "radio_ports"},
    "timeserver": {"switch", "tracking"},
}


def check_shape(s):
    assert set(s) == TOP
    for k, keys in SHAPE.items():
        assert set(s[k]) == keys, k


def test_shape(card):
    s = card.run()
    check_shape(s)
    assert s["models"][0] == {
        "id": "tx500mp", "name": "Lab599 TX-500MP", "default_baud": 9600, "bauds": [9600],
        "qft8_radio_type": "Lab599 TX-500MP",
        "notes": ["In qFT8, choose the radio type Lab599 TX-500MP: it selects DIG on the radio itself.",
                  "Never select a CW mode in qFT8. The radio transmits continuously in CW and CW-R."],
        "tci_driver": "lab599", "emulator": True, "usb_name": "", "hat": True}
    # The intended name (the bridge's, here the card's own) and the system's
    # name while avahi gives none.
    assert s["hosts"] == ["link705.local"]
    # No settings file: the card's own name, link705.
    assert s["bridge"] == {"name": "link705", "name_own": "link705", "name_set": False,
                           "has_password": False, "tx_volume": None}


def test_script_is_executable_with_the_right_shebang():
    assert SCRIPT.read_text().startswith("#!/usr/bin/python3 -I\n")
    assert SCRIPT.stat().st_mode & 0o777 == 0o755


def test_readonly_and_writable(card):
    card.state("findmnt.out", "ro,noatime\n")
    assert card.run()["card"] == "ro"
    card.state("findmnt.out", "rw,noatime\n")
    assert card.run()["card"] == "rw"
    card.state("findmnt.out", "rw,errors=remount-ro\n")
    assert card.run()["card"] == "rw"
    assert "findmnt -no OPTIONS /" in card.calls()


def test_hosts(card):
    card.state("hostname-I", "10.42.0.1 192.168.1.5 \n")
    assert card.run()["hosts"] == ["link705.local", "10.42.0.1", "192.168.1.5"]


AVAHI_FQDN = ("busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server "
              "GetHostNameFqdn")


@pytest.mark.parametrize("answer, want, hosts", [
    ('s "TX-500MP.local"\n', "tx-500mp.local", ["tx-500mp.local", "192.168.1.5"]),
    ('s "link705-2.local"\n', "link705-2.local",       # a second card on one network
     ["link705-2.local", "tx-500mp.local", "192.168.1.5"]),
    ('s "TX-500MP-2.local"\n', "tx-500mp-2.local",      # avahi's answer to a name taken twice
     ["tx-500mp-2.local", "tx-500mp.local", "192.168.1.5"]),
])
def test_the_mdns_name_is_what_avahi_answers_in_lower_case(card, answer, want, hosts):
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=TX-500MP\n")
    card.state("busctl.out", answer)
    card.state("hostname-I", "192.168.1.5\n")
    s = card.run()
    assert s["network"]["mdns"] == want
    # The system's <hostname>.local is not among them: avahi no longer answers
    # it. The intended name (the bridge's) is, once, even before avahi has it.
    assert s["hosts"] == hosts
    assert AVAHI_FQDN in card.calls()


@pytest.mark.parametrize("answer", [
    's "<b>x</b>.local"\n', 's "a\nb.local"\n', 's "a b.local"\n', 's "TX-500MP"\n',
    's "TX-500MP.example"\n', 's "-x.local"\n', 's "x..local"\n', 's ".local"\n',
    's "TX-500MP.local" extra\n', 'TX-500MP.local\n', "", 's "%s.local"\n' % ("a" * 260),
])
def test_an_answer_that_is_not_a_host_name_is_none(card, answer):
    card.state("busctl.out", answer)
    s = card.run()
    assert s["network"]["mdns"] is None
    assert s["hosts"] == ["link705.local"]


def test_no_answer_from_avahi_is_none(card):
    card.state("hostname-I", "192.168.1.5\n")
    s = card.run()  # busctl exits 1
    # No name from avahi: the system's <hostname>.local may still come from a router.
    assert s["network"]["mdns"] is None and s["hosts"] == ["link705.local", "192.168.1.5"]


def test_a_slow_answer_is_none_within_three_seconds(card):
    card.state("busctl.out", 's "TX-500MP.local"\n')
    card.state("busctl.sleep", "8")
    start = time.monotonic()
    s = card.run()
    assert time.monotonic() - start < 7
    assert s["network"]["mdns"] is None


def test_ports(card):
    cat = card.port(card.by_id, Path(CAT_ID).name, "ttyUSB0")
    card.port(card.by_id, Path(GPS_ID).name, "ttyUSB1")
    card.port(card.by_id, Path(TEENSY_ID).name, "ttyACM0")
    # by-path names of the same three devices must not appear again
    card.port(card.by_path, "platform-xhci-hcd.0-usb-0:1.1:1.0-port0", "ttyUSB0")
    card.port(card.by_path, "platform-xhci-hcd.0-usb-0:1.2:1.0-port0", "ttyUSB1")
    card.port(card.by_path, "platform-xhci-hcd.0-usb-0:1.3:1.0", "ttyACM0")
    # a device that has no by-id name is listed through by-path
    other = card.port(card.by_path, "platform-xhci-hcd.0-usb-0:1.4:1.0-port0", "ttyUSB2")
    card.config(cat_device=cat)
    card.saved_radio(serial_port="/dev/serial/by-id/usb-gone-if00")
    ports = card.run()["ports"]
    paths = [p["path"] for p in ports]
    assert len(ports) == 5
    assert paths.count(other) == 1
    assert paths[-1] == "/dev/serial/by-id/usb-gone-if00"
    assert ports[-1]["present"] is False
    by_path = {p["path"]: p for p in ports}
    assert by_path[cat]["present"] is True
    assert "709d3b5f" in by_path[cat]["label"]
    assert "cc29f111" not in by_path[cat]["label"]
    assert all(len(p["label"]) <= 40 for p in ports)
    assert "19768960" in by_path[str(card.by_id / Path(TEENSY_ID).name)]["label"]


def test_a_port_without_a_serial_number_is_labelled_by_its_whole_name(card):
    # The QRP Labs QMX+ names no serial number: its last word is not one.
    qmx = card.port(card.by_id, "usb-QRP_Labs_QMX_Transceiver-if00", "ttyACM0")
    long = card.port(card.by_id, "usb-Maker_A_Very_Long_Product_Name_That_Goes_On_And_On-if00", "ttyACM1")
    by_path = {p["path"]: p["label"] for p in card.run()["ports"]}
    assert by_path[qmx] == "QRP Labs QMX Transceiver"
    assert by_path[long] == "Maker A Very Long Product Name That Goes"


def test_ports_carry_their_device(card):
    # The GPS tab compares devices: a by-id and a by-path name of one port
    # lead to the same device, which `gps devices` reports.
    a = card.port(card.by_id, "usb-A-if00-port0", "ttyUSB0")
    b = card.port(card.by_path, "platform-x-usb-0:1.4:1.0-port0", "ttyUSB1")
    card.config(cat_device="/dev/serial/by-id/usb-gone-if00")
    devices = {p["path"]: p["device"] for p in card.run()["ports"]}
    assert devices[a] == str(card.dev / "ttyUSB0") and devices[b] == str(card.dev / "ttyUSB1")
    assert devices["/dev/serial/by-id/usb-gone-if00"] == "/dev/serial/by-id/usb-gone-if00"


def test_gps_radio_ports_name_every_radio_port_and_its_device(card):
    cat = card.port(card.by_id, "usb-CAT-if00-port0", "ttyUSB0")
    qmx = card.port(card.by_id, "usb-QMX-if00", "ttyACM2")
    bridge = card.port(card.by_id, "usb-BRIDGE-if00-port0", "ttyUSB3")
    card.config(cat_device=cat)
    card.saved_radio(serial_port=qmx)
    write(card.root / "etc/link705/tci.env", "CAT_DEVICE=/dev/old\n")      # before 1.5-beta4
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_CAT_DEVICE=%s\n" % bridge)
    got = set(card.run()["gps"]["radio_ports"])
    assert {cat, qmx, bridge} <= got
    assert {str(card.dev / d) for d in ("ttyUSB0", "ttyACM2", "ttyUSB3")} <= got
    assert "/dev/old" not in got
    # with GPS off too: the tab is not there then, but the part keeps one shape
    assert card.run()["gps"]["switch"] is False


def test_an_old_gps_device_is_not_a_port_option(card):
    # config.json's gps_device is from before 1.3 (the GPS port is in gps.env
    # now): a port it names is no radio's, and is not offered as a saved one.
    card.port(card.by_id, "usb-A-if00-port0", "ttyUSB0")
    (card.dev / "ttyUSB7").touch()
    for old in ("/dev/serial/by-id/usb-gone-if00", str(card.dev / "ttyUSB7")):
        card.config(cat_device="", gps_device=old)
        assert [p["path"] for p in card.run()["ports"]] == [str(card.by_id / "usb-A-if00-port0")], old


def test_saved_port_that_is_listed_is_not_repeated(card):
    cat = card.port(card.by_id, Path(CAT_ID).name, "ttyUSB0")
    card.config(cat_device=cat, gps_device=cat)
    assert [p["path"] for p in card.run()["ports"]] == [cat]


def test_failed_mode(card):
    card.state("active.qft8-bridge", "failed\n")
    card.state("active.link705d", "active\n")
    card.state("journal", "line one\nline two\n")
    s = card.run()
    assert s["modes"]["bridge"] == "failed"
    assert s["modes"]["bridge_error"] == "line one\nline two"
    assert s["modes"]["emulator"] == "active"
    assert s["modes"]["emulator_error"] == ""
    assert "journalctl -u qft8-bridge -n 5 -o cat --no-pager" in card.calls()
    assert not any("reset-failed" in c for c in card.calls())
    card.run("--clear-failed")
    assert "systemctl reset-failed qft8-bridge" in card.calls()
    assert not any("reset-failed link705d" in c for c in card.calls())


def test_mode_words(card):
    for word, sub, want in [("active", "running", "active"), ("activating", "start", "active"),
                            ("deactivating", "stop-sigterm", "active"),
                            ("activating", "auto-restart", "failed"),
                            ("inactive", "dead", "inactive"), ("", "", "inactive"),
                            ("failed", "failed", "failed")]:
        card.state("active.qft8-bridge", word + "\n")
        card.state("sub.qft8-bridge", sub + "\n")
        assert card.run()["modes"]["bridge"] == want, (word, sub)
    assert ("systemctl show -p ActiveState -p SubState -p NRestarts -p ActiveEnterTimestampMonotonic "
            "qft8-bridge") in card.calls()


def test_a_bridge_waiting_to_restart_is_failed_and_not_reset(card):
    # Restart=always: a bridge that dies every 30 seconds is activating, auto-restart.
    card.state("active.qft8-bridge", "activating\n")
    card.state("sub.qft8-bridge", "auto-restart\n")
    card.state("journal", "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100\n")
    s = card.run("--clear-failed")
    assert s["modes"]["bridge"] == "failed"
    assert s["modes"]["bridge_error"] == "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100"
    assert not any("reset-failed" in c for c in card.calls())


# A bridge that keeps restarting is active for most of each cycle (the
# launcher exits about 30 seconds in, RestartSec=2): it is failed whenever it
# has restarted by itself and its present run is under 120 seconds old.

def restarting(card, restarts, entered):
    card.state("active.qft8-bridge", "active\n")
    card.state("sub.qft8-bridge", "running\n")
    card.state("restarts.qft8-bridge", "%s\n" % restarts)
    card.state("entered.qft8-bridge", "%s\n" % entered)
    card.state("journal", "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100\n")


def test_a_bridge_that_restarted_lately_is_failed_and_not_reset(card):
    restarting(card, 3, 5000 * 1000000)
    s = card.run("--clear-failed", monotonic=5010)
    assert s["modes"]["bridge"] == "failed"
    assert s["modes"]["bridge_error"] == "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100"
    assert not any("reset-failed" in c for c in card.calls())


def test_a_restarted_bridge_that_has_run_120_seconds_is_active(card):
    restarting(card, 3, 5000 * 1000000)
    for now in (5200, 5120):
        s = card.run("--clear-failed", monotonic=now)
        assert (s["modes"]["bridge"], s["modes"]["bridge_error"]) == ("active", ""), now
    assert not any("journalctl" in c for c in card.calls())


def test_a_restarted_bridge_that_is_starting_is_failed_whatever_its_age(card):
    # Its start-pre phase (the return to receive waits out its reply timeout).
    for entered in (5000 * 1000000, 0, "soon"):
        restarting(card, 3, entered)
        card.state("active.qft8-bridge", "activating\n")
        card.state("sub.qft8-bridge", "start-pre\n")
        s = card.run("--clear-failed", monotonic=9000)
        assert s["modes"]["bridge"] == "failed", entered
        assert s["modes"]["bridge_error"] == "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100"
    assert not any("reset-failed" in c for c in card.calls())


def test_a_bridge_starting_by_hand_is_active(card):
    restarting(card, 0, 0)
    card.state("active.qft8-bridge", "activating\n")
    card.state("sub.qft8-bridge", "start-pre\n")
    assert card.run(monotonic=9000)["modes"]["bridge"] == "active"


def test_a_bridge_started_by_hand_is_active(card):
    restarting(card, 0, 5000 * 1000000)
    assert card.run(monotonic=5010)["modes"]["bridge"] == "active"


@pytest.mark.parametrize("restarts, entered", [
    ("many", 5000 * 1000000), ("", 5000 * 1000000), ("-1", 5000 * 1000000),
    (3, "soon"), (3, ""), (3, "5e9"), ("\u00b3", 5000 * 1000000)])
def test_garbage_restart_values_leave_the_bridge_active(card, restarts, entered):
    restarting(card, restarts, entered)
    assert card.run(monotonic=5010)["modes"]["bridge"] == "active"


def test_the_restart_rule_applies_to_the_emulator_too_and_uses_the_real_clock(card):
    card.state("active.link705d", "active\n")
    card.state("restarts.link705d", "1\n")
    card.state("entered.link705d", "%d\n" % int(time.monotonic() * 1000000))
    assert card.run()["modes"]["emulator"] == "failed"


def test_fetch_states(card):
    status = card.run_dir / "qft8-fetch.status"
    assert card.run()["qft8"]["fetch"] == ""
    status.write_text("failed: checksum of x does not match\n")
    q = card.run()["qft8"]
    assert (q["fetch"], q["fetch_reason"]) == ("failed", "checksum of x does not match")
    for word in ("waiting", "done"):
        status.write_text(word + "\n")
        q = card.run()["qft8"]
        assert (q["fetch"], q["fetch_reason"]) == (word, "")


def test_fetch_killed_run_is_reported_failed(card):
    status = card.run_dir / "qft8-fetch.status"
    status.write_text("downloading\n")
    card.state("active.link705-qft8-fetch.service", "inactive\n")
    q = card.run()["qft8"]
    assert (q["fetch"], q["fetch_reason"]) == ("failed", "interrupted")
    card.state("active.link705-qft8-fetch.service", "activating\n")
    assert card.run()["qft8"]["fetch"] == "downloading"
    card.state("active.link705-qft8-fetch.service", "active\n")
    assert card.run()["qft8"]["fetch"] == "downloading"
    # a finished state is believed whatever the unit says
    status.write_text("done\n")
    card.state("active.link705-qft8-fetch.service", "inactive\n")
    assert card.run()["qft8"]["fetch"] == "done"


def test_removing_is_believed_whatever_the_fetch_unit_says(card):
    # the removal runs as its own unit, not as the fetch unit.
    (card.run_dir / "qft8-fetch.status").write_text("removing\n")
    card.state("active.link705-qft8-fetch.service", "inactive\n")
    q = card.run()["qft8"]
    assert (q["fetch"], q["fetch_reason"]) == ("removing", "")


def test_present_means_something_remove_would_take_away(card):
    """The same test as qft8-fetch remove's: current (even dangling), a
    version directory or *.new in /opt/qft8, or anything in qFT8's .cache or
    the staging directory (or either a link)."""
    def present():
        return card.run()["qft8"]["present"]
    assert present() is False
    (card.root / "var/lib/qft8/.cache").mkdir(parents=True)
    (card.root / "var/lib/link705/staging").mkdir(parents=True)
    (card.root / "opt/qft8").mkdir(parents=True)
    (card.root / "var/lib/qft8/.qft8-bridge").mkdir(parents=True)
    write(card.root / "var/lib/qft8/.qft8-bridge/password", "x\n")
    assert present() is False                       # empty places, and the password only
    for make, undo in [
        (lambda: os.symlink("/nowhere/qFT8", card.root / "opt/qft8/current"),
         lambda: os.unlink(card.root / "opt/qft8/current")),
        (lambda: (card.root / "opt/qft8/qFT8-v3.39-linux-arm64").mkdir(),
         lambda: (card.root / "opt/qft8/qFT8-v3.39-linux-arm64").rmdir()),
        (lambda: (card.root / "opt/qft8/qFT8-v3.40-linux-arm64.new").mkdir(),
         lambda: (card.root / "opt/qft8/qFT8-v3.40-linux-arm64.new").rmdir()),
        (lambda: write(card.root / "var/lib/qft8/.cache/.hidden", "x"),
         lambda: os.unlink(card.root / "var/lib/qft8/.cache/.hidden")),
        (lambda: write(card.root / "var/lib/link705/staging/qFT8-v3.40-linux-arm64.tar.gz", "x"),
         lambda: os.unlink(card.root / "var/lib/link705/staging/qFT8-v3.40-linux-arm64.tar.gz")),
    ]:
        make()
        assert present() is True
        undo()
        assert present() is False
    (card.root / "var/lib/qft8/.cache").rmdir()
    os.symlink(str(card.tmp), str(card.root / "var/lib/qft8/.cache"))
    assert present() is True


ARCHIVE = "qFT8-v3.40-linux-arm64.tar.gz"


def test_fetch_bytes_is_the_size_of_the_one_archive_in_staging(card):
    staging = card.root / "var/lib/link705/staging"
    assert card.run()["qft8"]["fetch_bytes"] is None              # no staging directory
    staging.mkdir(parents=True)
    assert card.run()["qft8"]["fetch_bytes"] is None              # nothing in it
    write(staging / "qFT8-v3.40-SHA256SUMS.txt", "x" * 99)
    assert card.run()["qft8"]["fetch_bytes"] is None              # only the checksum list
    write(staging / ARCHIVE, "x" * 1234)
    assert card.run()["qft8"]["fetch_bytes"] == 1234
    (staging / ARCHIVE).write_text("")
    assert card.run()["qft8"]["fetch_bytes"] == 0                 # just started
    write(staging / "qFT8-v3.41-linux-arm64.tar.gz", "y")
    assert card.run()["qft8"]["fetch_bytes"] is None              # two archives


@pytest.mark.parametrize("kind", ["link", "directory"])
def test_fetch_bytes_of_an_archive_that_is_not_a_plain_file_is_null(card, kind):
    staging = card.root / "var/lib/link705/staging"
    staging.mkdir(parents=True)
    if kind == "link":
        target = write(card.tmp / "big", "x" * 5000)
        os.symlink(str(target), str(staging / ARCHIVE))
    else:
        (staging / ARCHIVE).mkdir()
    assert card.run()["qft8"]["fetch_bytes"] is None


@pytest.mark.parametrize("text, want", [
    (None, None), ("101000000\n", 101000000), ("7", 7), ("9999999999\n", 9999999999),
    ("0\n", None), ("12345678901\n", None), ("abc\n", None), ("", None), (" 12\n", None),
    ("12 \n", None), ("-5\n", None), ("1e6\n", None), ("12\n34\n", None), ("\u0661\u0662\n", None),
])
def test_fetch_total_comes_from_the_size_file(card, text, want):
    if text is not None:
        (card.run_dir / "qft8-fetch.size").write_text(text)
    assert card.run()["qft8"]["fetch_total"] == want


def test_fetch_total_through_a_link_or_of_a_directory_is_null(card):
    target = write(card.tmp / "size", "500\n")
    os.symlink(str(target), str(card.run_dir / "qft8-fetch.size"))
    assert card.run()["qft8"]["fetch_total"] is None
    os.unlink(str(card.run_dir / "qft8-fetch.size"))
    (card.run_dir / "qft8-fetch.size").mkdir()
    assert card.run()["qft8"]["fetch_total"] is None


def test_qft8_installed(card):
    assert card.run()["qft8"]["installed"] is False
    exe = write(card.root / "opt/qft8/current/qFT8", "x")
    write(card.root / "var/lib/qft8/.qft8-bridge/password", "NEWPASS1\n")
    assert card.run()["qft8"]["installed"] is False
    exe.chmod(0o755)
    assert card.run()["qft8"]["installed"] is True


def test_qft8_without_its_password_file_is_not_installed(card):
    # A first run that failed leaves the program but no password file.
    write(card.root / "opt/qft8/current/qFT8", "x").chmod(0o755)
    assert card.run()["qft8"]["installed"] is False
    pw = card.root / "var/lib/qft8/.qft8-bridge/password"
    pw.parent.mkdir(parents=True)
    os.symlink("/etc/passwd", pw)
    assert card.run()["qft8"]["installed"] is False
    pw.unlink()
    pw.mkdir()
    assert card.run()["qft8"]["installed"] is False


def version_dir(card, version, exes=("qFT8",)):
    """A version directory as install-qft8 makes it: the program in qFT8/."""
    d = card.root / "opt/qft8" / ("qFT8-v%s-linux-arm64" % version)
    for rel in exes:
        write(d / rel / "qFT8", "x").chmod(0o755)
    d.mkdir(parents=True, exist_ok=True)
    return d


def point_current(card, target):
    link = card.root / "opt/qft8/current"
    link.parent.mkdir(parents=True, exist_ok=True)
    if link.is_symlink():
        link.unlink()
    os.symlink(target, link)


def test_qft8_version_comes_from_the_link(card):
    q = card.run()["qft8"]
    assert (q["version"], q["previous"]) == ("", "")
    d = version_dir(card, "3.39")
    point_current(card, str(d / "qFT8"))
    assert card.run()["qft8"]["version"] == "3.39"
    point_current(card, "qFT8-v3.40.1-linux-arm64/qFT8")
    assert card.run()["qft8"]["version"] == "3.40.1"
    for target in ("/opt/qft8/elsewhere/qFT8", "/opt/qft8/qFT8-vlatest-linux-arm64/qFT8",
                   "/opt/qft8/qFT8-v3.12345-linux-arm64/qFT8", "/opt/qft8/qFT8-v1.2.3.4.5-linux-arm64",
                   "/opt/qft8/qFT8-v3.39;x-linux-arm64/qFT8", "/opt/qft8/qFT8-v3.39-linux-arm64\nx/qFT8"):
        point_current(card, target)
        assert card.run()["qft8"]["version"] == "", target


def test_qft8_previous_is_the_other_version_directory_with_one_program(card):
    d = version_dir(card, "3.40")
    point_current(card, str(d / "qFT8"))
    assert card.run()["qft8"]["previous"] == ""
    version_dir(card, "3.39", exes=())                  # no program
    version_dir(card, "3.38", exes=("a", "b"))          # two programs
    version_dir(card, "latest")                         # not a version
    os.symlink(str(version_dir(card, "3.37")), card.root / "opt/qft8/qFT8-v3.36-linux-arm64")  # a link
    assert card.run()["qft8"]["previous"] == "3.37"
    version_dir(card, "3.39")
    assert card.run()["qft8"]["previous"] == "3.39"
    point_current(card, str(card.root / "opt/qft8/qFT8-v3.39-linux-arm64/qFT8"))
    q = card.run()["qft8"]
    assert (q["version"], q["previous"]) == ("3.39", "3.40")


def test_qft8_unpacked(card):
    """unpacked is False only for an installed qFT8 of a known version that has
    no copy of itself unpacked (a power cut during an update's first run)."""
    assert card.run()["qft8"]["unpacked"] is True                 # not installed
    d = version_dir(card, "3.40")
    point_current(card, str(d / "qFT8"))
    write(card.root / "var/lib/qft8/.qft8-bridge/password", "NEWPASS1\n")
    q = card.run()["qft8"]
    assert (q["installed"], q["version"], q["unpacked"]) == (True, "3.40", False)
    cache = card.root / "var/lib/qft8/.cache/qft8"
    write(cache / "v3.4-0123456789abcdef-aarch64" / ".extracted_ok", "")   # another version
    write(cache / "v3.40-0123456789abcdef-aarch64" / "lib" / "x", "")      # cut short
    assert card.run()["qft8"]["unpacked"] is False
    write(cache / "v3.40-0123456789abcdef-aarch64" / ".extracted_ok", "")
    assert card.run()["qft8"]["unpacked"] is True
    (cache / "v3.40-0123456789abcdef-aarch64" / ".extracted_ok").unlink()
    point_current(card, "elsewhere")                                     # version unknown
    write(card.root / "opt/qft8/elsewhere/qFT8", "x").chmod(0o755)
    q = card.run()["qft8"]
    assert (q["installed"], q["version"], q["unpacked"]) == (True, "", True)


def test_qft8_tested_version(card):
    pin = write(card.root / "usr/local/share/link705/qft8.version", "3.39\n")
    assert card.run()["qft8"]["tested"] == "3.39"
    for text in ("3.39; rm -rf /\n", "", "v3.39\n", "3.39 \n"):
        pin.write_text(text)
        assert card.run()["qft8"]["tested"] == "", text


def test_qft8_latest_and_its_age(card):
    q = card.run()["qft8"]
    assert (q["latest"], q["latest_age"]) == ("", None)
    f = card.run_dir / "qft8-latest"
    f.write_text("3.40\n")
    t = time.time() - 120
    os.utime(f, (t, t))
    q = card.run()["qft8"]
    assert q["latest"] == "3.40"
    assert isinstance(q["latest_age"], int) and 118 <= q["latest_age"] <= 125
    f.write_text("")
    q = card.run()["qft8"]
    assert q["latest"] == "" and isinstance(q["latest_age"], int) and q["latest_age"] <= 5
    for text in ("3.40; rm -rf /\n", "<script>alert(1)</script>\n", "3.40/../x\n", "1.2.3.4.5\n"):
        f.write_text(text)
        assert card.run()["qft8"]["latest"] == "", text


def test_qft8_fallback_when_its_part_fails(card):
    code = ("import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('card_state', sys.argv[1])\n"
            "m = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(m)\n"
            "def broken():\n"
            "    raise RuntimeError('broken')\n"
            "m.qft8 = broken\n"
            "m.main()\n")
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir),
           "LINK705_SERIAL_DIRS": "%s %s" % (card.by_id, card.by_path)}
    # -B: no __pycache__ beside the helper, which the installer would refuse.
    r = subprocess.run([sys.executable, "-B", "-c", code, str(SCRIPT)], env=env, capture_output=True,
                       text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    s = json.loads(r.stdout)
    check_shape(s)
    assert s["qft8"] == {"installed": False, "fetch": "", "fetch_reason": "", "version": "",
                         "previous": "", "tested": "", "latest": "", "latest_age": None,
                         "unpacked": True, "fetch_bytes": None, "fetch_total": None, "present": False}


def test_bridge_name_and_password(card):
    write(card.root / "etc/link705/qft8-bridge.env",
          "QFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=My Bridge=2\n")
    pw = write(card.root / "var/lib/qft8/.qft8-bridge/password", "hunter2-secret\n")
    s = card.run()
    assert s["bridge"] == {"name": "My Bridge=2", "name_own": "link705", "name_set": True,
                           "has_password": True, "tx_volume": 10}
    assert "hunter2-secret" not in json.dumps(s)
    pw.unlink()
    os.symlink("/etc/passwd", pw)
    assert card.run()["bridge"]["has_password"] is False


@pytest.mark.parametrize("lines, want", [
    ("QFT8_TX_VOLUME=70\n", 70),
    ("QFT8_TX_VOLUME=1\n", 1),
    ("QFT8_TX_VOLUME=100", 100),
    ("QFT8_TX_VOLUME=40\nQFT8_TX_VOLUME=55\n", 55),
    ("# QFT8_TX_VOLUME=40\nQFT8_TX_VOLUME=55\n", 55),
    ("QFT8_TX_VOLUME=55\n# QFT8_TX_VOLUME=40\n", 55),
    ("QFT8_TX_VOLUME=\n", None),
    ("QFT8_TX_VOLUME=0\n", None),
    ("QFT8_TX_VOLUME=101\n", None),
    ("QFT8_TX_VOLUME=70%\n", None),
    ("QFT8_TX_VOLUME=070\n", None),
    ("QFT8_TX_VOLUME= 70\n", None),
    ("QFT8_BRIDGE_NAME=x\n", None),
])
def test_bridge_tx_volume(card, lines, want):
    """qFT8's own transmit level, for the Sound page: the last line of the
    key counts, as for the bridge; a value qFT8 would refuse is none."""
    write(card.root / "etc/link705/qft8-bridge.env", lines)
    assert card.run()["bridge"]["tx_volume"] == want


def test_network_ap_and_client(card):
    card.state("nm.conns", "802-11-wireless:%s\n802-11-wireless:%s\n802-3-ethernet:99999999-0000-0000-0000-000000000000\n"
               % (AP_UUID, HOME_UUID))
    card.state("nm.ssid." + HOME_UUID, "HomeWiFi\n")
    card.state("nm.wifi", "HomeWiFi\n\nOther:Net\nHomeWiFi\n")
    # nearby is the list wifi scan saved: names as they are, one per line.
    (card.run_dir / "nearby").write_text("HomeWiFi\n\nOther:Net\nHomeWiFi\n")
    card.state("nm.devices", "eth0:connected:\nwlan0:connected:%s\n" % AP_UUID)
    n = card.run()["network"]
    assert n["on"] == "ap" and n["name"] == "Link-705" and n["ap_name"] == "Link-705"
    assert n["saved"] == [{"id": HOME_UUID, "ssid": "HomeWiFi", "active": False}]
    assert n["nearby"] == ["HomeWiFi", "Other:Net"]
    card.state("nm.devices", "wlan0:connected (site only):%s\n" % HOME_UUID)
    n = card.run()["network"]
    assert n["on"] == "client" and n["name"] == "HomeWiFi"
    assert n["saved"][0]["active"] is True
    card.state("nm.devices", "wlan0:connecting:%s\n" % HOME_UUID)
    n = card.run()["network"]
    assert n["on"] == "none" and n["name"] == ""
    card.state("nm.devices", "wlan0:disconnected:\n")
    assert card.run()["network"]["on"] == "none"
    # the access point is never named by its connection name, only by uuid
    assert "link705-ap" not in " ".join(card.calls())


def test_wifi_mode_is_client_only_when_the_file_says_so(card):
    """The Wi-Fi page's switch: Access Point without the file, or with
    anything in it but the word client on its first line."""
    f = card.root / "etc/link705/wifi-mode"
    assert card.run()["network"]["mode"] == "ap"
    for text, want in (("client\n", "client"), ("client", "client"), ("ap\n", "ap"), ("", "ap"),
                       ("Client\n", "ap"), ("client \n", "ap"), ("ap\nclient\n", "ap"),
                       ("\nclient\n", "ap")):
        write(f, text)
        assert card.run()["network"]["mode"] == want, repr(text)


def test_nearby_on_its_own_network_comes_from_the_saved_scan(card):
    card.state("nm.devices", "wlan0:connected:%s\n" % AP_UUID)
    card.state("nm.wifi", "FromNmcli\n")
    (card.run_dir / "nearby").write_text(
        "Link-705\n  \nCafe\nCafe\n" + "".join("net%d\n" % i for i in range(30)))
    n = card.run()["network"]
    assert n["nearby"] == ["Cafe"] + ["net%d" % i for i in range(19)]
    assert not any("wifi list" in c for c in card.calls())
    # Without the file, NetworkManager's last scan, on its own network too.
    (card.run_dir / "nearby").unlink()
    assert card.run()["network"]["nearby"] == ["FromNmcli"]


def test_nearby_on_a_saved_network_comes_from_the_scan_file_too(card):
    card.state("nm.conns", "802-11-wireless:%s\n" % HOME_UUID)
    card.state("nm.ssid." + HOME_UUID, "HomeWiFi\n")
    card.state("nm.devices", "wlan0:connected:%s\n" % HOME_UUID)
    card.state("nm.wifi", "FromNmcli\n")
    # In wifi scan's order, names as they are (a backslash is part of a name),
    # without the card's own network, blanks or repeats.
    (card.run_dir / "nearby").write_text("Zeta\nLink-705\nAlpha\\:x\n\nZeta\nHomeWiFi\n")
    n = card.run()["network"]
    assert n["on"] == "client"
    assert n["nearby"] == ["Zeta", "Alpha\\:x", "HomeWiFi"]
    assert not any("wifi list" in c for c in card.calls())
    (card.run_dir / "nearby").unlink()
    assert card.run()["network"]["nearby"] == ["FromNmcli"]
    assert any("wifi list" in c for c in card.calls())


def test_nearby_leaves_out_the_cards_own_network(card):
    card.state("nm.devices", "wlan0:connected:%s\n" % HOME_UUID)
    card.state("nm.wifi", "Link-705\nHomeWiFi\n")
    assert card.run()["network"]["nearby"] == ["HomeWiFi"]
    (card.run_dir / "nearby").write_text("Link-705\nShack\n")
    assert card.run()["network"]["nearby"] == ["Shack"]


def test_nearby_is_capped_at_twenty(card):
    card.state("nm.wifi", "".join("net%d\n" % i for i in range(30)))
    assert card.run()["network"]["nearby"] == ["net%d" % i for i in range(20)]


def test_default_password_flag(card):
    n = card.run()["network"]
    assert (n["ap_password"], n["ap_default_password"]) == ("abcdefgh", True)
    card.set_ap("Link 7\u00e9", "new pass\\word")
    n = card.run()["network"]
    assert n["ap_name"] == "Link 7\u00e9"
    assert n["ap_password"] == "new pass\\word"
    assert n["ap_default_password"] is False


def test_no_saved_password_leaks(card):
    card.state("nm.conns", "802-11-wireless:%s\n" % HOME_UUID)
    card.state("nm.ssid." + HOME_UUID, "HomeWiFi\n")
    write(card.root / "etc/NetworkManager/system-connections/link705-0123456789ab.nmconnection",
          "[wifi]\nssid=72;\n[wifi-security]\npsk=correct horse\n")
    out = json.dumps(card.run())
    assert "correct horse" not in out
    assert "SECRET-USER" not in out and "SECRET-PASS" not in out


def test_never_initialized(card):
    r = card.run()["radio"]
    assert r["check"] == ""
    assert r["cat_device"] == ""


def test_radio_check_values(card):
    check = card.root / "etc/link705/radio-check"
    for text, want in [("answered\n", "answered"), ("no-answer\n", "no-answer"),
                       ("answered", "answered"), ("maybe\n", ""), ("answered extra\n", "")]:
        check.write_text(text)
        assert card.run()["radio"]["check"] == want, text


def test_radio_check_mismatch_with_the_bridge_settings(card):
    env = card.root / "etc/link705/qft8-bridge.env"
    (card.root / "etc/link705/radio-check").write_text("answered\n")
    card.config(cat_device="/dev/serial/by-id/usb-A", cat_baud=9600)
    write(env, "# QFT8_CAT_DEVICE=/dev/old\nQFT8_CAT_DEVICE=/dev/serial/by-id/usb-A\nQFT8_CAT_BAUD=9600\n")
    assert card.run()["radio"]["check"] == "answered"
    # A power cut between the two writes: the settings file has the new port.
    env.write_text("QFT8_CAT_DEVICE=/dev/serial/by-id/usb-B\nQFT8_CAT_BAUD=9600\n")
    assert card.run()["radio"]["check"] == "mismatch"
    env.write_text("QFT8_CAT_DEVICE=/dev/serial/by-id/usb-A\nQFT8_CAT_BAUD=4800\n")
    assert card.run()["radio"]["check"] == "mismatch"
    # The last line of a key counts, as for the bridge.
    env.write_text("QFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_DEVICE=/dev/serial/by-id/usb-A\nQFT8_CAT_BAUD=9600\n")
    assert card.run()["radio"]["check"] == "answered"
    env.unlink()
    assert card.run()["radio"]["check"] == "mismatch"


def test_no_mismatch_without_a_saved_radio_port(card):
    (card.root / "etc/link705/radio-check").write_text("no-answer\n")
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_CAT_DEVICE=/dev/serial/by-id/usb-B\nQFT8_CAT_BAUD=4800\n")
    assert card.run()["radio"]["check"] == "no-answer"


def test_radio_values_of_wrong_type_count_as_empty(card):
    card.config(radio_model=5, cat_device=None, cat_baud="fast", gps_device=["x"])
    r = card.run()["radio"]
    assert r == {"model": "", "cat_device": "", "cat_baud": 9600, "gps_device": "", "check": ""}
    card.config(radio_model="tx500mp", cat_baud=True)
    assert card.run()["radio"]["cat_baud"] == 9600
    card.config(cat_baud=4800)
    assert card.run()["radio"]["cat_baud"] == 4800


def test_tci_mode_and_its_error(card):
    card.state("active.link705-tci", "failed\n")
    card.state("journal", "tci-precheck: no radio is chosen for TCI: choose it on the Initialize page\n")
    s = card.run()
    assert s["modes"]["tci"] == "failed"
    assert s["modes"]["tci_error"] == "tci-precheck: no radio is chosen for TCI: choose it on the Initialize page"
    assert s["modes"]["bridge"] == "inactive"
    assert "journalctl -u link705-tci -n 5 -o cat --no-pager" in card.calls()
    card.run("--clear-failed")
    assert "systemctl reset-failed link705-tci" in card.calls()
    card.state("active.link705-tci", "active\n")
    assert card.run()["modes"]["tci"] == "active"


TCI_EMPTY = {"name": "", "cat_device": "", "cat_baud": None, "chosen": False, "place": "usb"}
SERVING = ("TCI_RADIO=qmx\nCAT_DRIVER=hamlib\nCAT_DEVICE=/dev/serial/by-id/usb-QMX\nCAT_BAUD=115200\n"
           "HAMLIB_MODEL=2057\nTCI_DEVICE_NAME=QRP Labs QMX+\nCAT_PTT=RIG\n")
QMX_SERVED = {"name": "QRP Labs QMX+", "cat_device": "/dev/serial/by-id/usb-QMX", "cat_baud": 115200,
              "chosen": True, "place": "usb"}


@pytest.mark.parametrize("part, serving", [("tci", "run/link705-tci/serving"),
                                           ("varanny", "run/link705-varanny/serving"),
                                           ("hamlib", "run/link705-hamlib/serving")])
def test_the_radio_served_is_the_serving_files_by_its_name(card, part, serving):
    def served():
        s = card.run()
        return s["tci"] if part == "tci" else s[part]["radio"]
    assert served() == TCI_EMPTY
    card.saved_radio()
    # Its port is not there: waited for, not served.
    assert served() == TCI_EMPTY
    write(card.root / "dev/ttySC1", "")
    # Not written yet (just switched on or saved): the saved radio, which is the one to be served.
    b = {"name": "Lab599 TX-500MP", "cat_device": "/dev/ttySC1", "cat_baud": 9600, "chosen": True,
         "place": "radio B"}
    assert served() == b
    write(card.root / serving, SERVING)
    assert served() == QMX_SERVED
    # A model no profile of the card knows is served by its name all the same.
    write(card.root / serving, SERVING.replace("TCI_RADIO=qmx", "TCI_RADIO=").replace("QRP Labs QMX+", "Icom IC-7300"))
    assert served() == dict(QMX_SERVED, name="Icom IC-7300")
    # The record of no radio served, and an empty one, are no radio: not the saved one.
    for none in ("TCI_RADIO=\nCAT_DRIVER=\nCAT_DEVICE=\nCAT_BAUD=\nTCI_DEVICE_NAME=\n", ""):
        write(card.root / serving, none)
        assert served() == TCI_EMPTY


def test_the_radio_keys_of_an_old_tci_env_are_no_radio(card):
    write(card.root / "etc/link705/tci.env", SERVING + "TCI_PIN=auto\nTCI_FOUND_HOW=kept\n")
    s = card.run()
    # No serving record and no radio.json: no served radio, and no port of a radio anywhere.
    assert s["tci"] == TCI_EMPTY and s["varanny"]["radio"] == TCI_EMPTY
    assert s["radio_tab"]["saved"] == {}
    assert s["ports"] == [] and "/dev/serial/by-id/usb-QMX" not in s["gps"]["radio_ports"]


def test_a_saved_radio_that_cannot_be_served_is_not_named_as_served(card):
    card.saved_radio(audio_device="")
    s = card.run()
    assert s["tci"] == TCI_EMPTY and s["radio_tab"]["problem"] == "no sound card is set"
    assert s["radio_tab"]["saved"]["rig_model"] == 2060


def test_a_saved_usb_radio_is_waited_for_unplugged_and_not_served_without_its_sound_card(card):
    port = "/dev/serial/by-id/usb-QRP_Labs_QMX-if00"
    card.saved_radio(rig_model=2057, serial_port=port, audio_device="Transceiver")
    s = card.run()                                  # its port and its sound card are gone
    assert s["tci"] == TCI_EMPTY and s["varanny"]["radio"] == TCI_EMPTY
    assert s["radio_tab"]["saved"]["serial_port"] == port and s["radio_tab"]["problem"] == ""
    write(card.root / port[1:], "")                 # the port alone
    s = card.run()
    assert s["tci"] == TCI_EMPTY and s["radio_tab"]["problem"] == "the sound card Transceiver is not there"


def test_tci_serving_file_that_is_not_a_plain_small_file_gives_no_radio(card):
    card.saved_radio()
    serving = card.root / "run/link705-tci/serving"
    serving.parent.mkdir(parents=True, exist_ok=True)
    target = card.root / "target"
    write(target, SERVING)
    serving.symlink_to(target)
    assert card.run()["tci"] == TCI_EMPTY
    serving.unlink()
    os.mkfifo(serving)
    assert card.run()["tci"] == TCI_EMPTY      # must not hang
    serving.unlink()
    write(serving, SERVING + "#" * 5000)
    assert card.run()["tci"] == TCI_EMPTY


def test_tci_place_of_hat_ports(card):
    for dev, place in (("/dev/ttySC0", "radio A"), ("/dev/ttySC1", "radio B"),
                       ("/dev/serial/by-id/usb-X", "usb"), ("", "usb")):
        write(card.root / "run/link705-tci/serving", "CAT_DRIVER=lab599\nCAT_DEVICE=%s\n" % dev)
        assert card.run()["tci"]["place"] == place


# The Radio tab: what radio-config choices prints.

NO_TAB = {"saved": {}, "ports": [], "sounds": [], "problem": ""}


def test_radio_tab_is_what_radio_config_prints(card):
    assert card.run()["radio_tab"] == NO_TAB
    radio = card.saved_radio()
    for n in (0, 1):
        write(card.root / ("dev/ttySC%d" % n), "")
    assert card.run()["radio_tab"] == {
        "saved": radio, "problem": "",
        "ports": [{"value": "/dev/ttySC0", "label": "/run/link705-tci/ports/Digirig_Zero-Radio_A"},
                  {"value": "/dev/ttySC1", "label": "/run/link705-tci/ports/Digirig_Zero-Radio_B"}],
        "sounds": [{"value": "DigirigZero", "label": "DigirigZero (plughw:DigirigZero,0)"}]}
    write(card.root / "etc/link705/radio.json", "not json")
    assert card.run()["radio_tab"]["saved"] == {}


# The Radio tab's "Rig Status": the word of the program that holds the radio,
# or TCIBridge's own words.

NO_RIG = {"text": "", "word": "", "name": "", "service": ""}


def test_rig_status_is_empty_while_nothing_serves_a_radio(card):
    assert card.run()["rig_status"] == NO_RIG
    # The record of no radio served (TCI is waiting for one) is none either.
    write(card.root / "run/link705-tci/serving", "TCI_RADIO=\nCAT_DRIVER=\nCAT_DEVICE=\nTCI_DEVICE_NAME=\n")
    assert card.run()["rig_status"] == NO_RIG


@pytest.mark.parametrize("service", ["tci", "varanny", "hamlib"])
def test_rig_status_is_the_word_beside_the_serving_file(card, service):
    folder = card.root / ("run/link705-%s" % service)
    write(folder / "serving", SERVING)
    served = {"text": "", "word": "", "name": "QRP Labs QMX+", "service": service}
    # Served, and its program has recorded nothing yet.
    assert card.run()["rig_status"] == served
    for word in ("connected", "disconnected"):
        write(folder / "rig-status", word + "\n")
        assert card.run()["rig_status"] == dict(served, word=word)
    # Anything but the two words is no word: another word, a long file, a link.
    for text in ("ok\n", "connected\ndisconnected\n", "connected " * 20):
        write(folder / "rig-status", text)
        assert card.run()["rig_status"] == served
    (folder / "rig-status").unlink()
    write(card.tmp / "elsewhere", "connected\n")
    (folder / "rig-status").symlink_to(card.tmp / "elsewhere")
    assert card.run()["rig_status"] == served


def test_rig_status_names_the_radio_by_printable_characters_only(card):
    write(card.root / "run/link705-tci/serving", SERVING.replace("QRP Labs QMX+", "A\x1b[31mB" + "c" * 200))
    name = card.run()["rig_status"]["name"]
    assert name == ("A[31mB" + "c" * 200)[:100]


def test_rig_status_alone_is_printed_without_running_anything(card):
    write(card.root / "run/link705-tci/serving", SERVING)
    write(card.root / "run/link705-tci/rig-status", "connected\n")
    r = card.run_raw("--rig-status", path=str(card.fakes))
    assert (r.returncode, r.stderr) == (0, "")
    assert json.loads(r.stdout) == {"rig_status": {"text": "", "word": "connected", "name": "QRP Labs QMX+",
                                                    "service": "tci"}}
    assert card.calls() == []


def test_radio_tab_skips_the_port_chosen_on_the_gps_tab(card):
    out = card.tmp / "args"
    card.script("radio-config", 'printf "%%s|" "$@" > "%s"\necho \'{"saved": {}, "ports": [], "sounds": [], "problem": ""}\'\n' % out)
    card.run()
    file = card.root / "etc/link705/radio.json"
    # The ports are labelled as TCIBridge's page lists them on a card.
    asked = "choices|%s|--root|%s|--ports-dir|/run/link705-tci/ports|" % (file, card.root)
    assert out.read_text() == asked
    write(card.root / "etc/link705/gps.env", "GPS_PORT=/dev/serial/by-id/usb-GPS-if00\n")
    card.run()
    assert out.read_text() == asked + "--skip|/dev/serial/by-id/usb-GPS-if00|"


@pytest.mark.parametrize("body", ["exit 1\n", "echo not json\n", "echo '[1]'\n", "echo '{\"saved\": []}'\n", None])
def test_radio_tab_is_empty_when_radio_config_cannot_be_run(card, body):
    if body is None:
        (card.lib / "radio-config").unlink()
    else:
        card.script("radio-config", body)
    s = card.run()
    check_shape(s)
    assert s["radio_tab"] == NO_TAB


def test_varanny_mode_and_its_error(card):
    for word, want in (("active", "active"), ("inactive", "inactive"), ("failed", "failed")):
        card.state("active.link705-varanny", word + "\n")
        card.state("journal", "varanny-run: no radio\n")
        m = card.run()["modes"]
        assert m["varanny"] == want and m["tci"] == "inactive"
        assert m["varanny_error"] == ("varanny-run: no radio" if want == "failed" else "")
    assert "journalctl -u link705-varanny -n 5 -o cat --no-pager" in card.calls()
    card.run("--clear-failed")
    assert "systemctl reset-failed link705-varanny" in card.calls()


VARANNY_EMPTY = {"call": "", "modem": "link705 HF", "port": 8273, "vara_port": 8300, "rig_port": 4532, "ui_port": 8085,
                 "installed": False, "waiting": "", "radio": TCI_EMPTY}


def varanny_env(card, text):
    write(card.root / "etc/link705/varanny.env", text)


def test_varanny_part_of_a_card_with_no_file(card):
    assert card.run()["varanny"] == VARANNY_EMPTY


def test_varanny_part_with_a_call_and_a_radio_in_serving(card):
    varanny_env(card, "# comment\nVARANNY_CALL=AC8L-7\nVARANNY_PORT=9001\nVARA_PORT=9002\n"
                      "VARANNY_RIG_PORT=9003\nXARA_UI_PORT=9004\nOTHER=1\n")
    write(card.root / "run/link705-varanny/serving",
          "TCI_RADIO=tx500mp\nCAT_DRIVER=lab599\nCAT_DEVICE=/dev/ttySC0\nCAT_BAUD=9600\n"
          "TCI_DEVICE_NAME=Lab599 TX-500MP\n")
    v = card.run()["varanny"]
    assert v["call"] == "AC8L-7" and (v["port"], v["vara_port"], v["rig_port"], v["ui_port"]) == (9001, 9002, 9003, 9004)
    assert v["radio"] == {"name": "Lab599 TX-500MP", "cat_device": "/dev/ttySC0", "cat_baud": 9600,
                          "chosen": True, "place": "radio A"}
    # Varanny's own serving file wins; TCI's is not looked at.
    write(card.root / "run/link705-tci/serving", SERVING)
    s = card.run()
    assert s["varanny"]["radio"]["name"] == "Lab599 TX-500MP" and s["tci"]["name"] == "QRP Labs QMX+"


def test_varanny_waiting_is_passed_on_only_when_it_is_a_known_word(card):
    for text, want in (("callsign\n", "callsign"), ("radio", "radio"), ("Radio\n", ""),
                       ("callsign radio\n", ""), ("other\n", ""), ("", "")):
        write(card.root / "run/link705-varanny/waiting", text)
        assert card.run()["varanny"]["waiting"] == want, text


def test_varanny_ports_that_are_not_numbers_are_the_defaults(card):
    for bad in ("", "abc", "-5", "80x", "0", "65536", "1 2", "\u0663"):
        varanny_env(card, "VARANNY_PORT=%s\nVARA_PORT=%s\nVARANNY_RIG_PORT=%s\nXARA_UI_PORT=%s\n" % (bad, bad, bad, bad))
        v = card.run()["varanny"]
        assert (v["port"], v["vara_port"], v["rig_port"], v["ui_port"]) == (8273, 8300, 4532, 8085), bad


def test_a_call_that_is_not_a_callsign_is_reported_empty(card):
    for call, want in (("AC8L", "AC8L"), ("W1AW", "W1AW"), ("AC8L-15", "AC8L-15"), ("AC8L-1", "AC8L-1"),
                       ("ac8l", ""), (" AC8L-7 ", "AC8L-7"), ("AC8L;reboot", ""), ('A"C8L', ""),
                       ("AC8L-0", ""), ("AC8L-16", ""), ("ABCDEFGH1", ""), ("ABCD", ""), ("1234", ""),
                       ("AB", ""), ("N0CALL", ""), ("N0CALL-3", ""), ("", "")):
        varanny_env(card, "VARANNY_CALL=%s\n" % call)
        assert card.run()["varanny"]["call"] == want, call


def test_varanny_modem_name(card):
    assert card.run()["varanny"]["modem"] == "link705 HF"
    for name, want in (("shack", "shack HF"), ("A-1", "A-1 HF"), ("", "link705 HF"),
                       ("my card", "link705 HF"), ("a" * 33, "link705 HF"), ("a" * 32, "a" * 32 + " HF"),
                       ("x;y", "link705 HF"), ("caf\u00e9", "link705 HF")):
        write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=ignored\nQFT8_BRIDGE_NAME=%s\n" % name)
        assert card.run()["varanny"]["modem"] == want, name


def test_varanny_installed_needs_both_programs_executable(card):
    bin_ = card.root / "usr/local/bin"
    write(bin_ / "varanny", "x")
    write(bin_ / "xara", "x")
    assert card.run()["varanny"]["installed"] is False
    (bin_ / "varanny").chmod(0o755)
    assert card.run()["varanny"]["installed"] is False
    (bin_ / "xara").chmod(0o755)
    assert card.run()["varanny"]["installed"] is True


def test_varanny_unreadable_settings_give_the_defaults(card):
    (card.root / "etc/link705").mkdir(parents=True, exist_ok=True)
    (card.root / "etc/link705/varanny.env").mkdir()
    assert card.run()["varanny"] == VARANNY_EMPTY


def test_hamlib_mode_and_its_error(card):
    for word in ("active", "inactive", "failed"):
        card.state("active.link705-hamlib", word + "\n")
        card.state("journal", "hamlib-run: rigctld ended (exit 1)\n")
        m = card.run()["modes"]
        assert m["hamlib"] == word and m["varanny"] == m["tci"] == "inactive"
        assert m["hamlib_error"] == ("hamlib-run: rigctld ended (exit 1)" if word == "failed" else "")
    assert "journalctl -u link705-hamlib -n 5 -o cat --no-pager" in card.calls()
    card.run("--clear-failed")
    assert "systemctl reset-failed link705-hamlib" in card.calls()


HAMLIB_EMPTY = {"installed": False, "version": "", "port": 4532, "bind": "", "tailscale": "", "max_tx": 180,
                "radio": TCI_EMPTY}


def hamlib_env(card, text):
    write(card.root / "etc/link705/hamlib.env", text)


def hamlib_program(card, body="echo 'rigctld Hamlib 5.0.0~git 2026-12-30T00:00:00Z SHA=abc123 64-bit'\n"):
    """A second rigctld that records being asked."""
    card.script("hamlib-stream/rigctld", 'echo "rigctld $*" >> "%s/calls"\n%s' % (card.fakes, body))


def test_hamlib_part_of_a_card_with_nothing_of_it(card):
    assert card.run()["hamlib"] == HAMLIB_EMPTY
    card.state("active.link705-hamlib", "active\n")
    assert card.run()["hamlib"] == HAMLIB_EMPTY


def test_hamlib_settings_are_read(card):
    hamlib_env(card, "# HAMLIB_PORT=1\nHAMLIB_PORT=4600\nHAMLIB_BIND=192.168.1.5\nHAMLIB_MAX_TX_SECONDS=600\n")
    assert card.run()["hamlib"] == dict(HAMLIB_EMPTY, port=4600, bind="192.168.1.5", max_tx=600)
    # As systemd and hamlib-precheck read them: spaces and one pair of quotes dropped.
    hamlib_env(card, "HAMLIB_PORT= 04600 \nHAMLIB_BIND='192.168.1.5'\nHAMLIB_MAX_TX_SECONDS=\"1\"\n")
    assert card.run()["hamlib"] == dict(HAMLIB_EMPTY, port=4600, bind="192.168.1.5", max_tx=1)


@pytest.mark.parametrize("bad", ["", "abc", "-5", "80x", "0", "65536", "1 2", "\u0663", "9" * 5000, "<b>", "\x1b[1m",
                                 "1.2.3", "::1", "01.2.3.4", "1.2.3.4 x"])
def test_hamlib_settings_that_are_none_are_the_defaults(card, bad):
    hamlib_env(card, "HAMLIB_PORT=%s\nHAMLIB_BIND=%s\nHAMLIB_MAX_TX_SECONDS=%s\n" % (bad, bad, bad))
    hamlib_program(card)
    assert card.run()["hamlib"] == dict(HAMLIB_EMPTY, installed=True)


@pytest.mark.parametrize("key, setting, default, text, want", [
    ("max_tx", "HAMLIB_MAX_TX_SECONDS", 180, text, want) for text, want in
    (("0", 180), ("1", 1), ("001", 1), ("0001", 180), ("600", 600), ("0600", 180), ("00600", 180), ("601", 180))] + [
    ("port", "HAMLIB_PORT", 4532, text, want) for text, want in
    (("0", 4532), ("1", 1), ("00001", 1), ("000001", 4532), ("65535", 65535), ("065535", 4532), ("65536", 4532))])
def test_hamlib_numbers_are_those_the_precheck_accepts(card, key, setting, default, text, want):
    hamlib_env(card, "%s=%s\n" % (setting, text))
    assert card.run()["hamlib"][key] == want
    # The precheck itself, asked the same: it refuses what gives the default here.
    hamlib_program(card)
    r = subprocess.run(["bash", str(REPO / "deploy/helpers/hamlib-precheck.sh")], capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "LINK705_LIB": str(card.lib),
                            "HAMLIB_ENV_FILE": str(card.root / "etc/link705/hamlib.env")})
    assert (r.returncode == 0) == (want != default), r.stderr


def test_hamlib_keys_with_spaces_before_them_are_found(card):
    hamlib_env(card, "  HAMLIB_PORT=4600\n\tHAMLIB_BIND=192.168.1.5\n HAMLIB_MAX_TX_SECONDS=90\n")
    assert card.run()["hamlib"] == dict(HAMLIB_EMPTY, port=4600, bind="192.168.1.5", max_tx=90)
    # The last line of a key counts, however it is written; a comment is none.
    hamlib_env(card, "HAMLIB_PORT=1\n  HAMLIB_PORT=2\nHAMLIB_PORT=3\n# HAMLIB_PORT=4\n #HAMLIB_PORT=5\n")
    assert card.run()["hamlib"]["port"] == 3
    hamlib_env(card, "HAMLIB_PORT=3\n  HAMLIB_PORT=2\n")
    assert card.run()["hamlib"]["port"] == 2


def test_hamlib_unreadable_settings_give_the_defaults(card):
    (card.root / "etc/link705/hamlib.env").mkdir()
    assert card.run()["hamlib"] == HAMLIB_EMPTY


def test_hamlib_installed_is_a_plain_executable_file(card):
    program = card.lib / "hamlib-stream/rigctld"
    hamlib_program(card)
    assert card.run()["hamlib"]["installed"] is True
    program.chmod(0o644)
    assert card.run()["hamlib"]["installed"] is False
    program.unlink()
    program.mkdir()
    assert card.run()["hamlib"]["installed"] is False
    program.rmdir()
    program.symlink_to("/bin/sh")
    assert card.run()["hamlib"]["installed"] is False


def test_hamlib_version_is_asked_only_while_the_mode_is_on_or_failed(card):
    hamlib_program(card)
    assert card.run()["hamlib"]["version"] == "" and "rigctld --version" not in card.calls()
    for n, word in enumerate(("active", "failed"), 1):
        card.state("active.link705-hamlib", word + "\n")
        assert card.run()["hamlib"]["version"] == "5.0"
        assert card.calls().count("rigctld --version") == n


@pytest.mark.parametrize("body", [
    "echo 'rigctld Hamlib 5.0.0'; exit 1\n", "exit 0\n", "echo 'rigctld 5.0'\n", "echo 'Hamlib <b>5.0'\n",
    "printf '\\377\\376\\000'\n", "echo 'Hamlib 5.0.0'; exec sleep 30\n",
    "sleep 4; echo 'rigctld Hamlib 5.0.0'\n"])
def test_hamlib_version_that_cannot_be_had_is_empty(card, body):
    hamlib_program(card, body)
    card.state("active.link705-hamlib", "active\n")
    began = time.monotonic()
    assert card.run()["hamlib"] == dict(HAMLIB_EMPTY, installed=True)
    assert time.monotonic() - began < 20


def test_hamlib_version_is_waited_for_2_seconds():
    assert "\nHAMLIB_VERSION_TIMEOUT = 2\n" in SCRIPT.read_text()


def test_hamlib_tailscale_is_the_address_rigctld_was_given(card):
    given = card.root / "run/link705-hamlib/bind"
    for text, want in (("100.64.0.5\n", "100.64.0.5"), ("100.127.255.254", "100.127.255.254"), ("", ""),
                       ("192.168.1.5\n", ""), ("100.128.0.1\n", ""), ("100.64.0.5\n100.64.0.6\n", ""),
                       ("<b>\n", ""), ("100.64.0.5" + " " * 100, "")):
        write(given, text)
        assert card.run()["hamlib"]["tailscale"] == want, text
    # An address set by hand is not Tailscale's doing, whatever it is.
    write(given, "100.64.0.5\n")
    for bind in ("100.64.0.5", "nonsense"):
        hamlib_env(card, "HAMLIB_BIND=%s\n" % bind)
        assert card.run()["hamlib"]["tailscale"] == "", bind


def test_hamlib_bind_file_that_is_not_a_plain_file_gives_no_address(card):
    given = card.root / "run/link705-hamlib/bind"
    write(card.tmp / "elsewhere", "100.64.0.5\n")
    given.parent.mkdir(parents=True)
    given.symlink_to(card.tmp / "elsewhere")
    assert card.run()["hamlib"]["tailscale"] == ""
    given.unlink()
    os.mkfifo(given)
    assert card.run()["hamlib"]["tailscale"] == ""      # must not hang


def test_models_carry_usb_name_and_hat(card):
    write(card.root / "usr/local/share/link705/radios/x.model", "NAME=X\nUSB_NAME=Foo\nHAT=yes\n")
    write(card.root / "usr/local/share/link705/radios/y.model", "NAME=Y\nHAT=no\n")
    ms = {m["id"]: m for m in card.run()["models"]}
    assert ms["x"]["usb_name"] == "Foo" and ms["x"]["hat"] is True
    assert ms["y"]["usb_name"] == "" and ms["y"]["hat"] is False


def test_the_saved_radios_port_is_listed_while_unplugged(card):
    card.saved_radio(serial_port="%s/usb-QMX-if00" % card.by_id)
    # Waiting for it: the serving file names no radio.
    write(card.root / "run/link705-tci/serving", "CAT_DRIVER=\nCAT_DEVICE=\n")
    ports = card.run()["ports"]
    assert [p["path"] for p in ports] == ["%s/usb-QMX-if00" % card.by_id]
    assert ports[0]["present"] is False


def test_models_name_their_tci_driver_and_whether_the_emulator_can_use_them(card):
    write(card.root / "usr/local/share/link705/radios/qmx.model",
          (REPO / "deploy/radios/qmx.model").read_text())
    ms = {m["id"]: m for m in card.run()["models"]}
    assert ms["qmx"]["tci_driver"] == "hamlib" and ms["qmx"]["emulator"] is False
    assert ms["tx500mp"]["tci_driver"] == "lab599" and ms["tx500mp"]["emulator"] is True


def test_models_sorted_and_parsed(card):
    write(card.root / "usr/local/share/link705/radios/abc.model",
          "NAME=Abc = radio\nDEFAULT_BAUD=19200\nBAUDS=4800 19200 x 38400\nNOTE_10=ten\nNOTE_2=two\n")
    ms = card.run()["models"]
    assert [m["id"] for m in ms] == ["abc", "tx500mp"]
    assert ms[0]["name"] == "Abc = radio"
    assert ms[0]["bauds"] == [4800, 19200, 38400]
    assert ms[0]["notes"] == ["two", "ten"]
    assert ms[0]["default_baud"] == 19200


# Robustness: a broken source gives that field its empty value, never a failure.

def test_broken_config_json(card):
    (card.root / "etc/link705/config.json").write_text("{")
    s = card.run()
    check_shape(s)
    assert s["radio"] == {"model": "", "cat_device": "", "cat_baud": 9600, "gps_device": "", "check": ""}


def test_config_json_that_is_not_an_object(card):
    (card.root / "etc/link705/config.json").write_text("[1, 2]")
    check_shape(card.run())


def test_empty_root(tmp_path):
    card = Card(tmp_path)
    shutil.rmtree(card.root)
    card.root.mkdir()
    s = card.run()
    check_shape(s)
    assert s["models"] == [] and s["network"]["ap_name"] == ""
    assert s["network"]["ap_default_password"] is False


def test_no_nmcli_on_path(card):
    (card.fakes / "nmcli").unlink()
    s = card.run()
    check_shape(s)
    n = s["network"]
    assert (n["on"], n["name"], n["saved"], n["nearby"]) == ("none", "", [], [])
    assert n["ap_name"] == "Link-705"


def test_no_tools_at_all(card):
    for name in FAKES:
        (card.fakes / name).unlink()
    s = card.run(path=str(card.fakes))
    check_shape(s)
    assert s["card"] == "rw" and s["hosts"] == ["link705.local"]
    assert s["modes"]["bridge"] == "inactive"


def test_nmcli_that_hangs_is_called_once(card):
    card.state("nm.conns", "802-11-wireless:%s\n" % HOME_UUID)
    card.fake("nmcli", 'echo "nmcli $*" >> "$D/calls"\nsleep 30\n')
    t = time.time()
    s = card.run(timeout=25)
    assert time.time() - t < 10
    check_shape(s)
    assert s["network"]["on"] == "none" and s["network"]["saved"] == []
    assert len([c for c in card.calls() if c.startswith("nmcli")]) == 1


def test_systemctl_that_fails_is_inactive(card):
    card.fake("systemctl", 'echo "systemctl $*" >> "$D/calls"\nexit 1\n')
    s = card.run()
    assert s["modes"]["bridge"] == "inactive"


def test_saved_name_with_colon_and_backslash(card):
    card.state("nm.conns", "802-11-wireless:%s\n" % HOME_UUID)
    card.state("nm.ssid." + HOME_UUID, "A:B\\C\n")
    card.state("nm.wifi", "A:B\\C\n")
    card.state("nm.devices", "wlan0:connected:%s\n" % HOME_UUID)
    n = card.run()["network"]
    assert n["saved"][0]["ssid"] == "A:B\\C"
    assert n["name"] == "A:B\\C"
    assert n["nearby"] == ["A:B\\C"]


def test_ap_name_as_plain_text(card):
    p = card.root / "etc/NetworkManager/system-connections/link705-ap.nmconnection"
    p.write_text("[wifi]\nmode=ap\nssid=\\sMy\\\\Net\n[wifi-security]\npsk=abcdefgh\n")
    n = card.run()["network"]
    assert n["ap_name"] == " My\\Net"
    p.write_text("[wifi]\nssid=Link-705\n[wifi-security]\npsk=abcdefgh\n")
    assert card.run()["network"]["ap_name"] == "Link-705"


def test_journal_lines_with_a_password_are_left_out_and_errors_are_cut(card):
    card.state("active.qft8-bridge", "failed\n")
    card.state("journal", "one\nlogin Password: hunter2xx\nPASSWORD=x\ntwo\n")
    e = card.run()["modes"]["bridge_error"]
    assert e == "one\ntwo"
    card.state("journal", "x" * 5000 + "\n")
    assert len(card.run()["modes"]["bridge_error"]) == 2000
    (card.run_dir / "qft8-fetch.status").write_text("failed: " + "y" * 5000 + "\n")
    assert len(card.run()["qft8"]["fetch_reason"]) == 2000


def test_one_odd_model_file_does_not_empty_the_list(card):
    write(card.root / "usr/local/share/link705/radios/odd.model",
          "NAME=Odd\nDEFAULT_BAUD=\u00b2\nBAUDS=9600 x 19200 \u00b2\n")
    ms = {m["id"]: m for m in card.run()["models"]}
    assert set(ms) == {"odd", "tx500mp"}
    assert ms["odd"]["default_baud"] == 9600
    assert ms["odd"]["bauds"] == [9600, 19200]


def test_saved_port_that_resolves_to_a_listed_device_is_not_added(card):
    card.port(card.by_id, "usb-A-if00-port0", "ttyUSB0")
    alias = card.dev / "alias"
    os.symlink("ttyUSB0", alias)
    card.config(cat_device=str(alias))
    assert [p["path"] for p in card.run()["ports"]] == [str(card.by_id / "usb-A-if00-port0")]


def test_saved_port_present_means_the_path_exists(card):
    card.port(card.by_id, "usb-A-if00-port0", "ttyUSB0")
    (card.dev / "ttyUSB5").touch()
    card.config(cat_device=str(card.dev / "ttyUSB5"))
    card.saved_radio(serial_port=str(card.dev / "nope"))
    ports = card.run()["ports"]
    assert [(p["path"].split("/")[-1], p["present"]) for p in ports[1:]] == [
        ("ttyUSB5", True), ("nope", False)]


def test_two_entries_of_a_later_directory_for_one_device_are_listed_once(card):
    card.port(card.by_path, "a-port0", "ttyUSB3")
    os.symlink("../ttyUSB3", card.by_path / "b-port0")
    assert len(card.run()["ports"]) == 1


def test_empty_bridge_name_gives_the_cards_own(card):
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=\n")
    b = card.run()["bridge"]
    assert (b["name"], b["name_own"], b["name_set"]) == ("link705", "link705", False)
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_TX_VOLUME=70\n")
    b = card.run()["bridge"]
    assert (b["name"], b["name_set"]) == ("link705", False)
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=Shack\nQFT8_BRIDGE_NAME=\n")
    assert card.run()["bridge"]["name"] == "link705"
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=\nQFT8_BRIDGE_NAME=TX-500MP\n")
    b = card.run()["bridge"]
    assert (b["name"], b["name_own"], b["name_set"]) == ("TX-500MP", "link705", True)


# The card's own name is link705 on every card, whatever the board's serial
# number or /proc/cpuinfo hold, from card-state and from the shell's
# bridge-name-default (deploy/bridge-name-default.sh) alike.
CPUINFO = ("processor\t: 0\nBogoMIPS\t: 38.40\n\nHardware\t: BCM2835\nRevision\t: 902120\n"
           "Serial\t\t: %s\nModel\t\t: Raspberry Pi Zero 2 W Rev 1.0\n")


@pytest.mark.parametrize("serial, cpuinfo", [
    (b"0000000012ab34cd\0", None),
    (b"ffff", CPUINFO % "00000000deadbeef"),
    (b"", None),
    (b"zzzz", None),
    (None, CPUINFO % "00000000deadbeef"),
    (None, None),
])
def test_the_cards_own_name_is_link705_whatever_the_serial_files_hold(card, serial, cpuinfo):
    if serial is not None:
        write(card.root / "sys/firmware/devicetree/base/serial-number", "")
        (card.root / "sys/firmware/devicetree/base/serial-number").write_bytes(serial)
    if cpuinfo is not None:
        write(card.root / "proc/cpuinfo", cpuinfo)
    assert card.run()["bridge"]["name_own"] == "link705"
    r = subprocess.run(["bash", str(REPO / "deploy" / "bridge-name-default.sh")], capture_output=True, text=True,
                       env={"PATH": "/usr/bin:/bin", "LINK705_ROOT": str(card.root)}, timeout=30)
    assert (r.returncode, r.stdout, r.stderr) == (0, "link705\n", "")


def test_a_password_of_ones_own_counts_as_a_password(card):
    env = write(card.root / "etc/link705/bridge-password.env", "QFT8_BRIDGE_PASSWORD=my-own-pass-1\n")
    s = card.run()
    assert s["bridge"]["has_password"] is True
    assert "my-own-pass-1" not in json.dumps(s)
    # qFT8 is installed only with its own password file, which its first run makes.
    write(card.root / "opt/qft8/current/qFT8", "x").chmod(0o755)
    assert card.run()["qft8"]["installed"] is False
    env.unlink()
    os.symlink("/etc/passwd", env)
    assert card.run()["bridge"]["has_password"] is False
    env.unlink()
    env.mkdir()
    assert card.run()["bridge"]["has_password"] is False


def test_the_password_of_ones_own_is_never_read(card):
    env = write(card.root / "etc/link705/bridge-password.env", "QFT8_BRIDGE_PASSWORD=my-own-pass-1\n")
    env.chmod(0)
    try:
        assert card.run()["bridge"]["has_password"] is True
    finally:
        env.chmod(0o600)


# --- The image's public login (default_login) ---
# Made-up hashes only: never a real one, never the hash of a real password.
MADE_UP_HASH = "$y$j9T$madeup$madeup"
OTHER_HASH = "$y$j9T$madeup$changed"


def login_files(card, marker, shadow):
    """marker / shadow: text (or bytes) of /etc/link705/default-login and
    /etc/shadow under the made-up root; None leaves the file out."""
    for rel, body in (("etc/link705/default-login", marker), ("etc/shadow", shadow)):
        if body is None:
            continue
        p = card.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(body if isinstance(body, bytes) else body.encode())


SHADOW = ("root:*:19000:0:99999:7:::\n"
          "pi:%s:19000:0:99999:7:::\n"
          "qft8:!:19000::::::\n" % MADE_UP_HASH)
MARKER = "user=pi\nhash=%s\n" % MADE_UP_HASH


def run_login(card):
    s = card.run()
    assert set(s) == TOP
    return s


def test_default_login_true_while_the_hash_is_unchanged(card):
    login_files(card, MARKER, SHADOW)
    s = run_login(card)
    assert s["default_login"] is True and s["default_login_user"] == "pi"


@pytest.mark.parametrize("shadow, flag", [(SHADOW, True), (SHADOW.replace(MADE_UP_HASH, OTHER_HASH), False)])
def test_the_report_never_holds_the_hash(card, shadow, flag):
    login_files(card, MARKER, shadow)
    r = card.run_raw()
    assert r.returncode == 0, r.stderr
    assert json.loads(r.stdout)["default_login"] is flag
    for part in (MADE_UP_HASH, OTHER_HASH, "madeup", "j9T"):
        assert part not in r.stdout and part not in r.stderr


@pytest.mark.parametrize("marker, shadow", [
    (None, SHADOW),                                                     # no file
    (MARKER, SHADOW.replace(MADE_UP_HASH, OTHER_HASH)),                 # a changed hash
    (MARKER, SHADOW.replace("pi:", "pj:")),                             # no such user
    (MARKER, SHADOW.replace(MADE_UP_HASH, "!" + MADE_UP_HASH)),         # locked
    (MARKER, SHADOW.replace(MADE_UP_HASH, "")),                         # empty password field
    ("user=pi\nhash=!\n", SHADOW.replace(MADE_UP_HASH, "!")),            # locked in both
    ("user=pi\nhash=*\n", SHADOW.replace(MADE_UP_HASH, "*")),
    (MARKER, None),                                                     # no shadow
    ("hash=%s\n" % MADE_UP_HASH, SHADOW),                               # no user= line
    ("user=pi\n", SHADOW),                                              # no hash= line
    ("user=pi\nuser=pi\nhash=%s\n" % MADE_UP_HASH, SHADOW),             # a repeated key
    ("user=pi\nhash=%s\nhash=%s\n" % (MADE_UP_HASH, MADE_UP_HASH), SHADOW),
    ("user=\nhash=%s\n" % MADE_UP_HASH, SHADOW),                        # an empty value
    ("user=pi\nhash=\n", "pi::19000:0:99999:7:::\n"),
    ("user=pi\nhash=%s\nnote=x\n" % MADE_UP_HASH, SHADOW),              # another line
    ("user=pi\nhash=%s\n\n" % MADE_UP_HASH, SHADOW),                    # an empty line
    ("user=Pi\nhash=%s\n" % MADE_UP_HASH, SHADOW.replace("pi:", "Pi:")),  # not a user name
    ("user=1pi\nhash=%s\n" % MADE_UP_HASH, SHADOW.replace("pi:", "1pi:")),
    ("user=%s\nhash=%s\n" % ("p" * 33, MADE_UP_HASH), SHADOW.replace("pi:", "p" * 33 + ":")),
    ("user=pi\nhash=%s x\n" % MADE_UP_HASH, SHADOW.replace(MADE_UP_HASH, MADE_UP_HASH + " x")),  # white space
    ("user=pi\nhash=%s\n" % ("a" * 257), SHADOW.replace(MADE_UP_HASH, "a" * 257)),  # too long
    ("user=pi\nhash=\u00e9%s\n" % MADE_UP_HASH, SHADOW.replace(MADE_UP_HASH, "\u00e9" + MADE_UP_HASH)),
])
def test_default_login_false(card, marker, shadow):
    login_files(card, marker, shadow)
    s = run_login(card)
    assert s["default_login"] is False and s["default_login_user"] is None


def test_default_login_false_for_a_link(card):
    login_files(card, None, SHADOW)
    real = card.tmp / "elsewhere"
    real.write_text(MARKER)
    (card.root / "etc/link705").mkdir(parents=True, exist_ok=True)
    os.symlink(real, card.root / "etc/link705/default-login")
    assert run_login(card)["default_login"] is False


def test_default_login_false_for_an_unreadable_file(card):
    if os.geteuid() == 0:
        pytest.skip("root reads a file of mode 000")
    login_files(card, MARKER, SHADOW)
    for rel in ("etc/link705/default-login", "etc/shadow"):
        p = card.root / rel
        p.chmod(0)
        try:
            assert run_login(card)["default_login"] is False, rel
        finally:
            p.chmod(0o600)


def test_a_huge_or_binary_marker_leaves_the_report_whole(card):
    card.state("hostname-I", "192.168.1.5\n")
    for marker in (b"user=pi\nhash=" + b"x" * (1024 * 1024) + b"\n",
                   b"user=pi\0\nhash=%s\0\n" % MADE_UP_HASH.encode(),
                   b"\xff\xfe\x00" * 1000):
        login_files(card, marker, SHADOW)
        s = run_login(card)
        check_shape(s)
        assert s["default_login"] is False
        assert s["hosts"] == ["link705.local", "192.168.1.5"]
        assert s["bridge"]["name_own"] == "link705"


def test_a_huge_shadow_file_leaves_the_report_whole(card):
    login_files(card, MARKER, "x" * (2 * 1024 * 1024) + "\n" + SHADOW)
    s = run_login(card)
    check_shape(s)
    assert s["default_login"] is True


def test_a_fifo_a_directory_crlf_or_spaces_are_false_and_the_report_whole(card):
    card.state("hostname-I", "192.168.1.5\n")
    login_files(card, None, SHADOW)
    marker = card.root / "etc/link705/default-login"
    marker.parent.mkdir(parents=True, exist_ok=True)

    def false_and_whole():
        s = run_login(card)
        check_shape(s)
        assert s["default_login"] is False and s["default_login_user"] is None
        assert s["hosts"] == ["link705.local", "192.168.1.5"]

    os.mkfifo(marker)                 # nobody writes to it: an open would hang
    false_and_whole()
    marker.unlink()
    marker.mkdir()
    false_and_whole()
    marker.rmdir()
    for body in ("user=pi\r\nhash=%s\r\n" % MADE_UP_HASH, "user = pi\nhash = %s\n" % MADE_UP_HASH,
                 "user= pi\nhash=%s\n" % MADE_UP_HASH):
        marker.write_text(body)
        false_and_whole()


def test_just_after_avahi_starts_both_its_name_and_the_intended_one_are_accepted(card):
    # avahi still answers the system's name for a moment after every start.
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=TX-500MP\n")
    card.state("busctl.out", 's "link705.local"\n')
    card.state("hostname-I", "192.168.1.5\n")
    s = card.run()
    assert s["network"]["mdns"] == "link705.local"     # what avahi really answers
    assert s["hosts"] == ["link705.local", "tx-500mp.local", "192.168.1.5"]


@pytest.mark.parametrize("name", ["Shack radio", "old_name", "a.b", "-ab", "x" * 33, "ab-", "TX-500MP\r"])
def test_a_bridge_name_that_is_not_a_host_name_adds_nothing(card, name):
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=%s\n" % name)
    card.state("busctl.out", 's "link705.local"\n')
    s = card.run()
    assert s["hosts"] == ["link705.local"]


def test_a_32_character_bridge_name_is_the_intended_name(card):
    name = "A" + "b-" * 15 + "C"
    assert len(name) == 32
    write(card.root / "etc/link705/qft8-bridge.env", "QFT8_BRIDGE_NAME=%s\n" % name)
    card.state("busctl.out", 's "link705.local"\n')
    assert card.run()["hosts"] == ["link705.local", name.lower() + ".local"]


def test_the_marker_the_first_boot_writes_is_what_card_state_reads(card, tmp_path):
    """image/link705-firstboot.sh's own printf line writes the marker of a
    card made from the image, /etc/link705/ssh-login (under $R, the
    made-up root of the tests, empty on the card): card-state accepts what
    it prints, and with the login's password locked, as the first boot leaves
    it, the box is offered with SSH off and nothing generated. The first boot
    writes no default-login any more: that was the public password's record
    on images up to 1.0-Beta2."""
    fb = (REPO / "image" / "link705-firstboot.sh").read_text()
    lines = [l.strip() for l in fb.splitlines() if l.strip().startswith("printf 'user=")]
    assert len(lines) == 1, lines
    cmd, sep, target = lines[0].rpartition(" > ")
    assert sep and target == '"$R/etc/link705/ssh-login"'
    assert "default-login" not in fb and "chpasswd" not in fb
    out = subprocess.run(["sh", "-c", cmd], capture_output=True, check=True).stdout
    ssh_marker(card, "ssh-login", out.decode())
    login_files(card, None, SHADOW.replace(MADE_UP_HASH, "!"))
    s = card.run()
    assert s["ssh"] == {"offered": True, "user": "pi", "on": False, "generated": False}
    assert s["default_login"] is False and s["default_login_user"] is None


@pytest.mark.parametrize("body", ["QFT8_BRIDGE_NAME=shack\r\n", "QFT8_TX_VOLUME=10\r\nQFT8_BRIDGE_NAME=shack\r\n"])
def test_carriage_returns_are_read_alike_for_the_name_and_the_address(card, body):
    """A hand-edited settings file with CR LF line ends: the name the page
    shows and the address mdns-name asks for are read the same way (line feeds
    only), so the page does not show a name the address does not follow."""
    write(card.root / "etc/link705/qft8-bridge.env", body)
    card.state("busctl.out", 's "link705.local"\n')
    s = card.run()
    assert s["bridge"]["name"] == "shack\r"
    assert "shack.local" not in s["hosts"]


# --- The SSH login of a card made from the image (ssh) ---

def ssh_marker(card, name, text):
    return write(card.root / "etc/link705" / name, text)


def test_no_marker_is_a_card_whose_login_is_its_owners(card):
    card.state("active.ssh.service", "active\n")
    assert card.run()["ssh"] == {"offered": False, "user": "", "on": False, "generated": False}
    # Its SSH is not asked about at all.
    assert not [c for c in card.calls() if "ssh.service" in c]


def test_the_images_marker_offers_the_box_with_ssh_off(card):
    ssh_marker(card, "ssh-login", "user=pi\n")
    assert card.run()["ssh"] == {"offered": True, "user": "pi", "on": False, "generated": False}
    assert "systemctl is-active ssh.service" in card.calls()


def test_ssh_is_on_only_while_its_service_is_active(card):
    ssh_marker(card, "ssh-login", "user=pi\n")
    for word, on in (("active", True), ("inactive", False), ("failed", False), ("activating", False)):
        card.state("active.ssh.service", word + "\n")
        assert card.run()["ssh"]["on"] is on, word


def test_the_marker_of_an_older_image_counts_too(card):
    login_files(card, MARKER, SHADOW)
    card.state("active.ssh.service", "active\n")
    s = card.run()
    # Its public password is not one of its own: one can still be generated.
    assert s["ssh"] == {"offered": True, "user": "pi", "on": True, "generated": False}
    assert s["default_login_user"] == "pi"
    # Once the password is another, none is generated again.
    login_files(card, None, SHADOW.replace(MADE_UP_HASH, OTHER_HASH))
    s = card.run()
    assert s["ssh"]["generated"] is True and s["default_login_user"] is None


def test_the_newer_marker_comes_first(card):
    ssh_marker(card, "ssh-login", "user=radio\n")
    ssh_marker(card, "default-login", "user=pi\n")
    assert card.run()["ssh"]["user"] == "radio"
    # One that names nobody leaves it to the older one, as in the helper.
    ssh_marker(card, "ssh-login", "# nothing\n")
    assert card.run()["ssh"]["user"] == "pi"


@pytest.mark.parametrize("text", ["", "user=\n", "user=Pi\n", "user=root;x\n", "user=" + "a" * 33 + "\n",
                                  "name=pi\n", " user=pi\n", "user=pi \n", "user=pï\n"])
def test_a_marker_that_names_no_possible_login_offers_nothing(card, text):
    ssh_marker(card, "ssh-login", text)
    card.state("active.ssh.service", "active\n")
    assert card.run()["ssh"] == {"offered": False, "user": "", "on": False, "generated": False}


def test_a_marker_that_is_a_link_or_a_directory_offers_nothing(card, tmp_path):
    real = write(tmp_path / "elsewhere", "user=pi\n")
    marker = card.root / "etc/link705/ssh-login"
    os.symlink(real, marker)
    assert card.run()["ssh"]["offered"] is False
    marker.unlink()
    marker.mkdir()
    assert card.run()["ssh"]["offered"] is False


def test_ssh_without_systemctl_is_off(card):
    ssh_marker(card, "ssh-login", "user=pi\n")
    (card.fakes / "systemctl").unlink()
    assert card.run(path=str(card.fakes))["ssh"] == {"offered": True, "user": "pi", "on": False,
                                                     "generated": False}


@pytest.mark.parametrize("field, generated", [
    ("!", False), ("*", False), ("", False), ("!" + OTHER_HASH, False), ("!!", False),
    (OTHER_HASH, True),
])
def test_generated_is_a_password_of_the_logins_own(card, field, generated):
    """Empty or locked (as the image ships it, and as a factory reset leaves
    it): none yet. Anything else: one was generated, or set by hand."""
    ssh_marker(card, "ssh-login", "user=pi\n")
    write(card.root / "etc/shadow", "root:*:19000:0:99999:7:::\npi:%s:19000:0:99999:7:::\n" % field)
    out = card.run()
    assert out["ssh"]["generated"] is generated
    assert OTHER_HASH not in json.dumps(out)


def test_generated_looks_at_the_named_login_only(card):
    ssh_marker(card, "ssh-login", "user=pi\n")
    write(card.root / "etc/shadow", "pix:%s:1::::::\nroot:%s:1::::::\n" % (OTHER_HASH, OTHER_HASH))
    assert card.run()["ssh"]["generated"] is False
    # No shadow file at all: not generated; the helper says what is wrong when asked.
    (card.root / "etc/shadow").unlink()
    assert card.run()["ssh"]["generated"] is False


# --- Tailscale ---------------------------------------------------------------

# What `tailscale status --json` printed on a joined card (Tailscale 1.106.5 on
# the bench, 2026-12-13): every key as it came, and every value that named the
# owner's network, devices, addresses or keys replaced by an example.
STATUS = json.loads((Path(__file__).parent / "tailscale-status.json").read_text())
SIGN_IN = "https://login.tailscale.com/a/1a2b3c4d5e"


def tailscale_on(card, status=STATUS, bind="100.101.102.103", client=True, text=None):
    """A card with Tailscale switched on and installed, tailscale printing
    status (or text as it is), tailscale-bind answering bind."""
    write(card.root / "etc/link705/tailscale", "on\n")
    d = card.root / "opt/tailscale/tailscale_1.106.5_arm64"
    body = text if text is not None else json.dumps(status)
    write(d / "tailscale", "#!/bin/sh\necho x >> %s/ts-calls\ncat <<'EOF'\n%s\nEOF\n" % (card.fakes, body)).chmod(0o755)
    write(d / "tailscaled", "x").chmod(0o755)
    link = card.root / "opt/tailscale/current"
    if link.is_symlink():
        link.unlink()
    os.symlink("tailscale_1.106.5_arm64", link)
    if bind is not None:
        write(card.lib / "tailscale-bind", "#!/bin/sh\necho %s\n" % bind).chmod(0o755)
    write(card.run_dir / "net", "client\n" if client else "ap\n")


def test_tailscale_off_is_the_empty_form(card):
    t = card.run()["tailscale"]
    assert t == {"switch": False, "installed": False, "version": "", "tested": "", "latest": "",
                 "latest_age": None, "fetch": "", "fetch_reason": "", "fetch_bytes": None,
                 "fetch_total": None, "joined": False, "state": "off", "auth_url": "", "network": "",
                 "name": "", "address": "", "in_force": False, "bridge_bind": "", "ssh_only": "",
                 "qft8_binds": False, "join_reason": "", "key_expiry": "", "dns_name": "",
                 "web_only": False}


def test_tailscale_switch_on_without_the_program_is_not_installed(card):
    write(card.root / "etc/link705/tailscale", "on\n")
    t = card.run()["tailscale"]
    assert (t["switch"], t["installed"], t["state"]) == (True, False, "not-installed")
    d = card.root / "opt/tailscale/tailscale_1.106.5_arm64"
    write(d / "tailscale", "x").chmod(0o755)
    write(d / "tailscaled", "x").chmod(0o644)                     # not executable
    os.symlink("tailscale_1.106.5_arm64", card.root / "opt/tailscale/current")
    assert card.run()["tailscale"]["installed"] is False


def test_tailscale_connected(card):
    tailscale_on(card)
    write(card.root / "etc/link705/tailscale.state", "x")
    write(card.root / "usr/local/share/link705/tailscale.version", "1.106.5\n")
    t = card.run()["tailscale"]
    assert (t["switch"], t["installed"], t["version"], t["tested"]) == (True, True, "1.106.5", "1.106.5")
    assert (t["state"], t["network"], t["name"], t["address"], t["in_force"]) == (
        "connected", "example.ts.net", "link705", "100.101.102.103", True)
    assert t["joined"] is True and t["auth_url"] == ""


def test_tailscale_status_is_asked_once_with_json(card):
    tailscale_on(card)
    card.run()
    assert (card.fakes / "ts-calls").read_text().count("x") == 1


def test_tailscale_not_in_force_still_names_the_address_from_status(card):
    tailscale_on(card, bind="")
    t = card.run()["tailscale"]
    assert (t["in_force"], t["address"]) == (False, "100.101.102.103")
    write(card.lib / "tailscale-bind", "#!/bin/sh\necho 100.64.0.9\nexit 1\n").chmod(0o755)
    assert card.run()["tailscale"]["in_force"] is False
    for answer in ("echo 192.168.1.5", "echo 100.128.0.1", "echo fd7a::1", "echo 100.64.0.9; echo 100.64.0.9",
                   "echo '100.64.0.9 '", "echo 100.064.0.9"):
        write(card.lib / "tailscale-bind", "#!/bin/sh\n%s\n" % answer).chmod(0o755)
        t = card.run()["tailscale"]
        assert t["in_force"] is False, answer
        assert t["address"] == "100.101.102.103", answer
    write(card.lib / "tailscale-bind", "#!/bin/sh\necho 100.64.0.9\n").chmod(0o755)
    assert card.run()["tailscale"]["address"] == "100.64.0.9"


JOIN_REASONS = [
    "SSH's lock could not be written",
    "SSH's configuration could not be checked",
    "the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address",
    "the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out",
]
# Task 15: what sshd's configuration cannot settle no longer stops a join, so
# these lines are no longer reasons.
REMOVED_REASONS = [
    "SSH on this card is started by ssh.socket, which cannot be limited to the Tailscale address",
    "SSH's configuration has another ListenAddress, so SSH cannot be limited to the Tailscale address",
    "SSH's configuration directory /etc/ssh/sshd_config.d is missing, so SSH cannot be limited to the Tailscale address",
    "SSH's configuration does not refuse logins from outside Tailscale",
]


@pytest.mark.parametrize("line", JOIN_REASONS)
def test_tailscale_join_reason_is_one_of_the_four_lines(card, line):
    tailscale_on(card)
    write(card.run_dir / "tailscale-join.reason", line + "\nsecond line is ignored\n")
    assert card.run()["tailscale"]["join_reason"] == line


@pytest.mark.parametrize("line", REMOVED_REASONS)
def test_tailscale_join_reason_of_a_removed_line_is_empty(card, line):
    tailscale_on(card)
    write(card.run_dir / "tailscale-join.reason", line + "\n")
    assert card.run()["tailscale"]["join_reason"] == ""


@pytest.mark.parametrize("text", [
    "something else\n", JOIN_REASONS[0] + " at all\n", JOIN_REASONS[0][:-1] + "\n", " " + JOIN_REASONS[0] + "\n",
    JOIN_REASONS[0] + "\r\n", "\n" + JOIN_REASONS[0] + "\n", "x" * 300 + "\n", ""])
def test_tailscale_join_reason_of_an_unknown_line_is_empty(card, text):
    tailscale_on(card)
    write(card.run_dir / "tailscale-join.reason", text)
    assert card.run()["tailscale"]["join_reason"] == ""


def test_tailscale_join_reason_is_empty_for_a_joined_card_and_with_the_switch_off(card):
    tailscale_on(card)
    write(card.run_dir / "tailscale-join.reason", JOIN_REASONS[0] + "\n")
    write(card.root / "etc/link705/tailscale.state", "x")
    assert card.run()["tailscale"]["join_reason"] == ""
    (card.root / "etc/link705/tailscale.state").unlink()
    assert card.run()["tailscale"]["join_reason"] == JOIN_REASONS[0]
    (card.root / "etc/link705/tailscale").unlink()
    assert card.run()["tailscale"]["join_reason"] == ""


def test_tailscale_join_reason_in_the_place_of_a_fifo_is_empty_and_does_not_wait(card):
    tailscale_on(card)
    os.mkfifo(card.run_dir / "tailscale-join.reason")
    assert card.run()["tailscale"]["join_reason"] == ""


def test_tailscale_needs_login_gives_the_link(card):
    tailscale_on(card, dict(STATUS, BackendState="NeedsLogin", AuthURL=SIGN_IN))
    t = card.run()["tailscale"]
    assert (t["state"], t["auth_url"], t["joined"]) == ("needs-login", SIGN_IN, False)


@pytest.mark.parametrize("url", ["https://evil.example/a", "javascript:x", "http://login.tailscale.com/a/1",
                                 "https://login.tailscale.com.evil.example/a", "https://login.tailscale.com/",
                                 "https://login.tailscale.com/a/" + "x" * 300, SIGN_IN + " ", SIGN_IN + "\n",
                                 "https://login.tailscale.com/a/<script>", 42, None, ["a"]])
def test_tailscale_link_from_elsewhere_is_dropped(card, url):
    tailscale_on(card, dict(STATUS, BackendState="NeedsLogin", AuthURL=url))
    t = card.run()["tailscale"]
    assert t["auth_url"] == "" and t["state"] == "needs-login"


def test_tailscale_joined_and_needs_login_is_invalid(card):
    tailscale_on(card, dict(STATUS, BackendState="NeedsLogin", AuthURL=SIGN_IN))
    write(card.root / "etc/link705/tailscale.state", "x")
    t = card.run()["tailscale"]
    assert (t["state"], t["auth_url"]) == ("invalid", "")


@pytest.mark.parametrize("backend, online, want", [
    ("NeedsMachineAuth", True, "needs-approval"), ("Running", False, "offline"),
    ("Running", "yes", "offline"), ("Running", True, "connected"), ("Starting", True, "starting"),
    ("Stopped", True, "starting"), ("NoState", True, "starting"), (None, True, "starting"), (7, True, "starting")])
def test_tailscale_state_words(card, backend, online, want):
    tailscale_on(card, {"BackendState": backend, "Self": {"Online": online}})
    assert card.run()["tailscale"]["state"] == want


# --- Key expiry: "", "off" or the date the key runs out ---

def key_expiry(card, joined=True, backend="Running", online=True, **expiry):
    """key_expiry for a card in that state; expiry is KeyExpiry=<value> in
    Self, or nothing for a Self without the key."""
    tailscale_on(card, dict(STATUS, BackendState=backend, Self=dict(STATUS["Self"], Online=online, **expiry)))
    if joined:
        write(card.root / "etc/link705/tailscale.state", "x")
    return card.run()["tailscale"]["key_expiry"]


@pytest.mark.parametrize("value", ["2027-06-11T14:42:08Z", "2027-06-11T09:42:08-05:00"])
def test_key_expiry_is_the_date_the_key_runs_out(card, value):
    assert key_expiry(card, KeyExpiry=value) == "2027-06-11"


def test_key_expiry_missing_while_connected_is_off(card):
    assert key_expiry(card) == "off"


@pytest.mark.parametrize("value", [None, "0001-01-01T00:00:00Z", "1999-12-31T23:59:59Z"])
def test_key_expiry_null_or_before_2000_while_connected_is_off(card, value):
    assert key_expiry(card, KeyExpiry=value) == "off"


def test_key_expiry_missing_while_not_connected_is_empty(card):
    assert key_expiry(card, online=False) == ""
    assert key_expiry(card, online=False, KeyExpiry="0001-01-01T00:00:00Z") == ""


def test_key_expiry_date_while_not_connected_is_the_date(card):
    assert key_expiry(card, online=False, KeyExpiry="2027-06-11T14:42:08Z") == "2027-06-11"


def test_key_expiry_of_a_card_that_has_not_joined_is_empty(card):
    assert key_expiry(card, joined=False, KeyExpiry="2027-06-11T14:42:08Z") == ""
    assert key_expiry(card, joined=False) == ""


def test_key_expiry_of_a_sign_in_no_longer_valid_is_empty(card):
    assert key_expiry(card, backend="NeedsLogin", KeyExpiry="2027-06-11T14:42:08Z") == ""


@pytest.mark.parametrize("value", [12345, "soon", "2027-06-11", "2027-06-11T14:42:08Z" + "x" * 21,
                                   "\uff12\uff10\uff12\uff17-06-11T14:42:08Z", " 2027-06-11T14:42:08Z",
                                   "2027-06-11 14:42:08Z", ["2027-06-11T14:42:08Z"], {"a": 1}, True, ""])
def test_key_expiry_that_is_not_a_time_is_empty_and_never_an_exception(card, value):
    assert key_expiry(card, online=False, KeyExpiry=value) == ""
    assert key_expiry(card, KeyExpiry=value) == ""


def test_key_expiry_of_40_characters_is_still_read(card):
    value = "2027-06-11T14:42:08.123456789+00:00"
    value += "0" * (40 - len(value))
    assert key_expiry(card, KeyExpiry=value) == "2027-06-11"


def test_key_expiry_without_an_answer_is_empty(card):
    tailscale_on(card, text="Tailscale is stopped.")
    write(card.root / "etc/link705/tailscale.state", "x")
    assert card.run()["tailscale"]["key_expiry"] == ""
    tailscale_on(card, {"BackendState": "Running", "Self": "x"})
    assert card.run()["tailscale"]["key_expiry"] == ""


# --- dns_name: the card's full name in Tailscale, or "" ---

def dns_name(card, *dns):
    """dns_name for a joined, connected card; dns is DNSName=<value> in Self,
    or nothing for a Self without it."""
    self_ = dict(STATUS["Self"])
    self_.pop("DNSName")
    if dns:
        self_["DNSName"] = dns[0]
    tailscale_on(card, dict(STATUS, Self=self_))
    write(card.root / "etc/link705/tailscale.state", "x")
    return card.run()["tailscale"]["dns_name"]


@pytest.mark.parametrize("dns, want", [
    ("link705.example.ts.net.", "link705.example.ts.net"),
    ("link705.example.ts.net", "link705.example.ts.net"),
    ("Link705.Example.TS.net.", "link705.example.ts.net"),
    ("link705-1.example.ts.net.", "link705-1.example.ts.net")])
def test_dns_name_is_the_full_name_without_its_last_dot_in_lower_case(card, dns, want):
    assert dns_name(card, dns) == want


@pytest.mark.parametrize("dns", ["link705", "link705.", "", ".", None, 123, ["link705.example.ts.net."],
                                 "link 705.example.ts.net.", "<b>.example.ts.net.", "link705.<b>x</b>.net.",
                                 "l\u00efnk705.example.ts.net.", "a" * 64 + ".example.ts.net.",
                                 "x..example.ts.net.", "-x.example.ts.net.", "link705.example.ts.net.\n"])
def test_dns_name_that_is_not_a_full_host_name_is_empty(card, dns):
    assert dns_name(card, dns) == ""


def test_dns_name_with_labels_of_63_characters_is_still_read(card):
    name = "a" * 63 + ".example.ts.net"
    assert dns_name(card, name + ".") == name


def test_dns_name_without_an_answer_is_empty(card):
    assert dns_name(card) == ""
    tailscale_on(card, text="Tailscale is stopped.")
    assert card.run()["tailscale"]["dns_name"] == ""
    tailscale_on(card, {"BackendState": "Running", "Self": "x"})
    assert card.run()["tailscale"]["dns_name"] == ""
    write(card.root / "etc/link705/tailscale", "off\n")
    assert card.run()["tailscale"]["dns_name"] == ""


def test_dns_name_leaves_network_and_name_as_they_are(card):
    tailscale_on(card)
    t = card.run()["tailscale"]
    assert (t["dns_name"], t["network"], t["name"]) == ("link705.example.ts.net", "example.ts.net", "link705")


@pytest.mark.parametrize("text", ["{", "[]", "null", "\"x\"", "", "Tailscale is stopped."])
def test_tailscale_status_is_garbage(card, text):
    tailscale_on(card, text=text)
    s = card.run()
    check_shape(s)
    t = s["tailscale"]
    assert t["state"] == "starting" and t["installed"] is True
    assert (t["name"], t["network"], t["auth_url"]) == ("", "", "")
    assert s["hosts"] == ["link705.local"]
    assert s["modes"]["bridge"] == "inactive"


def test_tailscale_status_that_hangs_is_asked_once_and_the_rest_is_intact(card):
    tailscale_on(card)
    ts = card.root / "opt/tailscale/tailscale_1.106.5_arm64/tailscale"
    ts.write_text("#!/bin/sh\necho x >> %s/ts-calls\nsleep 30\n" % card.fakes)
    card.state("hostname-I", "10.42.0.1\n")
    t0 = time.time()
    s = card.run(timeout=40)
    assert time.time() - t0 < 15
    check_shape(s)
    assert s["tailscale"]["state"] == "starting"
    assert s["hosts"] == ["link705.local", "10.42.0.1"]
    assert (card.fakes / "ts-calls").read_text().count("x") == 1


def test_tailscale_a_bad_field_does_not_empty_the_others(card):
    tailscale_on(card, {"BackendState": "Running", "AuthURL": 5,
                        "Self": {"HostName": 5, "DNSName": None, "TailscaleIPs": "100.101.102.103", "Online": True},
                        "CurrentTailnet": []}, bind="")
    t = card.run()["tailscale"]
    assert (t["state"], t["name"], t["network"], t["address"]) == ("connected", "", "", "")
    tailscale_on(card, {"BackendState": "Running", "Self": [], "CurrentTailnet": {"MagicDNSSuffix": "example.ts.net"}})
    t = card.run()["tailscale"]
    assert (t["state"], t["network"]) == ("offline", "example.ts.net")
    tailscale_on(card, {"BackendState": "Running", "Self": {"HostName": "link705", "Online": True,
                                                            "TailscaleIPs": [3, None, "10.0.0.1", "100.100.1.1"]}}, bind="")
    t = card.run()["tailscale"]
    assert (t["name"], t["address"], t["state"]) == ("link705", "100.100.1.1", "connected")


def test_tailscale_names_are_cut(card):
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], HostName="h" * 200),
                            CurrentTailnet={"MagicDNSSuffix": "n" * 200 + "\x1b[31m\nx"},
                            MagicDNSSuffix="n" * 200 + "\x1b[31m\nx"))
    t = card.run()["tailscale"]
    assert t["name"] == "h" * 64 and t["network"] == ""
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], HostName="a\x00b\x1b[0mc\nd")))
    assert card.run()["tailscale"]["name"] == "ab[0mcd"


def test_tailscale_network_comes_from_the_file_while_the_program_is_silent(card):
    write(card.root / "etc/link705/tailscale.network", "example.ts.net\nmore\n")
    assert card.run()["tailscale"]["network"] == "example.ts.net"        # switch off
    write(card.root / "etc/link705/tailscale.network", "x" * 100 + "\n")
    assert card.run()["tailscale"]["network"] == ""                      # not a DNS name of at most 64
    write(card.root / "etc/link705/tailscale.network", "someone@example.com\n")
    assert card.run()["tailscale"]["network"] == ""                      # a name an older version saved
    write(card.root / "etc/link705/tailscale.network", "from-file\n")
    tailscale_on(card, text="{")
    assert card.run()["tailscale"]["network"] == "from-file"
    tailscale_on(card)
    assert card.run()["tailscale"]["network"] == "example.ts.net"        # the answer wins


def test_tailscale_network_is_the_magicdns_suffix_never_the_name(card):
    """CurrentTailnet.Name is, for a personal account, the owner's e-mail address: never shown."""
    tailscale_on(card, dict(STATUS, CurrentTailnet={"Name": "someone@example.com", "MagicDNSSuffix": "example.ts.net"}))
    s = card.run()
    assert s["tailscale"]["network"] == "example.ts.net"
    assert "someone@example.com" not in json.dumps(s)
    tailscale_on(card, dict(STATUS, CurrentTailnet={"Name": "someone@example.com"}, MagicDNSSuffix="example.ts.net"))
    assert card.run()["tailscale"]["network"] == "example.ts.net"        # the top-level suffix
    for tailnet in ({"Name": "someone@example.com"}, {"Name": "example.ts.net"}, None,
                    {"MagicDNSSuffix": "a b.ts.net"}, {"MagicDNSSuffix": "x" * 61 + ".net"},
                    {"MagicDNSSuffix": "-x.ts.net"}, {"MagicDNSSuffix": "x.ts.net\n"}, {"MagicDNSSuffix": 5}):
        status = dict(STATUS)
        status.pop("CurrentTailnet")
        status.pop("MagicDNSSuffix")                 # the card's own answer carries it in both places
        if tailnet is not None:
            status["CurrentTailnet"] = tailnet
        tailscale_on(card, status)
        s = card.run()
        assert s["tailscale"]["network"] == "", tailnet
        assert "someone@example.com" not in json.dumps(s)


@pytest.mark.parametrize("ips, want", [
    (["192.168.1.5"], ""), (["100.63.255.255"], ""), (["100.128.0.0"], ""), (["100.64.0.0"], "100.64.0.0"),
    (["100.127.255.255"], "100.127.255.255"), (["fd7a:115c:a1e0::1"], ""), (["100.64.0.256"], ""),
    (["100.064.0.1"], ""), (["192.168.1.5", "100.100.1.1", "100.100.1.2"], "100.100.1.1")])
def test_tailscale_address_outside_the_range_is_dropped(card, ips, want):
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], TailscaleIPs=ips)), bind="")
    assert card.run()["tailscale"]["address"] == want


def test_tailscale_ap(card):
    tailscale_on(card, client=False)
    assert card.run()["tailscale"]["state"] == "ap"
    (card.run_dir / "net").unlink()
    assert card.run()["tailscale"]["state"] == "ap"                       # no file: not a client
    for text in ("", "AP\n", "client2\n", "none\n"):
        write(card.run_dir / "net", text)
        assert card.run()["tailscale"]["state"] == "ap", text
    write(card.run_dir / "net", "client\nap\n")
    assert card.run()["tailscale"]["state"] == "connected"                # the first line counts
    # the Wi-Fi state of nmcli does not decide it
    card.state("nm.devices", "wlan0:connected:%s\n" % AP_UUID)
    assert card.run()["tailscale"]["state"] == "connected"


def test_hosts_gain_the_tailscale_names(card):
    tailscale_on(card)
    card.state("hostname-I", "10.42.0.1\n")
    assert card.run()["hosts"] == ["link705.local", "10.42.0.1", "link705.example.ts.net", "link705"]
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], DNSName="Link705.Example.TS.net.")))
    assert card.run()["hosts"][-2:] == ["link705.example.ts.net", "link705"]


@pytest.mark.parametrize("dns", ["", ".", "evil name.ts.net.", "a/b.ts.net.", "x..y.", "-a.ts.net", "<b>.x.",
                                 "a" * 64 + ".ts.net.", 5, None, "link705.local."])
def test_hosts_leave_out_a_name_that_is_not_a_host_name(card, dns):
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], DNSName=dns)))
    h = card.run()["hosts"]
    assert h == ["link705.local"] or dns == "link705.local."
    assert all("evil" not in x and "/" not in x and "<" not in x for x in h)


def test_hosts_do_not_repeat_a_name_and_a_name_without_dots_is_one(card):
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], DNSName="link705.local.")))
    assert card.run()["hosts"] == ["link705.local", "link705"]
    tailscale_on(card, dict(STATUS, Self=dict(STATUS["Self"], DNSName="link705")))
    assert card.run()["hosts"] == ["link705.local", "link705"]


def test_tailscale_is_not_asked_while_the_switch_is_off(card):
    tailscale_on(card)
    write(card.root / "etc/link705/tailscale", "off\n")
    s = card.run()
    assert s["tailscale"]["state"] == "off" and s["tailscale"]["in_force"] is False
    assert s["hosts"] == ["link705.local"]
    assert not (card.fakes / "ts-calls").exists()


def test_tailscale_fetch_progress(card):
    status = card.run_dir / "tailscale-fetch.status"
    staging = card.root / "var/lib/link705/staging-tailscale"
    assert card.run()["tailscale"]["fetch_bytes"] is None
    card.state("active.link705-tailscale-fetch.service", "active\n")
    for word in ("downloading", "checking", "installing", "done"):
        status.write_text(word + "\n")
        t = card.run()["tailscale"]
        assert (t["fetch"], t["fetch_reason"]) == (word, "")
    status.write_text("failed: checksum does not match\n")
    t = card.run()["tailscale"]
    assert (t["fetch"], t["fetch_reason"]) == ("failed", "checksum does not match")
    (card.run_dir / "tailscale-fetch.size").write_text("25000000\n")
    write(staging / "tailscale_1.106.5_arm64.tgz", "x" * 1234)
    write(staging / "SHA256SUMS", "y" * 9)
    t = card.run()["tailscale"]
    assert (t["fetch_bytes"], t["fetch_total"]) == (1234, 25000000)
    write(staging / "tailscale_1.106.6_arm64.tgz", "x")
    assert card.run()["tailscale"]["fetch_bytes"] is None                 # two archives
    # qFT8's own files are not Tailscale's
    assert card.run()["qft8"]["fetch"] == "" and card.run()["qft8"]["fetch_total"] is None


def test_tailscale_latest_and_its_age(card):
    t = card.run()["tailscale"]
    assert (t["latest"], t["latest_age"]) == ("", None)
    f = card.run_dir / "tailscale-latest"
    f.write_text("1.108.0\n")
    when = time.time() - 120
    os.utime(f, (when, when))
    t = card.run()["tailscale"]
    assert t["latest"] == "1.108.0" and 118 <= t["latest_age"] <= 125
    f.write_text("1.108; rm -rf /\n")
    assert card.run()["tailscale"]["latest"] == ""
    assert card.run()["qft8"]["latest"] == ""


def test_tailscale_version_comes_from_the_link(card):
    tailscale_on(card)
    link = card.root / "opt/tailscale/current"
    for target, want in (("tailscale_1.106.5_arm64", "1.106.5"), ("/opt/tailscale/tailscale_1.2_arm64", "1.2"),
                         ("tailscale_x_arm64", ""), ("tailscale_1.106.5;x_arm64", ""),
                         ("tailscale_1.2.3.4.5_arm64", ""), ("elsewhere", "")):
        link.unlink()
        os.symlink(target, link)
        assert card.run()["tailscale"]["version"] == want, target


def test_ssh_only_is_the_locked_address(card):
    conf = card.root / "etc/ssh/sshd_config.d/10-link705-listen.conf"
    assert card.run()["tailscale"]["ssh_only"] == ""
    write(conf, "# Link-705: SSH listens on the Tailscale address only.\nListenAddress 100.101.102.103\n")
    assert card.run()["tailscale"]["ssh_only"] == "100.101.102.103"
    write(conf, "\n# c\n\nListenAddress 100.101.102.103")
    assert card.run()["tailscale"]["ssh_only"] == "100.101.102.103"
    # As tailscale lock-ssh writes it since the filter: with sshd's own second layer.
    write(conf, '# Link-705: SSH on the Tailscale address only\nListenAddress 100.101.102.103\n'
                'Match Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers *\n')
    assert card.run()["tailscale"]["ssh_only"] == "100.101.102.103"
    for text in ('ListenAddress 100.101.102.103\nMatch Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n',
                 'ListenAddress 100.101.102.103\nMatch Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers pi\n',
                 'ListenAddress 100.101.102.103\nMatch Address "*"\n    DenyUsers *\n',
                 'ListenAddress 100.101.102.103\nMatch Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers *\n'
                 'ListenAddress 0.0.0.0\n'):
        write(conf, text)
        assert card.run()["tailscale"]["ssh_only"] == "", text
    for text in ("", "# only a comment\n", "ListenAddress 100.101.102.103\nListenAddress 100.101.102.104\n",
                 "ListenAddress 192.168.1.5\n", "ListenAddress 0.0.0.0\n", "ListenAddress fd7a::1\n",
                 "Port 22\n", "ListenAddress 100.101.102.103 extra\n", "ListenAddress\n",
                 "ListenAddress 100.101.102.103\nPort 22\n"):
        write(conf, text)
        assert card.run()["tailscale"]["ssh_only"] == "", text


def test_bridge_bind_is_all_or_a_tailscale_address(card):
    path = card.root / "run/qft8-bridge/bind"
    assert card.run()["tailscale"]["bridge_bind"] == ""
    for text, want in (("all\n", "all"), ("100.101.102.103\n", "100.101.102.103"), ("100.101.102.103", "100.101.102.103"),
                       ("192.168.1.5\n", ""), ("ALL\n", ""), ("\n", ""), ("all bad\n", "")):
        write(path, text)
        assert card.run()["tailscale"]["bridge_bind"] == want, text


@pytest.mark.parametrize("in_use, want", [("3.44", False), ("3.45", True), ("3.45.1", True), ("3.9", False),
                                          ("4.0", True), ("3.100", True), ("", False)])
def test_qft8_binds_from_3_45_on(card, in_use, want):
    if in_use:
        point_current(card, "qFT8-v%s-linux-arm64/qFT8" % in_use)
    assert card.run()["tailscale"]["qft8_binds"] is want


def test_tailscale_fallback_when_its_part_fails(card):
    code = ("import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('cs', %r)\n"
            "cs = importlib.util.module_from_spec(spec); spec.loader.exec_module(cs)\n"
            "def boom(*a): raise RuntimeError('x')\n"
            "cs.tailscale = boom\n"
            "cs.main()\n" % str(SCRIPT))
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir), "LINK705_LIB": str(card.lib)}
    # -B: no __pycache__ beside the helper, which the installer would refuse.
    r = subprocess.run([sys.executable, "-B", "-c", code], env=env, capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    t = json.loads(r.stdout)["tailscale"]
    assert t["state"] == "off" and set(t) == SHAPE["tailscale"]
    assert t["key_expiry"] == "" and t["dns_name"] == ""
    assert not (SCRIPT.parent / "__pycache__").exists()


def test_nothing_else_of_the_answer_is_printed(card):
    tailscale_on(card, dict(STATUS, Extra="LEAK-ME", Self=dict(STATUS["Self"], Secret="LEAK-ME", UserID=1234),
                            Peer={"x": {"HostName": "LEAK-ME"}}, AuthKey="LEAK-ME"))
    r = card.run_raw()
    assert "LEAK-ME" not in r.stdout


def test_tailscale_fetch_that_died_is_failed_interrupted(card):
    status = card.run_dir / "tailscale-fetch.status"
    for word in ("downloading", "checking", "installing"):
        status.write_text(word + "\n")
        t = card.run()["tailscale"]                                       # unit inactive
        assert (t["fetch"], t["fetch_reason"]) == ("failed", "interrupted"), word
        card.state("active.link705-tailscale-fetch.service", "activating\n")
        assert card.run()["tailscale"]["fetch"] == word
        (card.fakes / "active.link705-tailscale-fetch.service").unlink()
    # done is believed as it stands
    status.write_text("done\n")
    assert card.run()["tailscale"]["fetch"] == "done"
    assert "systemctl is-active link705-tailscale-fetch.service" in card.calls()


def test_a_tailscale_removing_left_by_an_earlier_build_is_no_status(card):
    # Tailscale is no longer removed from the pages: a status file that still
    # says removing is read as none, so the page is not stuck on it.
    status = card.run_dir / "tailscale-fetch.status"
    for unit in ("inactive\n", "active\n"):
        card.state("active.link705-tailscale-fetch.service", unit)
        status.write_text("removing\n")
        t = card.run()["tailscale"]
        assert (t["fetch"], t["fetch_reason"]) == ("", "")
    # qFT8's removing is its own, and still read as it stands
    (card.run_dir / "qft8-fetch.status").write_text("removing\n")
    assert card.run()["qft8"]["fetch"] == "removing"


def bind_file(card):
    return card.root / "run/qft8-bridge/bind"


def timed(card, **kw):
    t0 = time.time()
    s = card.run(timeout=30, **kw)
    assert time.time() - t0 < 8
    return s


@pytest.mark.parametrize("kind", ["fifo", "link-to-fifo", "link-to-file", "zero", "big", "directory"])
def test_bridge_bind_that_is_not_a_small_plain_file_is_empty_and_quick(card, kind):
    path = bind_file(card)
    path.parent.mkdir(parents=True)
    other = card.tmp / "other"
    if kind == "fifo":
        os.mkfifo(path)
    elif kind == "link-to-fifo":
        os.mkfifo(other)
        os.symlink(other, path)
    elif kind == "link-to-file":
        other.write_text("all\n")
        os.symlink(other, path)
    elif kind == "zero":
        os.symlink("/dev/zero", path)
    elif kind == "big":
        path.write_text("all\n" + "x" * 100000)
    else:
        path.mkdir()
    assert timed(card)["tailscale"]["bridge_bind"] == ""


@pytest.mark.parametrize("name, files", [
    ("switch", "etc/link705/tailscale"), ("network", "etc/link705/tailscale.network"),
    ("lock", "etc/ssh/sshd_config.d/10-link705-listen.conf"), ("tested", "usr/local/share/link705/tailscale.version"),
    ("net", "run/link705/net")])
def test_the_other_tailscale_files_are_read_with_care_too(card, name, files):
    tailscale_on(card)
    path = card.root / files if name != "net" else card.run_dir / "net"
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        path.unlink()
    os.mkfifo(path)
    s = timed(card)
    check_shape(s)
    path.unlink()
    os.symlink("/dev/zero", path)
    check_shape(timed(card))


@pytest.mark.parametrize("name", ["tailscale-latest", "tailscale-fetch.status", "tailscale-fetch.size"])
def test_tailscale_files_in_run_that_are_fifos_are_empty_and_quick(card, name):
    os.mkfifo(card.run_dir / name)
    t = timed(card)["tailscale"]
    assert (t["latest"], t["fetch"], t["fetch_total"]) == ("", "", None)


def test_status_that_is_deeply_nested_is_no_answer_and_asked_once(card):
    tailscale_on(card, text="[" * 200000)
    t = card.run()["tailscale"]
    assert t["state"] == "starting" and t["switch"] is True
    assert (card.fakes / "ts-calls").read_text().count("x") == 1


def test_a_status_that_hangs_skips_tailscale_bind(card):
    tailscale_on(card)
    ts = card.root / "opt/tailscale/tailscale_1.106.5_arm64/tailscale"
    ts.write_text("#!/bin/sh\nsleep 30\n")
    write(card.lib / "tailscale-bind", "#!/bin/sh\necho bind >> %s/bind-calls\nsleep 30\n" % card.fakes).chmod(0o755)
    t0 = time.time()
    s = card.run(timeout=40)
    assert time.time() - t0 < 8                                           # about one TIMEOUT
    assert s["tailscale"]["in_force"] is False
    assert not (card.fakes / "bind-calls").exists()


def test_a_stale_auth_url_is_dropped_unless_the_state_is_needs_login(card):
    for backend in ("Running", "Starting", "NeedsMachineAuth", "Stopped"):
        tailscale_on(card, dict(STATUS, BackendState=backend, AuthURL=SIGN_IN))
        assert card.run()["tailscale"]["auth_url"] == "", backend
    tailscale_on(card, dict(STATUS, BackendState="NeedsLogin", AuthURL=SIGN_IN), client=False)
    assert card.run()["tailscale"]["auth_url"] == ""                      # ap: not needs-login


NAME_253 = "a" * 63 + "." + "b" * 63 + "." + "c" * 63 + "." + "d" * 61
NAME_254 = NAME_253[:-1] + "dd"


def test_dns_name_of_253_characters_is_read_and_of_254_is_empty(card):
    assert len(NAME_253) == 253 and len(NAME_254) == 254
    assert dns_name(card, NAME_253 + ".") == NAME_253
    assert dns_name(card, NAME_254 + ".") == ""


# --- web_only: the pages answer through Tailscale only (Task 18) -------------

WEB_TABLE = ("table inet link705_web {\n"
             "\tset closed {\n"
             "\t\ttype inet_service\n"
             "\t\tflags timeout\n"
             "\t\telements = { 80 timeout 30s expires 27s }\n"
             "\t}\n\n"
             "\tchain input {\n"
             "\t\ttype filter hook input priority filter; policy accept;\n"
             "\t\tiifname != { \"tailscale0\", \"lo\" } tcp dport @closed drop\n"
             "\t}\n"
             "}\n")


def web_nft(card, text=WEB_TABLE, code=0, hang=False):
    """nft notes its arguments in nft-calls and, for -n list table inet
    link705_web, prints text and exits with code (or sleeps)."""
    card.fake("nft", "echo \"$*\" >> $D/nft-calls\n"
                     "[ \"$*\" = \"-n list table inet link705_web\" ] || exit 1\n"
                     + ("sleep 30\n" if hang else "")
                     + "cat <<'EOF'\n%sEOF\nexit %d\n" % (text, code))


def web_card(card, **kw):
    tailscale_on(card)
    write(card.root / "etc/link705/tailscale.state", "x")
    web_nft(card, **kw)


def nft_calls(card):
    p = card.fakes / "nft-calls"
    return p.read_text().splitlines() if p.exists() else []


def test_web_only_with_the_rule_and_port_80(card):
    web_card(card)
    assert card.run()["tailscale"]["web_only"] is True
    assert nft_calls(card) == ["-n list table inet link705_web"]


@pytest.mark.parametrize("elements", ["elements = { 80 timeout 30s }", "elements = { 80 expires 3s }",
                                      "elements = { 80 }", "elements = { 80, 443 }"])
def test_web_only_with_the_other_forms_of_port_80(card, elements):
    web_card(card, text=WEB_TABLE.replace("elements = { 80 timeout 30s expires 27s }", elements))
    assert card.run()["tailscale"]["web_only"] is True


def test_web_only_false_without_the_table(card):
    web_card(card, text="Error: No such file or directory\n", code=1)
    assert card.run()["tailscale"]["web_only"] is False


def test_web_only_false_for_a_set_with_no_elements(card):
    web_card(card, text=WEB_TABLE.replace("\t\telements = { 80 timeout 30s expires 27s }\n", ""))
    assert card.run()["tailscale"]["web_only"] is False


@pytest.mark.parametrize("elements", ["elements = { 8080 timeout 30s }", "elements = { 443 timeout 30s }",
                                      "elements = { 180 }", "elements = { 800, 22 }"])
def test_web_only_false_for_another_port_only(card, elements):
    web_card(card, text=WEB_TABLE.replace("elements = { 80 timeout 30s expires 27s }", elements))
    assert card.run()["tailscale"]["web_only"] is False


def test_web_only_false_without_the_drop_rule(card):
    web_card(card, text=WEB_TABLE.replace(' tcp dport @closed drop', ' tcp dport @closed accept'))
    assert card.run()["tailscale"]["web_only"] is False
    web_card(card, text=WEB_TABLE.replace('\t\tiifname != { "tailscale0", "lo" } tcp dport @closed drop\n', ""))
    assert card.run()["tailscale"]["web_only"] is False


def test_web_only_false_when_nft_is_cut_by_time(card):
    web_card(card, hang=True)
    t0 = time.time()
    s = card.run(timeout=40)
    assert time.time() - t0 < 15
    assert s["tailscale"]["web_only"] is False
    check_shape(s)


def test_web_only_false_and_nft_not_asked_with_the_switch_off(card):
    web_card(card)
    write(card.root / "etc/link705/tailscale", "off\n")
    assert card.run()["tailscale"]["web_only"] is False
    assert nft_calls(card) == []


def test_web_only_false_and_nft_not_asked_before_the_join(card):
    tailscale_on(card)
    web_nft(card)
    assert card.run()["tailscale"]["web_only"] is False
    assert nft_calls(card) == []


# --- No packet filter while Tailscale is switched off (Task 22) --------------

@pytest.mark.parametrize("switch", ["off\n", None])
def test_a_joined_card_switched_off_starts_no_nft_at_all(card, switch):
    """The pages are drawn often, and each nft start loads the kernel's
    packet filter: with the switch off card-state starts none, also on a
    joined card from the image whose SSH is locked and running."""
    web_card(card)
    if switch is None:
        (card.root / "etc/link705/tailscale").unlink()
    else:
        write(card.root / "etc/link705/tailscale", switch)
    ssh_marker(card, "ssh-login", "user=pi\n")
    card.state("active.ssh.service", "active\n")
    write(card.root / "etc/ssh/sshd_config.d/10-link705-listen.conf",
          '# Link-705: SSH on the Tailscale address only\nListenAddress 100.101.102.103\n'
          'Match Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers *\n')
    s = card.run()
    check_shape(s)
    assert s["tailscale"]["joined"] is True and s["tailscale"]["switch"] is False
    assert s["tailscale"]["web_only"] is False
    assert s["tailscale"]["ssh_only"] == "100.101.102.103"
    assert s["ssh"]["offered"] is True
    assert nft_calls(card) == []


# ---- GPS and the time server -------------------------------------------------

def load_cs():
    """card-state.py as a module, without writing bytecode beside it."""
    import importlib.util
    old = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec = importlib.util.spec_from_file_location("cs_gps_under_test", str(SCRIPT))
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
    finally:
        sys.dont_write_bytecode = old
    return m


@pytest.fixture
def cs():
    m = load_cs()
    yield m
    assert not (SCRIPT.parent / "__pycache__").exists()


def test_best_fix_prefers_3d(cs):
    a = {"path": "a", "mode": 2, "sats": 12}
    b = {"path": "b", "mode": 3, "sats": 4}
    assert cs.best_fix([a, b]) is b


def test_best_fix_sats_then_order(cs):
    a = {"path": "a", "mode": 3, "sats": 5}
    b = {"path": "b", "mode": 3, "sats": 9}
    c = {"path": "c", "mode": 3, "sats": 9}
    assert cs.best_fix([a, b, c]) is b
    assert cs.best_fix([{"path": "x", "mode": 3, "uSat": 2}, {"path": "y", "mode": 3, "uSat": 7}])["path"] == "y"
    sat = [{"used": True}, {"used": False}, {"used": True}]
    assert cs.best_fix([{"path": "x", "mode": 3, "satellites": sat},
                        {"path": "y", "mode": 3, "satellites": sat[:1]}])["path"] == "x"


def test_best_fix_none_below_2d(cs):
    assert cs.best_fix([]) is None
    assert cs.best_fix([{"path": "a", "mode": 1, "sats": 20}, {"path": "b", "mode": 0}, {"path": "c"}]) is None


def free_port():
    import socket
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def fake_gpsd(replies, hold=0.0):
    """A server on a free port: sends each of replies (bytes) on a connection,
    then waits hold seconds before closing. Returns (port, thread)."""
    import socket
    import threading
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)

    def serve():
        conn, _ = srv.accept()
        for r in replies:
            conn.sendall(r)
        time.sleep(hold)
        conn.close()
        srv.close()
    t = threading.Thread(target=serve, daemon=True)
    t.start()
    return srv.getsockname()[1], t


POLL = {"class": "POLL", "time": "2026-12-18T10:00:00Z", "active": 2,
        "tpv": [{"class": "TPV", "device": "/dev/ttyGPS0", "mode": 3, "lat": 52.1, "lon": 5.2},
                {"class": "TPV", "device": "/dev/ttyUSB1", "mode": 1}],
        "sky": [{"class": "SKY", "device": "/dev/ttyGPS0", "uSat": 9, "nSat": 12},
                {"class": "SKY", "device": "/dev/ttyUSB1", "nSat": 3}]}


def test_gpsd_report_parses_poll(cs):
    replies = [b'{"class":"VERSION","release":"3.22"}\n',
               b'{"class":"DEVICES","devices":[]}\n{"class":"WATCH","enable":true}\n',
               json.dumps(POLL).encode() + b"\n"]
    port, _ = fake_gpsd(replies, hold=3)
    t0 = time.monotonic()
    r = cs.gpsd_report(("127.0.0.1", port))
    assert time.monotonic() - t0 < 2
    assert r["answered"] is True
    by = {d["path"]: d for d in r["devices"]}
    assert set(by) == {"/dev/ttyGPS0", "/dev/ttyUSB1"}
    assert by["/dev/ttyGPS0"]["tpv"]["mode"] == 3 and by["/dev/ttyGPS0"]["sky"]["uSat"] == 9


def test_gpsd_down_reports_no_fix(cs, card):
    port = free_port()
    assert cs.gpsd_report(("127.0.0.1", port)) == {"devices": [], "answered": False}
    write(card.root / "etc/link705/gps", "on\n")
    write(card.lib / "gps", "#!/bin/sh\nprintf 'ublox\\t/dev/ttyACM0\\tu-blox 7\\ni2c\\t/dev/ttyGPS0\\tPA1010D\\n'\n")
    (card.lib / "gps").chmod(0o755)
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir), "LINK705_LIB": str(card.lib),
           "LINK705_GPSD_PORT": str(port)}
    t0 = time.monotonic()
    r = subprocess.run([sys.executable, "-B", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=30)
    assert time.monotonic() - t0 < 10
    assert r.returncode == 0 and r.stderr == ""
    g = json.loads(r.stdout)["gps"]
    assert g["switch"] is True and g["answered"] is False and g["best"] is None
    assert [s["state"] for s in g["sources"]] == ["no-data", "no-data"]
    assert [s["kind"] for s in g["sources"]] == ["ublox", "i2c"]
    assert set(g["sources"][0]) == {"kind", "path", "label", "mode", "sats", "state"}


def test_gpsd_report_survives_garbage_and_early_close(cs):
    port, _ = fake_gpsd([b"not json\n{\"class\":\"POLL\",\"tp"])
    assert cs.gpsd_report(("127.0.0.1", port)) == {"devices": [], "answered": False}


def test_gpsd_report_has_a_hard_deadline(cs):
    port, _ = fake_gpsd([b'{"class":"VERSION"}\n'] , hold=5)
    t0 = time.monotonic()
    assert cs.gpsd_report(("127.0.0.1", port), timeout=0.5)["answered"] is False
    assert time.monotonic() - t0 < 1.5


def test_gps_merges_sources_with_gpsd(cs, card, monkeypatch):
    port, _ = fake_gpsd([json.dumps(POLL).encode() + b"\n"], hold=3)
    monkeypatch.setattr(cs, "ROOT", str(card.root))
    monkeypatch.setattr(cs, "LIB", str(card.lib))
    monkeypatch.setenv("LINK705_GPSD_PORT", str(port))
    write(card.root / "etc/link705/gps", "on\n")
    write(card.root / "etc/link705/gps.env", "GPS_PORT=/dev/ttyUSB1\n")
    write(card.lib / "gps", "#!/bin/sh\nprintf 'i2c\\t/dev/ttyGPS0\\tPA1010D\\nchosen\\t/dev/ttyUSB1\\tmine\\nublox\\t/dev/ttyACM0\\tu-blox\\n'\n")
    (card.lib / "gps").chmod(0o755)
    g = cs.gps()
    st = {s["path"]: s for s in g["sources"]}
    assert st["/dev/ttyGPS0"]["state"] == "fix" and st["/dev/ttyGPS0"]["sats"] == 9
    assert st["/dev/ttyUSB1"]["state"] == "no-signal"
    assert st["/dev/ttyACM0"]["state"] == "no-data"
    assert g["best"]["path"] == "/dev/ttyGPS0" and g["lat"] == 52.1 and g["lon"] == 5.2
    assert g["port"] == "/dev/ttyUSB1" and g["answered"] is True and g["grid"] == ""


def test_gps_switch_off_contacts_nothing(card):
    # A listening server would accept one connection: it must stay unconnected.
    import socket
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    srv.settimeout(0.01)
    write(card.lib / "gps", "#!/bin/sh\necho called >> %s/gps-called\n" % card.tmp)
    (card.lib / "gps").chmod(0o755)
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir), "LINK705_LIB": str(card.lib),
           "LINK705_GPSD_PORT": str(srv.getsockname()[1])}
    r = subprocess.run([sys.executable, "-B", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=30)
    assert r.returncode == 0
    g = json.loads(r.stdout)["gps"]
    assert g["switch"] is False and g["answered"] is False and g["sources"] == [] and g["best"] is None
    with pytest.raises(socket.timeout):
        srv.accept()
    srv.close()
    assert not (card.tmp / "gps-called").exists()


CHRONY_LINE = "A9FE0101,GPS,1,1766052000.123456789,0.000012345,-0.000003210,0.000100000,1.234,0.001,0.5,0.01,0.2,64.0,Normal\n"


def test_chrony_tracking_csv(cs, card, monkeypatch):
    card.fake("chronyc", 'echo "chronyc $*" >> "$D/calls"\nprintf %s\n' % repr(CHRONY_LINE.rstrip("\n")))
    monkeypatch.setenv("PATH", "%s:/usr/bin:/bin" % card.fakes)
    monkeypatch.setattr(cs, "_dead", set())
    t = cs.chrony_tracking()
    assert t == {"refid": "GPS", "stratum": 1, "offset": 0.000012345, "synced": True}
    assert "chronyc -c tracking" in card.calls()


def test_chrony_unsynced_stratum16(cs, card, monkeypatch):
    card.fake("chronyc", "echo '00000000,,0,0.000000000,0.000000000,0.000000000,0.000000000,0.000,0.000,0.00,0.00,0.0,0.0,Not synchronised'\n")
    monkeypatch.setenv("PATH", "%s:/usr/bin:/bin" % card.fakes)
    monkeypatch.setattr(cs, "_dead", set())
    assert cs.chrony_tracking()["synced"] is False
    card.fake("chronyc", "echo '00000000,,16,0,0,0,0,0,0,0,0,0,0,Not synchronised'\n")
    assert cs.chrony_tracking()["synced"] is False and cs.chrony_tracking()["stratum"] == 16


def test_chrony_nan_offset_is_not_synced(cs, card, monkeypatch):
    card.fake("chronyc", "echo 'A9FE0101,GPS,1,1,nan,0,0,0,0,0,0,0,0,Normal'\n")
    monkeypatch.setenv("PATH", "%s:/usr/bin:/bin" % card.fakes)
    monkeypatch.setattr(cs, "_dead", set())
    assert cs.chrony_tracking() == {"synced": False}


def test_chrony_missing_or_garbage_is_not_synced(cs, card, monkeypatch):
    monkeypatch.setenv("PATH", str(card.fakes / "none"))
    monkeypatch.setattr(cs, "_dead", set())
    assert cs.chrony_tracking() == {"synced": False}
    card.fake("chronyc", "echo garbage\n")
    monkeypatch.setenv("PATH", "%s:/usr/bin:/bin" % card.fakes)
    monkeypatch.setattr(cs, "_dead", set())
    assert cs.chrony_tracking() == {"synced": False}


def test_timeserver_section_reads_tracking_even_when_off(card):
    card.fake("chronyc", "echo 'A9FE0101,GPS,1,1,0.0001,0,0,0,0,0,0,0,0,Normal'\n")
    t = card.run()["timeserver"]
    assert t["switch"] is False and t["tracking"]["synced"] is True
    write(card.root / "etc/link705/timeserver", "on\n")
    assert card.run()["timeserver"]["switch"] is True


@pytest.mark.parametrize("cmdline, pps, i2c3, want", [
    ("console=tty1 root=/dev/mmcblk0p2", True, True, True),
    # the Pi's serial port is no GPS source: its console does not matter
    ("console=serial0,115200 console=tty1", True, True, True),
    ("console=ttyS0,115200 8250.nr_uarts=0", True, True, True),
    ("console=tty1", False, True, False),
    ("console=tty1", True, False, False),
    ("console=tty1", False, False, False)])
def test_boot_ready_is_pps_and_i2c_bus_3(cs, card, monkeypatch, cmdline, pps, i2c3, want):
    monkeypatch.setattr(cs, "ROOT", str(card.root))
    write(card.root / "proc/cmdline", cmdline + "\n")
    if pps:
        write(card.root / "dev/pps0", "")
    if i2c3:
        write(card.root / "dev/i2c-3", "")
    assert cs.boot_ready() is want


def test_gps_sources_drop_a_serial_kind(cs, card, monkeypatch):
    # The Pi's serial port is no GPS source: a "serial" line (an older helper)
    # is not shown.
    monkeypatch.setattr(cs, "LIB", str(card.lib))
    write(card.lib / "gps", "#!/bin/sh\nprintf 'serial\\t/dev/ttyAMA0\\tPi serial\\ni2c\\t/dev/ttyGPS0\\tPA1010D\\n'\n")
    (card.lib / "gps").chmod(0o755)
    assert [s["path"] for s in cs.gps_sources()] == ["/dev/ttyGPS0"]


def test_gps_fallback_when_its_part_fails(card):
    code = ("import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('cs', %r)\n"
            "cs = importlib.util.module_from_spec(spec); spec.loader.exec_module(cs)\n"
            "def boom(*a): raise RuntimeError('x')\n"
            "cs.gps = boom; cs.timeserver = boom\n"
            "cs.main()\n" % str(SCRIPT))
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir), "LINK705_LIB": str(card.lib)}
    r = subprocess.run([sys.executable, "-B", "-c", code], env=env, capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    s = json.loads(r.stdout)
    assert s["gps"]["switch"] is False and set(s["gps"]) == SHAPE["gps"]
    assert s["timeserver"] == {"switch": False, "tracking": {"synced": False}}


# --- the update part ---
INFO = "usr/local/share/link705/image-info"
CARD_VERSION = "usr/local/share/link705/version"


def test_update_part_of_a_card_with_nothing_looked_up(card):
    write(card.root / INFO, "x\n")
    write(card.root / CARD_VERSION, "1.3\n")
    u = card.run()["update"]
    assert u == {"version": "1.3", "latest": "", "tag": "", "has_file": False, "latest_age": None,
                 "notes": "", "newer": False, "installer_card": False, "fetch": "", "fetch_reason": "",
                 "fetch_bytes": None, "fetch_total": None, "pending": False, "switch": False,
                 "betas": False}


def test_update_switch_is_on_only_with_a_plain_file_saying_on(card):
    f = card.root / "etc/link705/updates"
    assert card.run()["update"]["switch"] is False
    write(f, "on\n")
    assert card.run()["update"]["switch"] is True
    for text in ("off\n", "", "On\n", " on\n"):
        write(f, text)
        assert card.run()["update"]["switch"] is False, text
    f.unlink()
    (card.root / "etc/link705/updates.target").write_text("on\n")
    f.symlink_to("updates.target")
    assert card.run()["update"]["switch"] is False


@pytest.mark.parametrize("version,word,want", [
    ("1.3", None, False), ("1.3-beta1", None, True), ("1.3-beta2+abc1234", None, True),
    ("1.3", "on\n", True), ("1.3-beta1", "off\n", False),
    ("1.3", "bogus\n", False), ("1.3-beta1", "bogus\n", True), ("1.3-beta1", "", True),
    ("", None, False), ("1.3-rc1", None, False),
])
def test_update_betas_is_the_file_else_on_for_a_card_on_a_beta(card, version, word, want):
    if version:
        write(card.root / "usr/local/share/link705/version", version + "\n")
    if word is not None:
        write(card.root / "etc/link705/update-betas", word)
    assert card.run()["update"]["betas"] is want


def test_update_betas_reads_no_link(card):
    write(card.root / "usr/local/share/link705/version", "1.3\n")
    (card.root / "etc/link705").mkdir(parents=True, exist_ok=True)
    (card.root / "etc/link705/betas.target").write_text("on\n")
    (card.root / "etc/link705/update-betas").symlink_to("betas.target")
    assert card.run()["update"]["betas"] is False


@pytest.mark.parametrize("release,cardv,want", [
    ("1.4", "1.3", True), ("1.3", "1.3", False), ("1.3", "1.3+abc1234", True), ("1.3", "1.4", False),
    ("1.10", "1.9", True), ("1.3.1", "1.3", True), ("1.3", "1.3.0", False), ("1.4", "1.5+x", False),
    ("1.4", "1.3+x", True), ("1.4", "bogus", False), ("", "1.3", False), ("1.4", "", False),
    # Betas, as update.sh's is_newer: a release after its betas, betas in
    # their order, nothing but -beta<k> (1 to 99, lower case).
    ("1.3-beta1", "1.2", True), ("1.3", "1.3-beta2", True), ("1.3-beta2", "1.3-beta1", True),
    ("1.3-beta1", "1.3-beta2", False), ("1.3-beta1", "1.3", False), ("1.3-beta2", "1.3-beta2", False),
    ("1.3-beta2", "1.3-beta2+x", True), ("1.3-beta10", "1.3-beta9", True), ("1.3.0-beta1", "1.3-beta1", False),
    ("1.3.1-beta1", "1.3", True), ("1.2.9", "1.3-beta1", False), ("1.3-Beta1", "1.2", False),
    ("1.3-beta0", "1.2", False), ("1.3-beta100", "1.2", False), ("1.3-beta01", "1.2", False),
    ("1.3", "1.3-Beta1", False)])
def test_update_newer(card, release, cardv, want):
    write(card.root / CARD_VERSION, cardv + "\n")
    if release:
        write(card.run_dir / "update-latest", "%s\nv%s-build.7\nfile\n" % (release, release))
    assert card.run()["update"]["newer"] is want


def test_update_latest_file_is_read_in_three_lines(card):
    f = card.run_dir / "update-latest"
    write(f, "1.4\nv1.4-build.12\nfile\n")
    t = time.time() - 120
    os.utime(f, (t, t))
    u = card.run()["update"]
    assert (u["latest"], u["tag"], u["has_file"]) == ("1.4", "v1.4-build.12", True)
    assert 118 <= u["latest_age"] <= 125
    write(f, "1.4\nv1.4-build.12\nnofile\n")
    u = card.run()["update"]
    assert (u["latest"], u["tag"], u["has_file"]) == ("1.4", "v1.4-build.12", False)
    for text in ("1.4\nv1.4-build.x; rm\nfile\n",
                 "1.4\n<b>\nfile\n", "1.4\n"):
        write(f, text)
        u = card.run()["update"]
        assert u["tag"] == "", text
        assert u["has_file"] is False, text
    write(f, "")
    u = card.run()["update"]
    assert (u["latest"], u["tag"], u["has_file"]) == ("", "", False)
    assert isinstance(u["latest_age"], int)


def test_update_latest_file_with_a_beta(card):
    f = card.run_dir / "update-latest"
    write(f, "1.3-beta2\nv1.3-beta2-build.31\nfile\n")
    u = card.run()["update"]
    assert (u["latest"], u["tag"], u["has_file"]) == ("1.3-beta2", "v1.3-beta2-build.31", True)
    for text in ("1.3-Beta2\nv1.3-Beta2-build.31\nfile\n", "1.3-rc1\nv1.3-rc1-build.31\nfile\n"):
        write(f, text)
        u = card.run()["update"]
        assert (u["latest"], u["tag"], u["has_file"]) == ("", "", False), text


def test_update_notes_are_bounded(card):
    write(card.run_dir / "update-notes", "x" * 20000)
    n = card.run()["update"]["notes"]
    assert n == "" or len(n) <= 8192
    write(card.run_dir / "update-notes", "Fixes\n- a\n")
    assert card.run()["update"]["notes"] == "Fixes\n- a\n"


def test_update_installer_card_is_one_without_image_info(card):
    assert card.run()["update"]["installer_card"] is True
    write(card.root / INFO, "x\n")
    assert card.run()["update"]["installer_card"] is False


def test_update_pending_is_the_marker(card):
    assert card.run()["update"]["pending"] is False
    write(card.root / "var/lib/link705/update-pending", "standby\n")
    assert card.run()["update"]["pending"] is True


def test_update_version_follows_the_card_version_rule(card):
    assert card.run()["update"]["version"] == ""
    write(card.root / CARD_VERSION, "1.3+abc1234\n")
    assert card.run()["update"]["version"] == "1.3+abc1234"
    write(card.root / CARD_VERSION, "1.3; rm -rf /\n")
    assert card.run()["update"]["version"] == ""


def test_update_killed_run_is_reported_failed(card):
    status = card.run_dir / "update.status"
    status.write_text("downloading\n")
    card.state("active.link705-update.service", "inactive\n")
    u = card.run()["update"]
    assert (u["fetch"], u["fetch_reason"]) == ("failed", "interrupted")
    card.state("active.link705-update.service", "active\n")
    assert card.run()["update"]["fetch"] == "downloading"
    status.write_text("failed: installing: no internet\n")
    u = card.run()["update"]
    assert (u["fetch"], u["fetch_reason"]) == ("failed", "installing: no internet")


def test_update_progress_counts_the_update_file_in_its_staging(card):
    staging = card.root / "var/lib/link705/staging-update"
    write(staging / "link705-1.4-update.tar.gz", "x" * 10)
    write(staging / "qFT8-v3.40-linux-arm64.tar.gz", "y" * 5)
    write(card.run_dir / "update.size", "1000\n")
    u = card.run()["update"]
    assert (u["fetch_bytes"], u["fetch_total"]) == (10, 1000)


def test_update_fallback_when_its_part_fails(card):
    code = ("import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('card_state', sys.argv[1])\n"
            "m = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(m)\n"
            "def broken():\n"
            "    raise RuntimeError('broken')\n"
            "m.update = broken\n"
            "m.main()\n")
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir),
           "LINK705_SERIAL_DIRS": "%s %s" % (card.by_id, card.by_path)}
    r = subprocess.run([sys.executable, "-B", "-c", code, str(SCRIPT)], env=env, capture_output=True,
                       text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    s = json.loads(r.stdout)
    check_shape(s)
    assert s["update"]["fetch"] == "" and s["update"]["newer"] is False
    assert s["update"]["installer_card"] is False and s["update"]["latest_age"] is None


# TCIBridge (beta): the program the TCI tab installs, and the choice.

TB_EMPTY = {"installed": False, "version": "", "pinned": "", "chosen": False, "fetch": "",
            "fetch_reason": "", "fetch_bytes": None, "fetch_total": None, "rig": "", "port": "",
            "present": False}
TB_V = "1.0.6-link705.1"
TB_DROPIN = "etc/systemd/system/link705-tci.service.d/tcibridge.conf"


def tb_install(card, version=TB_V):
    home = card.root / "opt/link705-tcibridge" / version
    write(home / "tci-bridge", "x").chmod(0o755)
    for f in ("rigctl", "rigctld"):                 # the card's own Hamlib
        write(card.lib / "hamlib" / f, "x").chmod(0o755)
    link = card.root / "opt/link705-tcibridge/current"
    if link.is_symlink():
        link.unlink()
    link.symlink_to(version)
    return home


def test_tcibridge_on_a_card_without_it(card):
    assert card.run()["tcibridge"] == TB_EMPTY


def test_tcibridge_saved_settings_are_nothing_of_it_on_the_card(card):
    # "tcibridge remove" refuses a card that has only these: the page must not offer it.
    write(card.root / "etc/link705/tcibridge.json", json.dumps(TB_CONFIG))
    card.saved_radio()
    assert card.run()["tcibridge"] == TB_EMPTY


def test_tcibridge_installed_needs_its_program_and_the_cards_hamlib(card):
    home = tb_install(card)
    t = card.run()["tcibridge"]
    assert t["installed"] is True and t["version"] == TB_V and t["present"] is True and t["chosen"] is False
    for f in ("rigctl", "rigctld"):
        (card.lib / "hamlib" / f).chmod(0o644)
        assert card.run()["tcibridge"]["installed"] is False, f
        (card.lib / "hamlib" / f).chmod(0o755)
    (home / "tci-bridge").unlink()
    t = card.run()["tcibridge"]
    assert t["installed"] is False and t["present"] is True


def test_tcibridge_version_is_the_name_current_points_at_when_it_is_a_version(card):
    tb_install(card, "not-a-version")
    t = card.run()["tcibridge"]
    assert t["version"] == "" and t["installed"] is True
    tb_install(card, "1.0.7-link705.12")
    assert card.run()["tcibridge"]["version"] == "1.0.7-link705.12"


def test_tcibridge_pinned_version(card):
    write(card.root / "usr/local/share/link705/tcibridge.version", TB_V + "\n")
    assert card.run()["tcibridge"]["pinned"] == TB_V
    write(card.root / "usr/local/share/link705/tcibridge.version", "1.0.6\n")
    assert card.run()["tcibridge"]["pinned"] == ""


def test_tcibridge_chosen_is_the_drop_in_as_a_plain_file(card):
    d = write(card.root / TB_DROPIN, "[Service]\n")
    t = card.run()["tcibridge"]
    assert t["chosen"] is True and t["present"] is True and t["installed"] is False
    d.unlink()
    d.symlink_to("/nonexistent")
    t = card.run()["tcibridge"]
    assert t["chosen"] is False and t["present"] is True


def test_tcibridge_fetch_status_bytes_and_total(card):
    card.state("active.link705-tcibridge-fetch.service", "activating")
    write(card.run_dir / "tcibridge-fetch.status", "downloading\n")
    write(card.run_dir / "tcibridge-fetch.size", "9000000\n")
    write(card.root / ("var/lib/link705/staging-tcibridge/link705-tcibridge-%s-arm64.tar.gz" % TB_V), "x" * 1234)
    t = card.run()["tcibridge"]
    assert (t["fetch"], t["fetch_bytes"], t["fetch_total"]) == ("downloading", 1234, 9000000)
    # The unit gone while the status still says downloading: cut short.
    card.state("active.link705-tcibridge-fetch.service", "inactive")
    t = card.run()["tcibridge"]
    assert (t["fetch"], t["fetch_reason"]) == ("failed", "interrupted")
    write(card.run_dir / "tcibridge-fetch.status", "failed: the download of x failed: is there internet?\n")
    t = card.run()["tcibridge"]
    assert (t["fetch"], t["fetch_reason"]) == ("failed", "the download of x failed: is there internet?")
    write(card.run_dir / "tcibridge-fetch.status", "done\n")
    assert card.run()["tcibridge"]["fetch"] == "done"


TB_CONFIG = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "baud_rate": 9600,
             "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B"}


def test_tcibridge_radio_comes_from_its_running_settings_alone(card):
    write(card.root / TB_DROPIN, "[Service]\n")
    write(card.root / "etc/link705/tcibridge.json", json.dumps(TB_CONFIG))
    t = card.run()["tcibridge"]
    assert (t["rig"], t["port"]) == ("", "")
    write(card.root / "run/link705-tci/tcibridge/config.json", json.dumps(TB_CONFIG))
    t = card.run()["tcibridge"]
    assert (t["rig"], t["port"]) == ("Lab599 TX-500MP", "/dev/ttySC1")
    write(card.root / "run/link705-tci/tcibridge/config.json", json.dumps(
        dict(TB_CONFIG, rig_name="QRP Labs QMX", serial_port="/run/link705-tci/ports/usb-QMX")))
    t = card.run()["tcibridge"]
    assert (t["rig"], t["port"]) == ("QRP Labs QMX", "/dev/serial/by-id/usb-QMX")
    write(card.root / "run/link705-tci/tcibridge/config.json", json.dumps(
        dict(TB_CONFIG, serial_port="/dev/ttyUSB0")))
    assert card.run()["tcibridge"]["port"] == "/dev/ttyUSB0"


@pytest.mark.parametrize("text", ["not json", "[1]", '{"rig_name": 5, "serial_port": 7}',
                                  json.dumps({"rig_name": "x" * 101, "serial_port": "relative"}),
                                  json.dumps({"rig_name": "a\nb", "serial_port": "/dev/tty x"}),
                                  json.dumps(TB_CONFIG) + " " * 5000])
def test_tcibridge_settings_that_are_not_his_give_no_radio(card, text):
    write(card.root / TB_DROPIN, "[Service]\n")
    write(card.root / "run/link705-tci/tcibridge/config.json", text)
    t = card.run()["tcibridge"]
    assert (t["rig"], t["port"]) == ("", "")


def test_tcibridge_settings_are_not_read_through_a_link(card):
    write(card.root / TB_DROPIN, "[Service]\n")
    real = write(card.root / "elsewhere/config.json", json.dumps(TB_CONFIG))
    run = card.root / "run/link705-tci/tcibridge"
    run.mkdir(parents=True)
    (run / "config.json").symlink_to(real)
    assert card.run()["tcibridge"]["rig"] == ""
    (run / "config.json").unlink()
    run.rmdir()
    run.symlink_to(real.parent)
    assert card.run()["tcibridge"]["rig"] == ""


def test_with_tcibridge_chosen_the_tci_part_names_only_its_port(card):
    # The card's own server serves nothing; the GPS page still has to know
    # which port the radio is on.
    card.saved_radio(serial_port="/dev/ttySC0")
    write(card.root / "dev/ttySC0", "")
    config = write(card.root / "run/link705-tci/tcibridge/config.json", json.dumps(TB_CONFIG))
    assert card.run()["tci"]["name"] == "Lab599 TX-500MP"          # not chosen: the card's own server
    write(card.root / TB_DROPIN, "[Service]\n")
    s = card.run()
    assert s["tci"] == dict(TCI_EMPTY, cat_device="/dev/ttySC1", cat_baud=9600, place="radio B")
    assert {"/dev/ttySC0", "/dev/ttySC1"} <= set(s["gps"]["radio_ports"])
    config.write_text("{}")
    assert card.run()["tci"] == TCI_EMPTY


def test_tcibridge_fallback_when_its_part_fails(card):
    code = ("import importlib.util, sys\n"
            "spec = importlib.util.spec_from_file_location('card_state', sys.argv[1])\n"
            "m = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(m)\n"
            "def broken():\n"
            "    raise RuntimeError('broken')\n"
            "m.tcibridge = broken\n"
            "m.main()\n")
    env = {"PATH": "%s:/usr/bin:/bin" % card.fakes, "LINK705_ROOT": str(card.root),
           "LINK705_RUN": str(card.run_dir), "LINK705_LIB": str(card.lib),
           "LINK705_SERIAL_DIRS": "%s %s" % (card.by_id, card.by_path)}
    out = subprocess.run([sys.executable, "-B", "-c", code, str(SCRIPT)], capture_output=True, text=True,
                         env=env, timeout=60)
    assert out.returncode == 0, out.stderr
    assert json.loads(out.stdout)["tcibridge"] == TB_EMPTY


# The Radio tab's "Rig Status" while TCIBridge runs: its own words, asked of
# its own page on the card.

def tb_running(card):
    write(card.root / TB_DROPIN, "[Service]\n")
    write(card.root / "run/link705-tci/tcibridge/config.json", json.dumps(TB_CONFIG))


def answering(body, head=b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n",
              close=True):
    """A page on a port of this computer that answers one request so: (port,
    what it was asked, a call that ends it)."""
    import socket
    import threading
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    srv.settimeout(20)
    asked = []

    def serve():
        try:
            conn, _ = srv.accept()
        except OSError:
            return
        with conn:
            conn.settimeout(5)
            try:
                asked.append(conn.recv(4096))
                conn.sendall(head + body)
                if not close:
                    conn.recv(1)            # holds the connection until the asker goes
            except OSError:
                pass
    t = threading.Thread(target=serve, daemon=True)
    t.start()

    def end():
        srv.close()
        t.join(10)
    return srv.getsockname()[1], asked, end


def test_rig_status_is_tcibridges_own_words_while_it_runs(card):
    tb_running(card)
    # A word of the card's own server left beside it does not count.
    write(card.root / "run/link705-tci/rig-status", "connected\n")
    port, asked, end = answering(b'{"status":"Connected (Lab599 TX-500MP)","config":{}}')
    try:
        s = card.run("--rig-status", env={"LINK705_TCIBRIDGE_PORT": str(port)})
    finally:
        end()
    assert s == {"rig_status": {"text": "Connected (Lab599 TX-500MP)", "word": "", "name": "", "service": "tci"}}
    assert asked[0].startswith(b"GET /api/status HTTP/1.0\r\n")


def test_rig_status_reads_an_answer_whose_connection_stays_open(card):
    tb_running(card)
    port, _, end = answering(b'{"status":"Disconnected from rig"}', close=False)
    try:
        s = card.run("--rig-status", env={"LINK705_TCIBRIDGE_PORT": str(port)})
    finally:
        end()
    assert s["rig_status"]["text"] == "Disconnected from rig"


@pytest.mark.parametrize("head,body", [
    (b"HTTP/1.1 404 Not Found\r\n\r\n", b'{"status":"Connected (X)"}'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b"not json"),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'["status"]'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'{"status":7}'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'{"status":""}'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'{"status":"a\\u001bb"}'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'{"status":"' + b"x" * 201 + b'"}'),
    (b"HTTP/1.1 200 OK\r\n\r\n", b'{"status":"ok","more":"' + b"x" * 9000 + b'"}'),
])
def test_rig_status_takes_no_other_answer_of_tcibridge(card, head, body):
    tb_running(card)
    port, _, end = answering(body, head)
    try:
        s = card.run("--rig-status", env={"LINK705_TCIBRIDGE_PORT": str(port)})
    finally:
        end()
    assert s == {"rig_status": {"text": "", "word": "", "name": "", "service": "tci"}}


def test_rig_status_without_an_answer_of_tcibridge(card):
    tb_running(card)
    import socket
    with socket.socket() as probe:               # a port nothing listens on
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    s = card.run("--rig-status", env={"LINK705_TCIBRIDGE_PORT": str(port)})
    assert s == {"rig_status": {"text": "", "word": "", "name": "", "service": "tci"}}


def test_tcibridge_chosen_but_not_running_is_not_asked(card):
    write(card.root / TB_DROPIN, "[Service]\n")
    write(card.root / "run/link705-varanny/serving", SERVING)
    write(card.root / "run/link705-varanny/rig-status", "connected\n")
    assert card.run()["rig_status"] == {"text": "", "word": "connected", "name": "QRP Labs QMX+",
                                        "service": "varanny"}
