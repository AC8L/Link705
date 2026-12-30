"""The PTT method, and the rigctld arguments it becomes."""
import os
import subprocess
import sys
from pathlib import Path

import pytest

from link705tci.ptt import LAB599, rigctld_args

TCI = Path(__file__).resolve().parents[1]
OFF = "--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF"


def test_cat_holds_both_lines_off():
    assert rigctld_args("RIG", "/dev/ttyUSB0", 2057) == [OFF]


def test_rts_is_the_ptt_line_and_dtr_is_held_off():
    assert rigctld_args("RTS", "/dev/ttyUSB0", 3073) == \
        ["-p", "/dev/ttyUSB0", "-P", "RTS", "--set-conf=serial_handshake=None,dtr_state=OFF"]


def test_dtr_is_the_ptt_line_and_rts_is_held_off():
    assert rigctld_args("DTR", "/dev/ttyUSB0", 3073) == \
        ["-p", "/dev/ttyUSB0", "-P", "DTR", "--set-conf=serial_handshake=None,rts_state=OFF"]


def test_none_names_no_ptt_and_holds_both_off():
    assert rigctld_args("NONE", "/dev/ttyUSB0", 3073) == ["-P", "NONE", OFF]


@pytest.mark.parametrize("ptt", ["RIG", "RTS", "DTR", "NONE"])
def test_hardware_handshake_is_off_before_any_line_state(ptt):
    # Hamlib refuses a line state while the radio's default is hardware
    # handshake, and with it left on the kernel drives RTS, the PTT line.
    conf = [a for a in rigctld_args(ptt, "/dev/ttyUSB0", 1035) if a.startswith("--set-conf=")]
    assert len(conf) == 1
    assert conf[0].removeprefix("--set-conf=").split(",")[0] == "serial_handshake=None"


@pytest.mark.parametrize("model", [2050, 2060])
@pytest.mark.parametrize("ptt", ["RTS", "DTR", "NONE"])
def test_the_lab599_radios_are_always_keyed_by_cat(model, ptt):
    assert model in LAB599
    assert rigctld_args(ptt, "/dev/ttySC1", model) == [OFF]


def run(*args):
    return subprocess.run([sys.executable, "-B", "-m", "link705tci.ptt", *args],
                          env=dict(os.environ, PYTHONPATH=str(TCI)), capture_output=True, text=True)


def test_the_command_line_prints_one_argument_a_line():
    p = run("RTS", "/dev/ttyUSB0", "3073")
    assert (p.returncode, p.stderr) == (0, "")
    assert p.stdout == "-p\n/dev/ttyUSB0\n-P\nRTS\n--set-conf=serial_handshake=None,dtr_state=OFF\n"


@pytest.mark.parametrize("ptt", ["CAT", "rts", ""])
def test_an_unknown_method_is_refused(ptt):
    with pytest.raises(ValueError):
        rigctld_args(ptt, "/dev/ttyUSB0", 3073)
    p = run(ptt, "/dev/ttyUSB0", "3073")
    assert (p.returncode, p.stdout) == (2, "")


@pytest.mark.parametrize("args", [(), ("RIG", "/dev/ttyUSB0"), ("RIG", "/dev/ttyUSB0", "x")])
def test_a_command_line_that_is_not_understood_is_refused(args):
    p = run(*args)
    assert (p.returncode, p.stdout) == (2, "")
    assert p.stderr and "Traceback" not in p.stderr
