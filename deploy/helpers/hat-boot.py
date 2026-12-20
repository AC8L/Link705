#!/usr/bin/env python3
"""hat-boot boot | hat-boot config <config.txt> present|absent

The Digirig Zero hat without a programmed HAT EEPROM. Installed as
/usr/local/lib/link705/hat-boot, run once per boot as root by
link705-hat-boot.service, before the bridge, the TCI server, the sound levels
and an update's resume.

A hat whose EEPROM is programmed names its overlay, and the firmware loads it.
Production hats come with the EEPROM blank (the first one, 2026-12-19), so the
firmware reads no HAT and the hat's sound card and serial ports never appear.
For such a hat the card does what Digirig's own installer does (install.sh of
their bundle): it adds Digirig's block to config.txt,

    [all]
    # Digirig Zero without a programmed HAT EEPROM
    dtoverlay=digirig-zero

and takes it out again when the EEPROM is programmed. The card cannot know at
install time whether a hat will be fitted, so the rule runs at every boot:

  - a HAT EEPROM read (/proc/device-tree/hat/product): no block;
  - otherwise, with the block: it stays while 0x10 on I2C bus 1 is held by a
    driver (the codec's, EBUSY) or shows the ES8388's power-on values; it
    goes otherwise (the hat was taken off);
  - otherwise, without the block: it is added only when 0x10 on bus 1 answers
    plain reads as the codec does and shows the ES8388's power-on values in
    registers 0x00-0x04 and 0x08. The PA1010D GPS also answers at 0x10, and
    is not taken for the hat;
  - no bus 1 within BUS_WAIT_S: nothing changes.

When config.txt has to change, the boot partition is opened, the file written
beside the old one and moved over it, and the card restarts once, so that the
firmware loads the overlay as it does for a programmed hat. On the first boot
of a fresh flash (/etc/link705/firstboot-pending) there is no restart of its
own: the first boot's restart follows. Never two restarts in a row: a guard
file on the boot partition, written with the change, makes the next boot
refuse a second one (and clears it, so the boot after may try again); a boot
that changes nothing clears it.

Every outcome is one line on stdout, for the journal. `boot` exits 0 always (a
boot is never failed by it); `config` prints the file with or without the
block and changes nothing (exit 1 for a file it cannot read). Exit 2: a wrong
command line. Standard library only. On the I2C bus it writes nothing but the
number of a register to read, and that only to a device whose plain reads (no
register chosen, nothing written) look like the codec's: three reads of 32
bytes, PLAIN_GAP_S apart, each one byte b and then 31 times FF, with the same b
each time and b not 0A, 0D or FF. The codec gives that: the register its
pointer was left at, then FF (5C, register 1, on a fresh flash; 80 after this
probe). A PA1010D never does: it gives 0A padding and NMEA text, and a byte
before FF can only be the 0A ending a sentence. So it is never written to.
"""
import errno
import fcntl
import os
import subprocess
import sys
import time

MARKER = "# Digirig Zero without a programmed HAT EEPROM"
OVERLAY = "dtoverlay=digirig-zero"
# The ES8388's power-on register values (its datasheet's defaults; read from a
# production hat on 2026-12-19: 06 5C C3 FC C0 at 0x00-0x04, 80 at 0x08).
FINGERPRINT = {0x00: 0x06, 0x01: 0x5C, 0x02: 0xC3, 0x03: 0xFC, 0x04: 0xC0, 0x08: 0x80}
ADDRESS = 0x10
I2C_SLAVE = 0x0703
PLAIN_READS = 3
PLAIN_GAP_S = 0.3

HAT_PRODUCT = "/proc/device-tree/hat/product"
CONFIG = "/boot/firmware/config.txt"
BOOT_MOUNT = "/boot/firmware"
GUARD = "/boot/firmware/link705-hat-restart"
I2C_DEV = "/dev/i2c-1"
FIRSTBOOT = "/etc/link705/firstboot-pending"
BUS_WAIT_S = 10

sleep = time.sleep


