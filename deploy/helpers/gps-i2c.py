#!/usr/bin/env python3
"""gps-i2c <bus>: serve a PA1010D on I2C (address 0x10) to gpsd as a pty.

Installed as /usr/local/lib/link705/gps-i2c, run by link705-gps-i2c@<bus>.service.
gpsd cannot read I2C, so this reads the module's NMEA, drops its padding bytes
(0x0A runs and 0xFF between sentences), keeps the sentences whose checksum is
valid and writes them to a pseudo-terminal of its own. /dev/ttyGPS0 (bus 3, the
card's GPS bus) or /dev/ttyGPS1 (bus 1) is a link to that pty's slave; `gps
devices` lists it, gpsd reads it. Nothing else takes it for a radio's port:
those are chosen from /dev/serial/by-id and by-path only.

It also hands the module's time to chrony, because gpsd gives a pseudo-terminal
no NTP shared-memory segment: each current RMC sentence with a fix is written to
the ntpd shared-memory segment NTP<12 + bus> (unit 13 for bus 1, 15 for bus 3,
outside gpsd's 0-11), which chrony reads as refid I2C1 or I2C3.

It only ever READS from the I2C device. It never writes to the GPS.

Exit 0: no module (nothing answers at 0x10 on that bus, or nothing sensible
comes within 5 s); the unit does not restart. Exit 1: a failure once feeding.
Standard library only.
"""
import ctypes
import datetime
import fcntl
import grp
import os
import re
import stat
import subprocess
import sys
import termios
import time
import tty

I2C_SLAVE = 0x0703
ADDRESS = 0x10
CHUNK = 32
FIRST_SENTENCE_S = 5.0

DEV_DIR = "/dev"
GPSDCTL = "gpsdctl"
GPSD_SOCKET = "/run/gpsd.sock"
# gpsd may not be up yet (link705-gpsd starts after the feeders): `gpsdctl add`
# is retried every 2 s for up to 30 s, while the feeding goes on. After that gpsd's
# next start lists the link through `gps devices`. gpsdctl runs only while gpsd's
# control socket exists: without it gpsdctl launches a gpsd of its own, which
# takes port 2947 from link705-gpsd (seen at boot). GPSD_OPTIONS is a second
# guard, as in gps.sh gpsd_add.
GPSDCTL_RETRY_S = 2.0
GPSDCTL_TOTAL_S = 30.0
# gpsdctl runs in the read loop: with gpsd's socket there it answers at once,
# and a hung one is given up after this, so the loop is never held long (and
# a held loop gives no time sample: see START_GAP_S).
GPSDCTL_TIMEOUT_S = 1.0

# Old sentences must not pile up in the pty before gpsd reads it: gpsd stamps
# whatever it reads with "now", and chrony could be stepped by a stale burst.
# When more than this many bytes wait unread (about a second of sentences), they
# are discarded before the next sentence is written.
BACKLOG_MAX = 512

# NMEA time to chrony (see gps.sh chrony-conf). An RMC sentence is current only
# when it was read off the bus within this long after the bus last ran dry
# (padding only). After a stall the module hands over what it kept, seconds
# old, with no padding between: those sentences still go to gpsd (drop_old
# minds its backlog) but never to chrony.
FRESH_S = 1.0
# The receive time of an RMC is the start of its second's burst, as gpsd stamps
# its own NTP time. The module sends GGA, GSA and GSV before RMC (and VTG after
# it), so the moment the RMC line is complete is later by an amount that
# changes with the number of satellites. A burst starts at the first read with
# data after the bus has been dry for at least QUIET_S of reads in a row: one
# or two dry polls inside a burst (between RMC and VTG, or the feeder reading
# faster than the module writes) do not end it. A start is used by its burst's
# RMC, once; the next quiet gap replaces it, so a lost RMC leaves nothing for
# the next second. The start's error is the time since the last dry read, so a
# start is taken only when that read was at most START_GAP_S before it (one
# poll, 0.1 s, and some slack); after a held-up loop that second has no sample.
QUIET_S = 0.25
START_GAP_S = 0.2
# At the RMC, a start older than this is not its burst's: the burst's own RMC
# was lost and the next gap was too short to start a new one. A burst's RMC
# comes within about half a second of its start (after GGA, GSA and GSV); a
# start left from the second before is about a second old by then, at least
# 0.9 s even with the start read 0.2 s late and the RMC right after GGA.
BURST_MAX_AGE_S = 0.8
# A date before this is a module's GPS-week rollover (some 19.6 years back),
# never a time to set the clock to.
EARLIEST = 1767225600              # 2026-01-01 00:00:00 UTC
SHM_KEY_BASE = 0x4E545030          # "NTP0", ntpd's key for unit 0
IPC_CREAT = 0o1000
# The segment's precision field: log2 seconds, -1 is 2^-1 = 0.5 s. chrony
# ignores it and uses the refclock line's `precision` (1e-1 in chrony-conf);
# it is filled in for any other reader. The bus is polled every 0.1 s while
# dry, so a burst's start is known to about a tenth.
PRECISION = -1

