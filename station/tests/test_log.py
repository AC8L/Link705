"""The log: standard output always, and a file for the AppImage and the Mac."""
import os
import re
import stat
import subprocess
import sys

import pytest
from conftest import ROOT

from link705station import log as L
from link705station.paths import Paths

STAMP = r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d "


def paths_of(tmp_path, kind):
    (tmp_path / "settings").mkdir(exist_ok=True)
    return Paths(tmp_path, tmp_path / "settings", tmp_path / "run", kind)


def lines_of(file):
    return [re.sub("^" + STAMP, "", line) for line in file.read_text().splitlines()]


def test_the_deb_logs_to_standard_output_alone(tmp_path, capfd, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "me"))
    L.Log(paths_of(tmp_path, "deb")).line("hello")
    assert capfd.readouterr().out == "hello\n"
    assert list((tmp_path / "settings").iterdir()) == []
    assert not (tmp_path / "me").exists()


@pytest.mark.parametrize("kind,where", [("appimage", "settings/link705.log"),
                                        ("mac", "me/Library/Logs/Link705/link705.log")])
def test_the_appimage_and_the_mac_keep_a_file_too(tmp_path, capfd, monkeypatch, kind, where):
    monkeypatch.setenv("HOME", str(tmp_path / "me"))
    log = L.Log(paths_of(tmp_path, kind))
    log.line("one")
    log.line("two")
    file = tmp_path / where
    assert re.fullmatch(f"{STAMP}one\n{STAMP}two\n", file.read_text())
    assert stat.S_IMODE(file.stat().st_mode) == 0o600
    assert capfd.readouterr().out == "one\ntwo\n"


def test_the_tail_is_the_last_lines(tmp_path, capfd):
    log = L.Log(paths_of(tmp_path, "deb"))
    assert log.tail() == []
    for n in range(1, 8):
        log.line(f"line {n}\n")
    log.line("eight\nnine")
    assert log.tail() == ["line 5", "line 6", "line 7", "eight", "nine"]
    assert log.tail(1) == ["nine"]
    assert log.tail(0) == []


def test_the_log_is_cut_at_5_mb_and_one_old_copy_kept(tmp_path, capfd, monkeypatch):
    assert L.LIMIT == 5 * 1024 * 1024
    monkeypatch.setattr(L, "LIMIT", 100)
    log = L.Log(paths_of(tmp_path, "appimage"))
    other = L.Log(paths_of(tmp_path, "appimage"))     # the runner's, on one file
    for n in range(12):
        (log if n % 2 else other).line(f"line {n:02d} " + "x" * 10)
    file = tmp_path / "settings" / "link705.log"
    old = tmp_path / "settings" / "link705.log.1"
    assert sorted(p.name for p in file.parent.iterdir()) == ["link705.log", "link705.log.1"]
    assert file.stat().st_size <= 100 and old.stat().st_size <= 100
    kept = lines_of(old) + lines_of(file)
    assert [line.split()[1] for line in kept] == ["08", "09", "10", "11"]


def test_a_log_whose_file_cannot_be_written_goes_on(tmp_path, capfd):
    log = L.Log(paths_of(tmp_path, "appimage"))
    (tmp_path / "settings" / "link705.log").mkdir()
    log.line("still here")
    assert capfd.readouterr().out == "still here\n"


def test_a_log_whose_reader_is_gone_goes_on(tmp_path):
    paths_of(tmp_path, "appimage")
    code = ("import sys; from pathlib import Path\n"
            "from link705station.log import Log; from link705station.paths import Paths\n"
            "top = Path(sys.argv[1])\n"
            "log = Log(Paths(top, top / 'settings', top, 'appimage'))\n"
            "sys.stdin.readline()\n"
            "log.line('one'); log.line('two'); sys.exit(0 if log.tail() == ['one', 'two'] else 3)\n")
    run = subprocess.Popen([sys.executable, "-c", code, str(tmp_path)],
                           env={**os.environ, "PYTHONPATH": str(ROOT / "station")},
                           stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    run.stdout.close()                                  # the reader goes
    run.stdin.write(b"go\n")
    run.stdin.close()
    assert run.wait(20) == 0
    assert run.stderr.read() == b""
    run.stderr.close()
    assert lines_of(tmp_path / "settings" / "link705.log") == ["one", "two"]