def say(msg):
    print("hat-boot: " + msg, flush=True)


# --- the text ------------------------------------------------------------------

def _lines(text):
    return text.splitlines(keepends=True)


def _block_at(lines):
    """The index of the marker line of the block (followed by the overlay line), or -1."""
    for i in range(len(lines) - 1):
        if lines[i].rstrip("\r\n") == MARKER and lines[i + 1].rstrip("\r\n") == OVERLAY:
            return i
    return -1


def has_block(text):
    return _block_at(_lines(text)) >= 0


def config_text(text, want):
    """config.txt with Digirig's block (want) or without it. A block that is
    there stays where it is; one that is added goes at the end, after a blank
    line; one that is removed takes the [all] line just before it along."""
    lines = _lines(text)
    if want:
        if _block_at(lines) >= 0:
            return text
        body = text.rstrip("\r\n")
        head = body + "\n\n" if body else ""
        return head + "[all]\n" + MARKER + "\n" + OVERLAY + "\n"
    out = []
    i = 0
    while i < len(lines):
        if (i + 1 < len(lines) and lines[i].rstrip("\r\n") == MARKER
                and lines[i + 1].rstrip("\r\n") == OVERLAY):
            if out and out[-1].rstrip("\r\n") == "[all]":
                out.pop()
            i += 2
            continue
        out.append(lines[i])
        i += 1
    return "".join(out)


# --- the probe and the decision -----------------------------------------------

class RealI2C:
    def open(self, dev):
        return os.open(dev, os.O_RDWR)

    def claim(self, fd, addr):
        fcntl.ioctl(fd, I2C_SLAVE, addr)

    def read_block(self, fd, n):
        return os.read(fd, n)

    def read_reg(self, fd, reg):
        os.write(fd, bytes([reg]))
        return os.read(fd, 1)[0]

    def close(self, fd):
        os.close(fd)


I2C = RealI2C()


def codec_pattern(blocks):
    """Plain reads as the codec gives them: one byte b, then 31 times FF, the
    same b in every read, b not 0A, 0D or FF (see the module's text)."""
    if not blocks or len(blocks[0]) != 32:
        return False
    b = blocks[0][0]
    want = bytes([b]) + b"\xff" * 31
    return b not in (0x0A, 0x0D, 0xFF) and all(blk == want for blk in blocks)


def probe(dev):
    """What is at 0x10 on the bus: busy (a driver holds it), codec (the
    ES8388's power-on values), other (an answer that is not), none."""
    try:
        fd = I2C.open(dev)
    except OSError:
        return "none"
    try:
        try:
            I2C.claim(fd, ADDRESS)
        except OSError as e:
            return "busy" if e.errno == errno.EBUSY else "none"
        # First plain reads, which write nothing: only the codec's pattern
        # lets a register be chosen (a write). A GPS is never written to.
        blocks = []
        for i in range(PLAIN_READS):
            if i:
                sleep(PLAIN_GAP_S)
            try:
                blocks.append(I2C.read_block(fd, 32))
            except OSError:
                return "none"
        if not codec_pattern(blocks):
            return "other"
        for reg, value in FINGERPRINT.items():
            try:
                got = I2C.read_reg(fd, reg)
            except (OSError, IndexError):
                return "none"
            if got != value:
                return "other"
        return "codec"
    finally:
        I2C.close(fd)


def decide(eeprom, block, found):
    """The block wanted (True/False), or None: change nothing."""
    if eeprom:
        return False
    if found is None:
        return None
    if block:
        return found in ("busy", "codec")
    return found == "codec"


# --- the boot step -------------------------------------------------------------

def run(cmd):
    try:
        return subprocess.run(cmd, stdin=subprocess.DEVNULL, timeout=30).returncode
    except (OSError, subprocess.SubprocessError):
        return 1