# Hooks (tests replace them).
monotonic = time.monotonic
sleep = time.sleep
write_master = os.write
wallclock_ns = time.time_ns


def port_name(bus):
    """The feeder's port: ttyGPS0 for bus 3, ttyGPS1 for bus 1."""
    return "ttyGPS0" if bus == 3 else "ttyGPS1"


def open_bus(bus):
    """The bus device, opened read-only."""
    return os.open("%s/i2c-%d" % (DEV_DIR, bus), os.O_RDONLY)


def read_chunk(fd):
    """32 bytes from the module at 0x10. Raises OSError on a NACK or bus error."""
    fcntl.ioctl(fd, I2C_SLAVE, ADDRESS)
    return os.read(fd, CHUNK)


def checksum_ok(line):
    """True for '$....*hh' whose two hex digits are the XOR of what lies between."""
    if not line.startswith("$") or len(line) < 5 or line[-3] != "*":
        return False
    c = 0
    for ch in line[1:-3].encode("ascii", "replace"):
        c ^= ch
    try:
        return c == int(line[-2:], 16)
    except ValueError:
        return False


RMC_RE = re.compile(r"\$G[PN]RMC,")
HMS_RE = re.compile(r"([0-9]{2})([0-9]{2})([0-9]{2})(?:\.([0-9]{1,9}))?")
DMY_RE = re.compile(r"([0-9]{2})([0-9]{2})([0-9]{2})")


def rmc_time(line):
    """(seconds, nanoseconds) since the epoch, UTC, of a checksummed $GPRMC or
    $GNRMC with status A and a whole date and time; None for anything else,
    for an impossible date or time, and for a date before EARLIEST. The
    two-digit year is 19yy from 80 on (as gpsd reads it), else 20yy."""
    if not RMC_RE.match(line) or not checksum_ok(line):
        return None
    f = line[1:-3].split(",")
    if len(f) < 10 or f[2] != "A":
        return None
    hms = HMS_RE.fullmatch(f[1])
    dmy = DMY_RE.fullmatch(f[9])
    if not hms or not dmy:
        return None
    try:
        yy = int(dmy[3])
        t = datetime.datetime((1900 if yy >= 80 else 2000) + yy, int(dmy[2]), int(dmy[1]),
                              int(hms[1]), int(hms[2]), int(hms[3]),
                              tzinfo=datetime.timezone.utc)
    except ValueError:
        return None
    seconds = int(t.timestamp())
    if seconds < EARLIEST:
        return None
    return seconds, int((hms[4] or "").ljust(9, "0"))


class ShmTime(ctypes.Structure):
    """ntpd's struct shmTime, as gpsd writes it and chrony reads it: 96 bytes
    on the card (arm64). time_t is 64-bit there (and on Debian's armhf since
    trixie), so it is c_int64, not c_long."""
    _fields_ = [
        ("mode", ctypes.c_int),
        ("count", ctypes.c_int),
        ("clockTimeStampSec", ctypes.c_int64),
        ("clockTimeStampUSec", ctypes.c_int),
        ("receiveTimeStampSec", ctypes.c_int64),
        ("receiveTimeStampUSec", ctypes.c_int),
        ("leap", ctypes.c_int),
        ("precision", ctypes.c_int),
        ("nsamples", ctypes.c_int),
        ("valid", ctypes.c_int),
        ("clockTimeStampNSec", ctypes.c_uint),
        ("receiveTimeStampNSec", ctypes.c_uint),
        ("dummy", ctypes.c_int * 8),
    ]


