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
        self.set_ap("Link-705", "abcdefgh")

    def fake(self, name, body):
        p = self.fakes / name
        p.write_text("#!/bin/sh\nD=%s\n%s" % (self.fakes, body))
        p.chmod(0o755)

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

    def run(self, *args, path=None, timeout=60, monotonic=None):
        r = self.run_raw(*args, path=path, timeout=timeout, monotonic=monotonic)
        assert r.returncode == 0, r.stderr
        assert r.stderr == ""
        return json.loads(r.stdout)

    def run_raw(self, *args, path=None, timeout=60, monotonic=None):
        """The run itself (subprocess.CompletedProcess, text), unchecked."""
        env = {
            "PATH": path if path is not None else "%s:/usr/bin:/bin" % self.fakes,
            "LINK705_ROOT": str(self.root),
            "LINK705_RUN": str(self.run_dir),
            "LINK705_SERIAL_DIRS": "%s %s" % (self.by_id, self.by_path),
        }
        if monotonic is not None:
            env["LINK705_MONOTONIC"] = str(monotonic)
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=env, capture_output=True,
                              text=True, timeout=timeout)


@pytest.fixture
def card(tmp_path):
    return Card(tmp_path)


TOP = {"card", "hosts", "radio", "models", "ports", "modes", "bridge", "qft8", "network",
       "default_login", "default_login_user", "ssh"}
SHAPE = {
    "radio": {"model", "cat_device", "cat_baud", "gps_device", "check"},
    "modes": {"bridge", "emulator", "bridge_error", "emulator_error"},
    "bridge": {"name", "name_own", "name_set", "has_password", "tx_volume"},
    "qft8": {"installed", "fetch", "fetch_reason", "version", "previous", "tested", "latest",
             "latest_age", "unpacked", "fetch_bytes", "fetch_total", "present"},
    "network": {"on", "name", "mode", "ap_name", "ap_password", "ap_default_password", "saved", "nearby", "mdns"},
    "ssh": {"offered", "user", "on", "generated"},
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
        "qft8_radio_type": "TX-500",
        "notes": ["On the radio, select DIG by hand. qFT8 never selects a mode with the TX-500 type.",
                  "Never select a CW mode in qFT8. The radio transmits continuously in CW and CW-R."]}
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
    card.config(cat_device=cat, gps_device="/dev/serial/by-id/usb-gone-if00")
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
    card.config(cat_device=str(card.dev / "ttyUSB5"), gps_device=str(card.dev / "nope"))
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
    card made from the image, /etc/link705/ssh-login: card-state accepts what
    it prints, and with the login's password locked, as the first boot leaves
    it, the box is offered with SSH off and nothing generated. The first boot
    writes no default-login any more: that was the public password's record
    on images up to 1.0-Beta2."""
    fb = (REPO / "image" / "link705-firstboot.sh").read_text()
    lines = [l.strip() for l in fb.splitlines() if l.strip().startswith("printf 'user=")]
    assert len(lines) == 1, lines
    cmd, sep, target = lines[0].rpartition(" > ")
    assert sep and target == "/etc/link705/ssh-login"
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
