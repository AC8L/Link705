"""Finding processes and signalling only the recorded ones."""
import os
import signal
import subprocess
import sys
import time

import pytest

from link705station import procs
from link705station.procs import Groups, Proc

# A launcher (200), its server, and Varanny in a group of its own with a modem
# below it; the runner is 100. 900 is a stranger's.
PS = """\
    1     0     1 Mon Dec 28 08:00:01 2026
  100     1   100 Mon Dec 28 17:29:00 2026
  200   100   200 Mon Dec 28 17:29:01 2026
  201   200   200 Mon Dec 28 17:29:02 2026
  300   200   300 Mon Dec 28 17:29:03 2026
  301   300   300 Tue Dec  1 07:09:04 2026
  900     1   900 Mon Dec 28 09:00:00 2026
not a line of ps
"""

STAT = {
    1: "1 (systemd) S 0 1 1 0 -1 4194560 1 1 1 1 1 1 1 1 20 0 1 0 12 1 1",
    100: "100 (python3) S 1 100 100 0 -1 4194560 1 1 1 1 1 1 1 1 20 0 1 0 5000 1 1",
    200: "200 (tci-run) S 100 200 200 0 -1 4194560 1 1 1 1 1 1 1 1 20 0 1 0 5001 1 1",
    300: "300 (a) S 1 (b) S 200 300 300 0 -1 4194560 1 1 1 1 1 1 1 1 20 0 1 0 5002 1 1",
    301: "301 (gone) Z 300 300 300 0 -1 4194560 1 1 1 1 1 1 1 1 20 0 1 0 5003 1 1",
}


def test_descendants_from_ps():
    table = procs.from_ps(PS)
    assert table[301] == Proc(301, 300, 300, "Tue Dec 1 07:09:04 2026")
    assert sorted(table) == [1, 100, 200, 201, 300, 301, 900]
    assert procs.descendants(table, [200]) == {200, 201, 300, 301}
    assert procs.descendants(table, [555]) == set()


def test_descendants_from_proc(tmp_path):
    for pid, text in STAT.items():
        (tmp_path / str(pid)).mkdir()
        (tmp_path / str(pid) / "stat").write_text(text + "\n")
    (tmp_path / "77").mkdir()           # ended while /proc was read
    (tmp_path / "meminfo").write_text("x")
    boot = tmp_path / "sys/kernel/random/boot_id"
    boot.parent.mkdir(parents=True)
    boot.write_text("b00t\n")
    table = procs.from_proc(tmp_path)
    assert table[300] == Proc(300, 200, 300, "b00t:5002")
    assert sorted(table) == [1, 100, 200, 300]      # 301 has ended
    assert procs.descendants(table, [200]) == {200, 300}


@pytest.fixture
def sent(monkeypatch):
    out = []
    monkeypatch.setattr(procs.os, "killpg", lambda pgid, number: out.append((pgid, number)))
    return out


def recorded(table, pid=200):
    groups = Groups()
    groups.add(pid, table)
    groups.look(table)
    return groups


def test_every_group_below_the_launcher_is_found_and_signalled(sent):
    table = procs.from_ps(PS)
    groups = recorded(table)
    assert list(groups) == [200, 300]
    groups.signal(signal.SIGTERM, table)
    assert sent == [(200, signal.SIGTERM), (300, signal.SIGTERM)]


def test_a_group_whose_first_process_has_ended_is_still_known(sent):
    """Launcher and Varanny are gone; the modem holds the radio."""
    groups = Groups.from_json(recorded(procs.from_ps(PS)).as_json())
    table = {301: Proc(301, 1, 300, "Tue Dec 1 07:09:04 2026")}
    groups.look(table)
    groups.signal(signal.SIGKILL, table)
    assert sent == [(300, signal.SIGKILL)]


def test_a_process_that_makes_its_own_group_late_is_not_lost(sent):
    """The modem was in the launcher's group at the last look, and the
    launcher ended before the next."""
    groups = recorded(procs.from_ps(PS))
    table = {201: Proc(201, 1, 201, "Mon Dec 28 17:29:02 2026"),
             900: Proc(900, 1, 900, "Mon Dec 28 09:00:00 2026")}
    assert groups.look(table)
    groups.signal(signal.SIGTERM, table)
    assert sent == [(201, signal.SIGTERM)]


def test_a_number_used_again_is_not_signalled(sent):
    groups = recorded(procs.from_ps(PS))
    other = "Mon Dec 28 18:00:00 2026"
    table = {200: Proc(200, 1, 200, other), 201: Proc(201, 200, 200, other),
             300: Proc(300, 1, 300, other)}
    groups.signal(signal.SIGKILL, table)
    # The same with no process that has the group's number.
    groups.signal(signal.SIGKILL, {201: Proc(201, 1, 200, other)})
    assert sent == []
    groups.look(table)
    assert not groups


def test_what_cannot_be_looked_up_counts_as_gone(sent):
    groups = recorded(procs.from_ps(PS))
    groups.signal(signal.SIGKILL, {})
    assert sent == []


def test_groups_0_and_1_and_ones_own_are_never_signalled(sent):
    own = os.getpgrp()
    data = [{"pgid": n, "started": "x"} for n in (-5, 0, 1, own)]
    groups = Groups.from_json(data)
    groups.signal(signal.SIGKILL, {n: Proc(n, 1, n, "x") for n in (-5, 0, 1, own)})
    assert sent == []


def test_a_record_that_makes_no_sense_names_no_group():
    for data in (None, {}, "x", [1], [{"pgid": "x"}], [{"pgid": 5}],
                 [{"pgid": 5, "started": "a", "members": [1]}]):
        assert not Groups.from_json(data)


def test_what_a_dead_launcher_started_last_is_adopted(sent):
    groups = Groups()
    table = {205: Proc(205, 1, 200, "a"), 206: Proc(206, 1, 206, "b")}
    groups.adopt(200, table)
    assert list(groups) == [200]
    groups.signal(signal.SIGTERM, table)
    assert sent == [(200, signal.SIGTERM)]
    # The number has a new owner: not adopted.
    groups = Groups()
    groups.adopt(200, {200: Proc(200, 1, 200, "c"), 205: Proc(205, 200, 200, "a")})
    assert not groups


def test_the_real_processes_of_this_computer():
    """Listed here as they are; another time zone changes no start time."""
    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"],
                             start_new_session=True)
    try:
        table = procs.look()
        assert table[child.pid].ppid == os.getpid()
        assert table[child.pid].pgid == child.pid
        assert table[child.pid].started
        assert child.pid in procs.descendants(table, [os.getpid()])
        before = os.environ.get("TZ")
        os.environ["TZ"] = "Asia/Tokyo"
        try:
            assert procs.look()[child.pid] == table[child.pid]
        finally:
            os.environ.pop("TZ")
            if before is not None:
                os.environ["TZ"] = before
        groups = recorded(table, child.pid)
        groups.signal(signal.SIGTERM, table)
        assert child.wait(5) == -signal.SIGTERM
        time.sleep(0.05)
        groups.look(procs.look())
        assert not groups
    finally:
        child.kill()
        child.wait()


def test_a_list_that_cannot_be_had_is_none(monkeypatch, tmp_path):
    monkeypatch.setattr(procs, "PS", (str(tmp_path / "no-ps"),))
    monkeypatch.setattr(procs, "from_proc", lambda: {})
    assert procs.look() is None