def shm_unit(bus):
    """The segment for a bus: 13 for bus 1, 15 for bus 3 (gpsd has 0-11)."""
    return 12 + bus


def shm_key(unit):
    return SHM_KEY_BASE + unit


def attach_shm(unit):
    """The ntpd segment NTP<unit>, made if chrony has not made it yet (owner
    root, mode 0600: chrony attaches as root). Raises OSError."""
    libc = ctypes.CDLL(None, use_errno=True)
    libc.shmget.argtypes = (ctypes.c_int, ctypes.c_size_t, ctypes.c_int)
    libc.shmget.restype = ctypes.c_int
    libc.shmat.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_int)
    libc.shmat.restype = ctypes.c_void_p
    shmid = libc.shmget(shm_key(unit), ctypes.sizeof(ShmTime), IPC_CREAT | 0o600)
    if shmid < 0:
        e = ctypes.get_errno()
        raise OSError(e, "shmget: " + os.strerror(e))
    addr = libc.shmat(shmid, None, 0)
    if addr is None or addr == ctypes.c_void_p(-1).value:
        e = ctypes.get_errno()
        raise OSError(e, "shmat: " + os.strerror(e))
    return ShmTime.from_address(addr)


def put_sample(seg, clock, received):
    """One sample in mode 1, the way chrony expects it: valid cleared and count
    raised before the fields, count raised and valid set after. clock and
    received are (seconds, nanoseconds)."""
    seg.valid = 0
    seg.count += 1
    seg.mode = 1
    seg.clockTimeStampSec = clock[0]
    seg.clockTimeStampUSec = clock[1] // 1000
    seg.clockTimeStampNSec = clock[1]
    seg.receiveTimeStampSec = received[0]
    seg.receiveTimeStampUSec = received[1] // 1000
    seg.receiveTimeStampNSec = received[1]
    seg.leap = 0
    seg.precision = PRECISION
    seg.count += 1
    seg.valid = 1


class Assembler:
    """Joins I2C chunks into whole NMEA lines."""

    MAX = 512

    def __init__(self):
        self.buf = b""

    def feed(self, chunk):
        self.buf += chunk.replace(b"\xff", b"")
        parts = self.buf.split(b"\n")
        self.buf = parts.pop()
        if len(self.buf) > self.MAX:
            self.buf = b""
        out = []
        for p in parts:
            p = p.strip(b"\r\x00 ")
            i = p.rfind(b"$")
            if i < 0:
                continue
            p = p[i:]
            # NMEA is printable ASCII: anything else is a corrupt line.
            if any(b < 0x20 or b > 0x7e for b in p):
                continue
            line = p.decode("ascii")
            if checksum_ok(line):
                out.append(line)
        return out


def queue_len(fd):
    """Bytes written to the pty's master that nobody has read from the slave yet."""
    buf = fcntl.ioctl(fd, termios.FIONREAD, b"\0\0\0\0")
    return int.from_bytes(buf, sys.byteorder)


def drop_old(slave):
    """Discard the unread backlog when it is more than BACKLOG_MAX bytes."""
    try:
        if queue_len(slave) > BACKLOG_MAX:
            termios.tcflush(slave, termios.TCIFLUSH)
    except OSError:
        pass


def make_link(path, target):
    """path -> target, replacing only a link: never a device in /dev."""
    if os.path.lexists(path) and not os.path.islink(path):
        raise FileExistsError(17, "not the feeder's link", path)
    tmp = path + ".new"
    try:
        os.unlink(tmp)
    except FileNotFoundError:
        pass
    os.symlink(target, tmp)
    os.replace(tmp, path)


def remove_link(path):
    """Removes the feeder's own link only."""
    try:
        if os.path.islink(path):
            os.unlink(path)
    except FileNotFoundError:
        pass


def is_socket(path):
    try:
        return stat.S_ISSOCK(os.stat(path).st_mode)
    except OSError:
        return False


