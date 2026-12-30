"""The host name, the networks and the Mac's inputs.

The programs of macOS are pretended: recorded texts and small shell scripts.
"""
import fcntl
import os
import shlex
import signal
import subprocess
import sys
import threading
import time

import pytest
from conftest import ROOT

from link705station import paths as P
from link705station import system

IFCONFIG = """\
lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
\tinet 127.0.0.1 netmask 0xff000000
\tinet6 ::1 prefixlen 128
\tinet6 fe80::1%lo0 prefixlen 64 scopeid 0x1
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
\tether 00:00:5e:00:53:01
\tinet6 fe80::1:2:3:4%en0 prefixlen 64 secured scopeid 0x18
\tinet 192.168.1.20 netmask 0xffffff00 broadcast 192.168.1.255
\tinet6 2001:db8:1:2::20 prefixlen 64 autoconf secured
\tinet6 2001:db8:1:2::21 prefixlen 64 deprecated autoconf temporary
\tstatus: active
en5: flags=8822<BROADCAST,SMART,SIMPLEX,MULTICAST> mtu 1500
\tinet 10.9.9.9 netmask 0xffffff00 broadcast 10.9.9.255
utun5: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
\tinet 100.100.1.2 --> 100.100.1.2 netmask 0xffffffff
\tinet6 fd7a:115c:a1e0::1 prefixlen 48
"""

IP_ADDR = """\
1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever
1: lo    inet6 ::1/128 scope host \\       valid_lft forever preferred_lft forever
2: eth0    inet 192.168.1.30/24 brd 192.168.1.255 scope global dynamic eth0\\       valid_lft 9sec
2: eth0    inet6 2001:db8::30/64 scope global dynamic \\       valid_lft 9sec
2: eth0    inet6 fe80::1/64 scope link \\       valid_lft forever
5: tailscale0    inet 100.100.1.3/32 scope global tailscale0\\       valid_lft forever
"""


def program(path, body):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o755)
    return str(path)


def prints(path, text):
    recorded = path.with_suffix(".txt")
    recorded.parent.mkdir(parents=True, exist_ok=True)
    recorded.write_text(text)
    return program(path, f"cat {shlex.quote(str(recorded))}\n")


@pytest.fixture
def mac(tmp_path, monkeypatch):
    # The Mac's log is under HOME.
    monkeypatch.setenv("HOME", str(tmp_path / "me"))
    monkeypatch.setattr(system, "MAC", True)
    monkeypatch.setattr(system, "IFCONFIG", prints(tmp_path / "bin" / "ifconfig", IFCONFIG))
    monkeypatch.setattr(system, "SCUTIL", program(tmp_path / "bin" / "scutil",
                                                  '[ "$*" = "--get LocalHostName" ] && echo Shack-Mac\n'))


def mac_paths(home, tmp_path, tool):
    """Paths of the Mac, with `tool` as the body of HOME/tools/link705-mac."""
    (home / "share" / "kind").write_text("mac\n")
    program(home / "tools" / "link705-mac", tool)
    return P.open_paths(home, tmp_path / "settings", tmp_path / "run")


def tool(tmp_path, sounds="printf 'a\\tb\\tc\\n'", ports="true"):
    log = shlex.quote(str(tmp_path / "log"))
    return (f'echo "$@" >> {log}\ncase "$1" in\n'
            f' sounds) {sounds} ;;\n ports) cd "$2" || exit 1; {ports} ;;\nesac\n')


def test_host_name_is_the_first_label(monkeypatch):
    monkeypatch.setattr(system, "MAC", False)
    monkeypatch.setattr(system.socket, "gethostname", lambda: "shack-pi.lan.example")
    assert system.host_name() == "shack-pi"


def test_host_name_on_the_mac_asks_scutil(mac):
    assert system.host_name() == "Shack-Mac"


def test_a_mac_whose_scutil_says_nothing_has_the_sockets_name(mac, monkeypatch):
    monkeypatch.setattr(system, "SCUTIL", "/nowhere/scutil")
    monkeypatch.setattr(system.socket, "gethostname", lambda: "other.local")
    assert system.host_name() == "other"


