"""The radio's serial port, opened with the standard library (no pyserial on the card).

Opening a tty raises DTR and RTS on Linux, and a raised line can key a radio
(memory of 2026-11-29; the Digirig Zero hat keys on RTS with DIP 7 ON), so
the port clears both lines straight after the open, before anything else,
as benchprobe does. If they cannot be cleared the port is closed and the
open fails. The tests use a pseudo-terminal, where those lines do not
exist, so the clearing is handed in.
"""
import os
import termios

import pytest

from link705tci import serialport


@pytest.fixture
def pty():
    master, slave = os.openpty()
    path = os.ttyname(slave)
    yield master, path
    os.close(master)
    os.close(slave)


def test_lines_are_cleared_first(pty):
    _, path = pty
    calls = []
    p = serialport.open_port(path, 9600, clear_lines=lambda fd: calls.append(fd))
    assert calls == [p.fd]
    p.close()


def test_a_port_whose_lines_cannot_be_cleared_is_not_opened(pty):
    _, path = pty

    def fail(fd):
        raise OSError("TIOCMBIC")
    with pytest.raises(serialport.PortError):
        serialport.open_port(path, 9600, clear_lines=fail)


def test_port_is_raw_8n1_at_the_baud_rate(pty):
    _, path = pty
    p = serialport.open_port(path, 9600, clear_lines=lambda fd: None)
    iflag, oflag, cflag, lflag, ispeed, ospeed, cc = termios.tcgetattr(p.fd)
    assert ispeed == termios.B9600 and ospeed == termios.B9600
    assert cflag & termios.CSIZE == termios.CS8
    assert not cflag & termios.PARENB and not cflag & termios.CSTOPB
    assert not lflag & (termios.ICANON | termios.ECHO)
    p.close()


def test_an_unknown_baud_rate_is_refused(pty):
    _, path = pty
    with pytest.raises(serialport.PortError):
        serialport.open_port(path, 12345, clear_lines=lambda fd: None)


def test_write_and_read(pty):
    master, path = pty
    p = serialport.open_port(path, 9600, clear_lines=lambda fd: None, timeout=0.2)
    p.write(b"ID;")
    assert os.read(master, 16) == b"ID;"
    os.write(master, b"ID019;")
    assert p.read(64) == b"ID019;"
    p.close()


def test_read_returns_nothing_after_the_timeout(pty):
    _, path = pty
    p = serialport.open_port(path, 9600, clear_lines=lambda fd: None, timeout=0.05)
    assert p.read(64) == b""
    p.close()


def test_a_missing_port_is_a_port_error():
    with pytest.raises(serialport.PortError):
        serialport.open_port("/dev/no-such-port", 9600, clear_lines=lambda fd: None)