def add_to_gpsd(link):
    """`gpsdctl add <link>` while gpsd's control socket exists; True when it
    worked. False, with no gpsdctl run, while the socket is absent."""
    if not is_socket(GPSD_SOCKET):
        return False
    env = dict(os.environ, GPSD_SOCKET=GPSD_SOCKET, GPSD_OPTIONS="-b -n")
    try:
        r = subprocess.run([GPSDCTL, "add", link], env=env, timeout=GPSDCTL_TIMEOUT_S,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return False
    return r.returncode == 0


def open_pty():
    """(master, slave, slave name): raw, group dialout, mode 0660."""
    master, slave = os.openpty()
    tty.setraw(slave, termios.TCSANOW)
    name = os.ttyname(slave)
    try:
        os.chmod(name, 0o660)
        os.chown(name, -1, grp.getgrnam("dialout").gr_gid)
    except (KeyError, PermissionError):
        pass
    os.set_blocking(master, False)
    return master, slave, name


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1 or argv[0] not in ("1", "3"):
        print("usage: gps-i2c 1|3", file=sys.stderr)
        return 2
    bus = int(argv[0])
    link = "%s/%s" % (DEV_DIR, port_name(bus))
    try:
        fd = open_bus(bus)
    except OSError:
        return 0
    asm = Assembler()
    deadline = monotonic() + FIRST_SENTENCE_S
    master = slave = None
    next_try = give_up = None
    seg = None
    last_dry = None                # monotonic time of the last dry read
    dry_since = None               # of the first dry read of the current dry run
    burst = None                   # (monotonic, (s, ns) wall) of the burst's start
    try:
        while True:
            try:
                chunk = read_chunk(fd)
            except OSError:
                # Before the first sentence a NACK means no module; later it is a failure.
                return 0 if master is None else 1
            dry = not chunk.strip(b"\x0a\xff")
            if dry:
                last_dry = monotonic()
                if dry_since is None:
                    dry_since = last_dry
            elif dry_since is not None:
                now = monotonic()
                if now - dry_since >= QUIET_S:
                    # a new burst; its start is known only if the bus was
                    # read a moment ago
                    burst = ((now, divmod(wallclock_ns(), 10**9))
                             if now - last_dry <= START_GAP_S else None)
                dry_since = None
            lines = asm.feed(chunk)
            if master is None:
                if not lines:
                    if monotonic() >= deadline:
                        return 0
                    sleep(0.1)
                    continue
                master, slave, name = open_pty()
                try:
                    make_link(link, name)
                except OSError as e:
                    print("gps-i2c: cannot make %s: %s" % (link, e), file=sys.stderr)
                    link = None
                    return 1
                now = monotonic()
                next_try, give_up = now, now + GPSDCTL_TOTAL_S
                unit = shm_unit(bus)
                try:
                    seg = attach_shm(unit)
                except Exception as e:  # the position still goes to gpsd
                    print("gps-i2c: no time to chrony, shared memory unit %d: %s" % (unit, e),
                          file=sys.stderr)
            for line in lines:
                drop_old(slave)
                try:
                    write_master(master, (line + "\r\n").encode("ascii"))
                except BlockingIOError:
                    pass  # nobody is reading yet: drop it, it is only a position
                except OSError:
                    return 1
                if RMC_RE.match(line):
                    # The burst's RMC: its start is used once, or not at all.
                    clock = rmc_time(line)
                    now = monotonic()
                    if (clock and seg is not None and burst is not None
                            and now - burst[0] <= BURST_MAX_AGE_S
                            and now - last_dry <= FRESH_S):
                        put_sample(seg, clock, burst[1])
                    burst = None
            if next_try is not None:
                now = monotonic()
                if now >= next_try:
                    if add_to_gpsd(link):
                        next_try = None
                    elif now >= give_up:
                        next_try = None
                    else:
                        next_try = now + GPSDCTL_RETRY_S
            sleep(0.1 if dry else 0.03)
    finally:
        if master is not None:
            if link is not None:
                remove_link(link)
            for f in (master, slave):
                try:
                    os.close(f)
                except OSError:
                    pass
        try:
            os.close(fd)
        except OSError:
            pass


if __name__ == "__main__":
    sys.exit(main())
