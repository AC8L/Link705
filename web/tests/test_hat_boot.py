"""The Digirig Zero without a programmed EEPROM (deploy/helpers/hat-boot.py):
Digirig's config.txt block, added or removed at boot, with one restart."""
import errno
import importlib.util
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "deploy" / "helpers" / "hat-boot.py"
MARKER = "# Digirig Zero without a programmed HAT EEPROM"
BLOCK = "[all]\n" + MARKER + "\ndtoverlay=digirig-zero\n"
STOCK = "dtparam=audio=on\ndtoverlay=vc4-kms-v3d\n[all]\narm_boost=1\n"
GPS = ("# link705: GPS (PPS on GPIO 4, I2C bus 3 on GPIO 5/6)\n[all]\n"
       "dtoverlay=pps-gpio,gpiopin=4,pull=down\ndtparam=i2c_arm=on\n"
       "dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6\n")
# The ES8388's power-on values, as read from a production hat (2026-12-19).
CODEC = {0x00: 0x06, 0x01: 0x5C, 0x02: 0xC3, 0x03: 0xFC, 0x04: 0xC0, 0x08: 0x80}


class FakeI2C:
    """A bus with one device at 0x10: 'codec', 'other', 'none' or 'busy'."""

    def __init__(self, kind):
        self.kind = kind
        self.closed = 0
        self.writes = 0

    def open(self, dev):
        return 7

    def claim(self, fd, addr):
        assert addr == 0x10
        if self.kind == "busy":
            raise OSError(errno.EBUSY, "Device or resource busy")

    def read_byte(self, fd):
        # A plain read, no register chosen: a PA1010D gives NMEA ('$').
        if self.kind == "none":
            raise OSError(errno.ENXIO, "No such device or address")
        return 0x24 if self.kind == "other" else CODEC[0x00]

    def read_reg(self, fd, reg):
        self.writes += 1
        if self.kind == "none":
            raise OSError(errno.ENXIO, "No such device or address")
        if self.kind == "other":
            return 0x24
        return CODEC.get(reg, 0)

    def close(self, fd):
        self.closed += 1


@pytest.fixture
def mod(monkeypatch, tmp_path):
    old = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec = importlib.util.spec_from_file_location("hat_boot", SCRIPT)
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
    finally:
        sys.dont_write_bytecode = old
    boot = tmp_path / "boot"
    boot.mkdir()
    monkeypatch.setattr(m, "HAT_PRODUCT", str(tmp_path / "hat-product"))
    monkeypatch.setattr(m, "CONFIG", str(boot / "config.txt"))
    monkeypatch.setattr(m, "BOOT_MOUNT", str(boot))
    monkeypatch.setattr(m, "GUARD", str(boot / "link705-hat-restart"))
    monkeypatch.setattr(m, "I2C_DEV", str(tmp_path / "i2c-1"))
    monkeypatch.setattr(m, "FIRSTBOOT", str(tmp_path / "firstboot-pending"))
    monkeypatch.setattr(m, "BUS_WAIT_S", 0)
    monkeypatch.setattr(m, "sleep", lambda s: None)
    m.calls = []
    m.mount_opts = "ro,relatime"
    m.remount_fails = False

    def run(cmd):
        m.calls.append(cmd)
        if cmd[:2] == ["mount", "-o"] and m.remount_fails:
            return 32
        return 0
    monkeypatch.setattr(m, "run", run)
    monkeypatch.setattr(m, "mount_options", lambda mnt: m.mount_opts)
    m.tmp = tmp_path
    return m


def setup(m, config, device="codec", eeprom=False, bus=True):
    Path(m.CONFIG).write_text(config)
    if eeprom:
        Path(m.HAT_PRODUCT).write_text("Digirig Zero\0")
    if bus:
        Path(m.I2C_DEV).write_text("")
    m.I2C = FakeI2C(device)


def reboots(m):
    return [c for c in m.calls if c[:1] == ["systemctl"]]


# --- the text --------------------------------------------------------------

def test_config_adds_block_once(mod):
    once = mod.config_text(STOCK + "\n\n", True)
    assert once == STOCK + "\n" + BLOCK
    assert mod.config_text(once, True) == once
    assert mod.has_block(once) and not mod.has_block(STOCK)