def mount_options(mnt):
    try:
        r = subprocess.run(["findmnt", "-no", "OPTIONS", mnt], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


class Opened:
    """The boot partition writable for a step, read-only again after it when
    it was read-only before."""

    def __init__(self):
        self.reopened = False

    def __enter__(self):
        if "ro" in mount_options(BOOT_MOUNT).split(","):
            if run(["mount", "-o", "remount,rw", BOOT_MOUNT]) != 0:
                raise OSError("could not make %s writable" % BOOT_MOUNT)
            self.reopened = True
        return self

    def __exit__(self, *exc):
        if self.reopened and run(["mount", "-o", "remount,ro", BOOT_MOUNT]) != 0:
            say("could not make %s read-only again (the next boot puts that right)" % BOOT_MOUNT)
        return False


def _write(path, text):
    mode = os.stat(path).st_mode & 0o7777
    new = path + ".link705-new"
    with open(new, "w") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(new, mode)
    os.replace(new, path)
    d = os.open(os.path.dirname(path) or ".", os.O_RDONLY)
    try:
        os.fsync(d)
    finally:
        os.close(d)


def _remove_guard():
    try:
        with Opened():
            os.remove(GUARD)
    except OSError as e:
        say("could not remove %s: %s" % (GUARD, e))


def _bus():
    waited = 0
    while not os.path.exists(I2C_DEV):
        if waited >= BUS_WAIT_S:
            return False
        sleep(1)
        waited += 1
    return True


def boot():
    eeprom = os.path.exists(HAT_PRODUCT)
    try:
        with open(CONFIG) as f:
            old = f.read()
    except OSError as e:
        say("cannot read %s (%s): nothing changed" % (CONFIG, e))
        return 0
    block = has_block(old)
    found = None
    if not eeprom:
        if _bus():
            found = probe(I2C_DEV)
        else:
            say("no %s after %d s: the hat's block left as it is" % (I2C_DEV, BUS_WAIT_S))
    want = decide(eeprom, block, found)
    new = old if want is None else config_text(old, want)
    guard = os.path.exists(GUARD)
    if new == old:
        if guard:
            _remove_guard()
        if want:
            say("Digirig Zero without an EEPROM: overlay in config.txt, kept")
        elif eeprom:
            say("HAT EEPROM read: the firmware loads its overlay")
        elif found == "none":
            say("no Digirig Zero: nothing answers at 0x10 on %s" % I2C_DEV)
        elif found in ("other", "busy"):
            say("no Digirig Zero: what answers at 0x10 on %s is not the Digirig Zero's codec "
                "with its power-on values (a hat that kept its settings needs its power "
                "unplugged once)" % I2C_DEV)
        return 0
    if guard:
        say("config.txt should %s the Digirig Zero block, but that would be a second restart "
            "in a row for the hat: refused this time" % ("get" if want else "lose"))
        _remove_guard()
        return 0
    first = os.path.exists(FIRSTBOOT)
    try:
        with Opened():
            _write(CONFIG, new)
            if not first:
                open(GUARD, "w").close()
    except OSError as e:
        say("could not write %s: %s; nothing changed" % (CONFIG, e))
        return 0
    if want:
        why = "a Digirig Zero without a programmed EEPROM found: its overlay added to config.txt"
    elif eeprom:
        why = "the HAT EEPROM is read now: the Digirig Zero block taken out of config.txt"
    else:
        why = "the Digirig Zero is gone: its block taken out of config.txt"
    if first:
        say(why + "; the first boot's restart puts it in force")
        return 0
    say(why + "; restarting once")
    run(["systemctl", "--no-block", "reboot"])
    return 0


def main(argv):
    if argv == ["boot"]:
        return boot()
    if len(argv) == 3 and argv[0] == "config" and argv[2] in ("present", "absent"):
        try:
            with open(argv[1]) as f:
                text = f.read()
        except OSError as e:
            print("hat-boot: cannot read %s: %s" % (argv[1], e), file=sys.stderr)
            return 1
        sys.stdout.write(config_text(text, argv[2] == "present"))
        return 0
    print("usage: hat-boot boot | hat-boot config <config.txt> present|absent", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
