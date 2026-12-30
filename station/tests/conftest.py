"""Puts station/, web/ and tci/ on the path, and makes a pretend HOME.

HOME is the folder a package installs (see the design, "The installed tree").
Its launchers here only write their name and arguments to tmp_path/"log".
"""
import shlex
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
for _part in ("station", "web", "tci"):
    if str(ROOT / _part) not in sys.path:
        sys.path.insert(0, str(ROOT / _part))

LAUNCHERS = ("tci-precheck", "tci-run", "varanny-precheck", "varanny-run")


@pytest.fixture
def home(tmp_path):
    """A pretend HOME of the deb, with fake launchers."""
    top = tmp_path / "home"
    (top / "lib").mkdir(parents=True)
    (top / "share").mkdir()
    (top / "share" / "kind").write_text("deb\n")
    (top / "share" / "version").write_text("0.0-test\n")
    log = shlex.quote(str(tmp_path / "log"))
    for name in LAUNCHERS:
        launcher = top / "lib" / name
        launcher.write_text(f'#!/bin/sh\necho {name} "$@" >> {log}\n')
        launcher.chmod(0o755)
    return top
