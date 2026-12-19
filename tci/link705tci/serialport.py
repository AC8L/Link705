"""The radio's CAT serial port, with the standard library (the card has no pyserial).

Opening a tty raises DTR and RTS on Linux, and a raised line can key a radio
(the Digirig Zero hat keys on RTS while its DIP 7 is ON). So open_port()
clears both lines straight after the open, before setting anything else, as
benchprobe does; if they cannot be cleared, the port is closed and the open
fails. Then it sets raw 8N1 at the baud rate, with no flow control, and
HUPCL off so that closing it does not touch the lines again.

The port has the two methods the CAT driver uses: write(bytes) and
read(n), which returns b"" when nothing comes within the timeout.
"""
import fcntl
import os
import select
import struct
import termios

BAUDS = {4800: termios.B4800, 9600: termios.B9600, 19200: termios.B19200,
         38400: termios.B38400, 57600: termios.B57600, 115200: termios.B115200}


class PortError(OSError):
    """The port could not be opened safely."""


def clear_dtr_rts(fd):
    fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack("I", termios.TIOCM_DTR | termios.TIOCM_RTS))


class Port:
    def __init__(self, fd, timeout):
        self.fd = fd
        self.timeout = timeout

    def write(self, data):
        view = memoryview(data)
        while view:
            select.select([], [self.fd], [], self.timeout)
            try:
                n = os.write(self.fd, view)
            except BlockingIOError:
                continue
            view = view[n:]

    def read(self, n):
        ready, _, _ = select.select([self.fd], [], [], self.timeout)
        if not ready:
            return b""
        try:
            return os.read(self.fd, n)
        except BlockingIOError:
            return b""

    def close(self):
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1


def open_port(path, baud, *, clear_lines=clear_dtr_rts, timeout=0.05):
    speed = BAUDS.get(baud)
    if speed is None:
        raise PortError(f"{path}: baud rate {baud} is not one of {sorted(BAUDS)}")
    try:
        fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError as e:
        raise PortError(f"{path}: {e.strerror}") from e
    try:
        clear_lines(fd)
    except OSError as e:
        os.close(fd)
        raise PortError(f"{path}: DTR and RTS could not be cleared ({e}); not opened") from e
    try:
        attrs = termios.tcgetattr(fd)
        attrs[0] = 0                                                  # iflag: raw
        attrs[1] = 0                                                  # oflag: raw
        attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL       # 8N1, no HUPCL, no CRTSCTS
        attrs[3] = 0                                                  # lflag: no echo, not canonical
        attrs[4] = attrs[5] = speed
        attrs[6][termios.VMIN] = 0
        attrs[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
        termios.tcflush(fd, termios.TCIOFLUSH)
    except termios.error as e:
        os.close(fd)
        raise PortError(f"{path}: cannot set {baud} 8N1: {e}") from e
    return Port(fd, timeout)