def test_networks_from_ifconfig(mac):
    assert system.networks() == ["192.168.1.0/24", "2001:db8:1:2::/64"]


def test_the_macs_addresses_are_without_loopback_and_link_local(mac):
    assert system.addresses() == ["192.168.1.20", "100.100.1.2",
                                  "2001:db8:1:2::20",
                                  "2001:db8:1:2::21", "fd7a:115c:a1e0::1"]


def test_addresses_on_linux_are_those_ip_lists(tmp_path, monkeypatch):
    monkeypatch.setattr(system, "MAC", False)
    monkeypatch.setattr(system, "IP", prints(tmp_path / "bin" / "ip", IP_ADDR))
    assert system.addresses() == ["192.168.1.30", "100.100.1.3", "2001:db8::30"]
    assert system.networks() == []
    monkeypatch.setattr(system, "IP", "/nowhere/ip")
    assert system.addresses() == []


def test_the_mac_brings_sounds_networks_and_ports_up_to_date(mac, home, tmp_path):
    paths = mac_paths(home, tmp_path, tool(tmp_path, ports="ln -sf /dev/null cu.one"))
    system.refresh_inputs(paths)
    assert (paths.run / "sounds").read_text() == "a\tb\tc\n"
    assert (paths.run / "networks").read_text() == "192.168.1.0/24\n2001:db8:1:2::/64\n"
    assert [p.name for p in (paths.run / "ports").iterdir()] == ["cu.one"]
    assert (tmp_path / "log").read_text() == f"sounds\nports {paths.run}/ports\n"


def test_sounds_that_fail_leave_an_empty_file(mac, home, tmp_path):
    paths = mac_paths(home, tmp_path, tool(tmp_path, sounds="echo half; exit 1"))
    (paths.run / "sounds").write_text("stale\n")
    system.refresh_inputs(paths)
    assert (paths.run / "sounds").read_text() == ""


def test_a_mac_without_the_tool_has_no_sounds(mac, home, tmp_path):
    (home / "share" / "kind").write_text("mac\n")
    paths = P.open_paths(home, tmp_path / "settings", tmp_path / "run")
    system.refresh_inputs(paths)
    assert (paths.run / "sounds").read_text() == ""
    assert (paths.run / "ports").is_dir()


def test_two_refreshes_at_once_run_the_tools_once(mac, home, tmp_path):
    gate = shlex.quote(str(tmp_path / "go"))
    paths = mac_paths(home, tmp_path, tool(tmp_path, sounds=f"while [ ! -e {gate} ]; do sleep 0.02; done; echo x"))
    seen = []

    def one():
        system.refresh_inputs(paths)
        seen.append((paths.run / "sounds").read_text())

    first, second = threading.Thread(target=one), threading.Thread(target=one)
    first.start()
    wait_for(lambda: (tmp_path / "log").exists())
    second.start()
    time.sleep(0.5)
    assert seen == []                       # the second waits for the first's end
    (tmp_path / "go").touch()
    first.join(10)
    second.join(10)
    assert seen == ["x\n", "x\n"]
    assert (tmp_path / "log").read_text() == f"sounds\nports {paths.run}/ports\n"


def wait_for(true):
    end = time.monotonic() + 10
    while not true():
        assert time.monotonic() < end
        time.sleep(0.01)


def gone(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def hang(tmp_path, name):
    """A line that leaves a grandchild running and records its number."""
    return f"sleep 30 & echo $! > {shlex.quote(str(tmp_path / name))}; wait"


def test_the_limit_of_a_tool_is_5_seconds():
    assert system.REFRESH_LIMIT == 5


def test_a_refresh_that_hangs_is_cut_after_5_seconds_each(mac, home, tmp_path, monkeypatch):
    monkeypatch.setattr(system, "REFRESH_LIMIT", 1)
    paths = mac_paths(home, tmp_path, tool(tmp_path, sounds=hang(tmp_path, "s"), ports=hang(tmp_path, "p")))
    began = time.monotonic()
    system.refresh_inputs(paths)
    assert 2 <= time.monotonic() - began < 8
    assert (paths.run / "sounds").read_text() == ""
    for name in ("s", "p"):
        wait_for(lambda: gone(int((tmp_path / name).read_text())))
    with open(paths.run / "inputs.lock") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)