def test_config_keeps_block_in_place(mod):
    # gps-boot puts its block at the end on every install: the hat's block,
    # now before it, stays where it is (moving it would cost a restart).
    text = STOCK + "\n" + BLOCK + "\n" + GPS
    assert mod.config_text(text, True) == text


def test_config_removes_block_and_its_all(mod):
    text = STOCK + "\n" + BLOCK + "\n" + GPS
    out = mod.config_text(text, False)
    assert MARKER not in out and "dtoverlay=digirig-zero" not in out
    assert out == STOCK + "\n\n" + GPS
    assert mod.config_text(STOCK, False) == STOCK


def test_config_digirig_installer_block_recognised(mod):
    # Digirig's install.sh: printf '\n[all]\n%s\ndtoverlay=digirig-zero\n'
    text = STOCK + "\n[all]\n%s\ndtoverlay=digirig-zero\n" % MARKER
    assert mod.has_block(text)
    assert mod.config_text(text, True) == text
    assert mod.config_text(text, False) == STOCK + "\n"


def test_config_marker_without_overlay_is_no_block(mod):
    text = STOCK + MARKER + "\n"
    assert not mod.has_block(text)


def test_main_config_prints(mod, tmp_path, capsys):
    f = tmp_path / "c.txt"
    f.write_text(STOCK)
    assert mod.main(["config", str(f), "present"]) == 0
    assert capsys.readouterr().out == STOCK + "\n" + BLOCK
    assert mod.main(["config", str(f), "maybe"]) == 2
    assert mod.main(["nonsense"]) == 2


# --- the probe and the decision -------------------------------------------

@pytest.mark.parametrize("kind", ["codec", "other", "none", "busy"])
def test_probe(mod, kind):
    mod.I2C = FakeI2C(kind)
    assert mod.probe("/dev/i2c-1") == kind
    assert mod.I2C.closed == 1


@pytest.mark.parametrize("first", [0x24, 0x0A, 0x0D, 0xFF, ord("G"), 0x20, 0x7E])
def test_probe_never_writes_to_a_gps(mod, monkeypatch, first):
    # The PA1010D is also at 0x10: its bytes (NMEA, 0x0A padding, 0xFF) are
    # never one the codec could hold, so no register is chosen (no write).
    bus = FakeI2C("codec")
    monkeypatch.setattr(bus, "read_byte", lambda fd: first)
    mod.I2C = bus
    assert mod.probe("/dev/i2c-1") == "other"
    assert bus.writes == 0


@pytest.mark.parametrize("first", [0x06, 0x80, 0xAA, 0x00])
def test_probe_codec_wherever_its_pointer_was_left(mod, monkeypatch, first):
    # A warm restart keeps the codec's register pointer: 0x00 at power-on,
    # 0x08 after the last probe, 0x34 (AA) after a hand-made read.
    bus = FakeI2C("codec")
    monkeypatch.setattr(bus, "read_byte", lambda fd: first)
    mod.I2C = bus
    assert mod.probe("/dev/i2c-1") == "codec"


def test_probe_one_register_off_is_other(mod, monkeypatch):
    bus = FakeI2C("codec")
    monkeypatch.setattr(bus, "read_reg", lambda fd, reg: 0x07 if reg == 0x08 else CODEC.get(reg, 0))
    mod.I2C = bus
    assert mod.probe("/dev/i2c-1") == "other"


@pytest.mark.parametrize("eeprom,block,found,want", [
    (True, True, "codec", False), (True, False, "busy", False), (True, True, None, False),
    (False, False, None, None), (False, True, None, None),
    (False, True, "busy", True), (False, True, "codec", True),
    (False, True, "other", False), (False, True, "none", False),
    (False, False, "codec", True), (False, False, "busy", False),
    (False, False, "other", False), (False, False, "none", False),
])
def test_decide_table(mod, eeprom, block, found, want):
    assert mod.decide(eeprom, block, found) is want


# --- the boot step ---------------------------------------------------------

def test_boot_adds_and_restarts(mod):
    setup(mod, STOCK, "codec")
    assert mod.main(["boot"]) == 0
    assert Path(mod.CONFIG).read_text() == STOCK + "\n" + BLOCK
    assert Path(mod.GUARD).exists()
    assert ["mount", "-o", "remount,rw", mod.BOOT_MOUNT] in mod.calls
    assert ["mount", "-o", "remount,ro", mod.BOOT_MOUNT] in mod.calls
    assert reboots(mod) == [["systemctl", "--no-block", "reboot"]]
    assert not Path(mod.CONFIG + ".link705-new").exists()


def test_boot_keeps_mode(mod):
    setup(mod, STOCK, "codec")
    Path(mod.CONFIG).chmod(0o755)
    mod.main(["boot"])
    assert Path(mod.CONFIG).stat().st_mode & 0o777 == 0o755


def test_boot_writable_partition_not_remounted(mod):
    setup(mod, STOCK, "codec")
    mod.mount_opts = "rw,relatime"
    mod.main(["boot"])
    assert not [c for c in mod.calls if c[:1] == ["mount"]]
    assert reboots(mod)


def test_boot_no_change_writes_nothing(mod):
    setup(mod, STOCK + "\n" + BLOCK, "busy")
    before = Path(mod.CONFIG).stat().st_mtime_ns
    mod.main(["boot"])
    assert Path(mod.CONFIG).stat().st_mtime_ns == before
    assert mod.calls == []


def test_boot_no_hat_no_block_nothing(mod):
    setup(mod, STOCK, "none")
    mod.main(["boot"])
    assert Path(mod.CONFIG).read_text() == STOCK and mod.calls == []


def test_boot_gps_at_0x10_is_not_the_hat(mod):
    setup(mod, STOCK, "other")
    mod.main(["boot"])
    assert Path(mod.CONFIG).read_text() == STOCK and mod.calls == []


def test_boot_hat_taken_off_removes_block(mod):
    setup(mod, STOCK + "\n" + BLOCK, "none")
    mod.main(["boot"])
    assert MARKER not in Path(mod.CONFIG).read_text()
    assert reboots(mod)


def test_boot_eeprom_removes_block(mod):
    setup(mod, STOCK + "\n" + BLOCK, "busy", eeprom=True)
    mod.main(["boot"])
    assert MARKER not in Path(mod.CONFIG).read_text()
    assert reboots(mod)


def test_boot_firstboot_no_restart(mod):
    setup(mod, STOCK, "codec")
    Path(mod.FIRSTBOOT).write_text("")
    mod.main(["boot"])
    assert mod.has_block(Path(mod.CONFIG).read_text())
    assert reboots(mod) == [] and not Path(mod.GUARD).exists()


def test_boot_guard_refuses_and_clears(mod, capsys):
    setup(mod, STOCK, "codec")
    Path(mod.GUARD).write_text("")
    mod.main(["boot"])
    assert Path(mod.CONFIG).read_text() == STOCK
    assert not Path(mod.GUARD).exists()
    assert reboots(mod) == []
    assert "second restart" in capsys.readouterr().out


def test_boot_guard_cleared_when_nothing_changes(mod):
    setup(mod, STOCK + "\n" + BLOCK, "busy")
    Path(mod.GUARD).write_text("")
    mod.main(["boot"])
    assert not Path(mod.GUARD).exists()
    assert reboots(mod) == []
    assert ["mount", "-o", "remount,ro", mod.BOOT_MOUNT] in mod.calls


def test_boot_no_bus_changes_nothing(mod, capsys):
    setup(mod, STOCK + "\n" + BLOCK, "none", bus=False)
    mod.main(["boot"])
    assert mod.has_block(Path(mod.CONFIG).read_text()) and mod.calls == []
    assert "i2c-1" in capsys.readouterr().out


def test_boot_waits_for_bus(mod, monkeypatch):
    setup(mod, STOCK, "codec", bus=False)
    monkeypatch.setattr(mod, "BUS_WAIT_S", 3)
    slept = []

    def sleep(s):
        slept.append(s)
        Path(mod.I2C_DEV).write_text("")
    monkeypatch.setattr(mod, "sleep", sleep)
    mod.main(["boot"])
    assert slept and mod.has_block(Path(mod.CONFIG).read_text())


def test_boot_remount_fails_no_restart(mod, capsys):
    setup(mod, STOCK, "codec")
    mod.remount_fails = True
    mod.main(["boot"])
    assert Path(mod.CONFIG).read_text() == STOCK
    assert reboots(mod) == [] and not Path(mod.GUARD).exists()
    assert "could not" in capsys.readouterr().out


def test_boot_no_config(mod, capsys):
    Path(mod.I2C_DEV).write_text("")
    mod.I2C = FakeI2C("codec")
    assert mod.main(["boot"]) == 0
    assert mod.calls == []
    assert "config.txt" in capsys.readouterr().out