def test_on_linux_refresh_runs_nothing_and_makes_no_file(mac, home, tmp_path):
    paths = mac_paths(home, tmp_path, tool(tmp_path))._replace(kind="deb")
    system.refresh_inputs(paths)
    assert list(paths.run.iterdir()) == []
    assert not (tmp_path / "log").exists()


# The command with this test's ifconfig in place of the computer's.
WRAPPED = ("import sys; from link705station import system\n"
           "system.MAC, system.IFCONFIG = True, sys.argv[1]\n"
           "system.main(sys.argv[2:])")


def command(*args, wrapped=True):
    how = ["-c", WRAPPED, system.IFCONFIG] if wrapped else ["-m", "link705station.system"]
    return subprocess.Popen([sys.executable, *how, *args],
                            env={**os.environ, "PYTHONPATH": str(ROOT / "station")},
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def folders(paths):
    return ["--home", str(paths.home), "--settings", str(paths.settings), "--run", str(paths.run)]


def test_the_refresh_command(mac, home, tmp_path):
    paths = mac_paths(home, tmp_path, tool(tmp_path))
    done = command("refresh", *folders(paths))
    assert done.communicate(timeout=20) == ("", "")
    assert done.returncode == 0
    assert (paths.run / "sounds").read_text() == "a\tb\tc\n"
    assert (paths.run / "networks").read_text() == "192.168.1.0/24\n2001:db8:1:2::/64\n"
    wrong = command("refresh", wrapped=False)
    wrong.communicate(timeout=20)
    assert wrong.returncode == 2


def test_a_refresh_command_that_is_ended_takes_its_tool_with_it(mac, home, tmp_path):
    paths = mac_paths(home, tmp_path, tool(tmp_path, sounds=hang(tmp_path, "s")))
    running = command("refresh", *folders(paths))
    wait_for(lambda: (tmp_path / "s").exists() and (tmp_path / "s").read_text().endswith("\n"))
    running.send_signal(signal.SIGTERM)
    running.communicate(timeout=20)
    wait_for(lambda: gone(int((tmp_path / "s").read_text())))


def said(capfd):
    return capfd.readouterr().out.splitlines()


def test_a_tool_that_fails_is_said_once_and_again_when_it_works(mac, home, tmp_path, capfd):
    paths = mac_paths(home, tmp_path, tool(
        tmp_path, sounds="echo no CoreAudio >&2; echo and more >&2; exit 3",
        ports="echo a-port; exit 1"))
    system.refresh_inputs(paths)
    first = ["link705-mac sounds failed: exit 3: no CoreAudio", "link705-mac ports failed: exit 1"]
    assert said(capfd) == first
    assert (tmp_path / "me/Library/Logs/Link705/link705.log").read_text().count("failed") == 2
    system.refresh_inputs(paths)
    assert said(capfd) == []
    program(home / "tools" / "link705-mac", tool(tmp_path))
    system.refresh_inputs(paths)
    assert said(capfd) == ["link705-mac sounds works again", "link705-mac ports works again"]


def test_a_missing_tool_and_a_missing_ifconfig_are_said(mac, home, tmp_path, monkeypatch, capfd):
    monkeypatch.setattr(system, "IFCONFIG", "/nowhere/ifconfig")
    (home / "share" / "kind").write_text("mac\n")
    paths = P.open_paths(home, tmp_path / "settings", tmp_path / "run")
    system.refresh_inputs(paths)
    assert said(capfd) == ["link705-mac sounds failed: not found",
                           "link705-mac ports failed: not found",
                           "ifconfig failed: not found"]


def test_a_tool_that_hangs_or_is_killed_is_said_with_a_short_line(mac, home, tmp_path, monkeypatch, capfd):
    monkeypatch.setattr(system, "REFRESH_LIMIT", 1)
    paths = mac_paths(home, tmp_path, tool(
        tmp_path, sounds=hang(tmp_path, "s"), ports="printf '%0999d\\n' 0 >&2; kill -9 $$"))
    system.refresh_inputs(paths)
    assert said(capfd) == ["link705-mac sounds failed: no end within 1 s",
                           "link705-mac ports failed: signal 9: " + "0" * 200]
