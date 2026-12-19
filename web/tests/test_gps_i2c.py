"""The PA1010D feeder (deploy/helpers/gps-i2c.py): NMEA from I2C to a pty."""
import importlib.util
import os
import stat
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "deploy" / "helpers" / "gps-i2c.py"


def nmea(body):
    c = 0
    for ch in body.encode():
        c ^= ch
    return "$%s*%02X\r\n" % (body, c)


RMC = nmea("GNRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W")
GGA = nmea("GNGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,")
PAD = b"\x0a" * 32


@pytest.fixture
def mod(monkeypatch, tmp_path):
    # No bytecode beside the helper: install-card refuses a __pycache__ there.
    old = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        spec = importlib.util.spec_from_file_location("gps_i2c", SCRIPT)
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
    finally:
        sys.dont_write_bytecode = old
    monkeypatch.setattr(m, "DEV_DIR", str(tmp_path))
    monkeypatch.setattr(m, "GPSDCTL_RETRY_S", 0)
    monkeypatch.setattr(m, "GPSDCTL_TOTAL_S", 0)
    monkeypatch.setattr(m, "sleep", lambda s: None)
    m.real_add_to_gpsd = m.add_to_gpsd
    monkeypatch.setattr(m, "add_to_gpsd", lambda link: True)
    # Never a real SysV segment in a test: every attach gives a recording fake.
    m.segs = []
    m.attached = []

    def attach(unit):
        m.attached.append(unit)
        s = SegLog()
        m.segs.append(s)
        return s
    monkeypatch.setattr(m, "attach_shm", attach)
    m.dev = tmp_path
    return m


class SegLog:
    """A fake shared-memory segment: every field assignment is logged in order."""

    def __init__(self):
        object.__setattr__(self, "log", [])
        object.__setattr__(self, "count", 0)
        object.__setattr__(self, "valid", 0)

    def __setattr__(self, name, value):
        self.log.append((name, value))
        object.__setattr__(self, name, value)

    def samples(self):
        """(clock (s, ns), receive (s, ns)) for each completed write."""
        out, cur = [], {}
        for name, value in self.log:
            cur[name] = value
            if name == "valid" and value == 1:
                out.append(((cur["clockTimeStampSec"], cur["clockTimeStampNSec"]),
                            (cur["receiveTimeStampSec"], cur["receiveTimeStampNSec"])))
        return out


class Clock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        self.t += 0.5
        return self.t


def fake_bus(mod, monkeypatch, chunks, then=OSError("bus gone")):
    """Fake /dev/i2c-N: chunks are given out one per read, then `then` is raised."""
    items = list(chunks)

    def read_chunk(fd):
        if items:
            return items.pop(0)
        raise then
    monkeypatch.setattr(mod, "read_chunk", read_chunk)
    monkeypatch.setattr(mod, "open_bus", lambda bus: 99)
    monkeypatch.setattr(mod, "monotonic", Clock())


def chunked(data, n=32):
    return [data[i:i + n].ljust(n, b"\x0a") for i in range(0, len(data), n)]


def test_assembler_joins_split_sentence(mod):
    a = mod.Assembler()
    first = RMC.encode()[:8]
    assert a.feed(first) == []
    assert a.feed(RMC.encode()[8:]) == [RMC.strip()]


def test_assembler_drops_padding(mod):
    a = mod.Assembler()
    out = []
    for c in (PAD, b"\xff" * 32, RMC.encode(), PAD, b"\xff\xff\x0a\x0a", GGA.encode(), PAD):
        out += a.feed(c)
    assert out == [RMC.strip(), GGA.strip()]


def test_assembler_drops_bad_checksum(mod):
    a = mod.Assembler()
    bad = RMC[:-4] + "00\r\n"
    assert bad != RMC
    assert a.feed(bad.encode()) == []
    assert a.feed(GGA.encode()) == [GGA.strip()]


def test_no_module_exits_zero_without_link(mod, monkeypatch):
    fake_bus(mod, monkeypatch, [PAD] * 100, then=OSError("never"))
    assert mod.main(["3"]) == 0
    assert not (mod.dev / "ttyGPS0").exists()


def test_nack_is_no_module(mod, monkeypatch):
    fake_bus(mod, monkeypatch, [], then=OSError(121, "Remote I/O error"))
    assert mod.main(["3"]) == 0
    assert not (mod.dev / "ttyGPS0").exists()


def test_link_made_only_after_first_sentence(mod, monkeypatch):
    seen = []
    chunks = [PAD, PAD] + chunked(RMC.encode())

    def read_chunk(fd):
        seen.append((mod.dev / "ttyGPS0").is_symlink())
        if chunks:
            return chunks.pop(0)
        raise OSError("end")
    fake_bus(mod, monkeypatch, [])
    monkeypatch.setattr(mod, "read_chunk", read_chunk)
    mod.main(["3"])
    assert seen[:3] == [False, False, False]   # padding, padding, first part
    assert seen[-1] is True                    # the read after the whole sentence


def test_port_names_by_bus(mod):
    # bus 3 is the card's GPS bus: the first port; bus 1 (no hat) the second
    assert mod.port_name(3) == "ttyGPS0" and mod.port_name(1) == "ttyGPS1"


def test_link_named_after_bus(mod, monkeypatch):
    names = []
    real = mod.make_link

    def spy(path, target):
        names.append(os.path.basename(path))
        return real(path, target)
    monkeypatch.setattr(mod, "make_link", spy)
    fake_bus(mod, monkeypatch, chunked(RMC.encode()))
    mod.main(["3"])
    assert names == ["ttyGPS0"]
    names.clear()
    fake_bus(mod, monkeypatch, chunked(RMC.encode()))
    mod.main(["1"])
    assert names == ["ttyGPS1"]


def test_failure_after_module_removes_link_and_exits_one(mod, monkeypatch):
    fake_bus(mod, monkeypatch, chunked(RMC.encode()))
    assert mod.main(["1"]) == 1
    assert not (mod.dev / "ttyGPS1").exists() and not (mod.dev / "ttyGPS1").is_symlink()


def test_pty_slave_is_0660(mod, monkeypatch):
    modes = []
    real = mod.make_link

    def spy(path, target):
        modes.append(stat.S_IMODE(os.stat(target).st_mode))
        return real(path, target)
    monkeypatch.setattr(mod, "make_link", spy)
    fake_bus(mod, monkeypatch, chunked(RMC.encode()))
    mod.main(["3"])
    assert modes == [0o660]


def test_sentences_reach_the_master_and_gpsdctl_gets_the_link(mod, monkeypatch, tmp_path):
    calls = []
    written = []
    monkeypatch.setattr(mod, "add_to_gpsd", lambda link: calls.append(link) or True)
    monkeypatch.setattr(mod, "write_master", lambda fd, data: written.append(data) or len(data))
    fake_bus(mod, monkeypatch, chunked(RMC.encode() + GGA.encode()))
    mod.main(["3"])
    assert calls == [str(mod.dev / "ttyGPS0")]
    assert b"".join(written) == (RMC + GGA).encode()


def test_feeder_keeps_feeding_after_gpsdctl_fails(mod, monkeypatch):
    tries = []
    written = []
    monkeypatch.setattr(mod, "add_to_gpsd", lambda link: tries.append(link) or False)
    monkeypatch.setattr(mod, "write_master", lambda fd, data: written.append(data) or len(data))
    monkeypatch.setattr(mod, "GPSDCTL_TOTAL_S", 6)
    monkeypatch.setattr(mod, "GPSDCTL_RETRY_S", 2)
    fake_bus(mod, monkeypatch, chunked((RMC + GGA).encode()) * 6)
    assert mod.main(["3"]) == 1       # ended by the fake bus going away
    assert len(tries) >= 2            # it was retried
    assert len(tries) <= 5            # and given up after the time was spent
    assert b"".join(written).count(b"$GNGGA") == 6   # every sentence still reached the pty


def test_gpsdctl_runs_with_the_gpsd_socket(mod, monkeypatch):
    got = {}

    class R:
        returncode = 0
    monkeypatch.setattr(mod.subprocess, "run", lambda cmd, **kw: got.update(cmd=cmd, env=kw["env"]) or R())
    monkeypatch.setattr(mod, "is_socket", lambda path: path == "/run/gpsd.sock")
    assert mod.real_add_to_gpsd("/dev/ttyGPS0") is True
    assert got["cmd"][-2:] == ["add", "/dev/ttyGPS0"]
    assert got["env"]["GPSD_SOCKET"] == "/run/gpsd.sock"
    # A second guard: should gpsdctl launch a gpsd anyway, it is a quiet one.
    assert got["env"]["GPSD_OPTIONS"] == "-b -n"


def test_no_gpsdctl_while_gpsds_socket_is_absent(mod, monkeypatch):
    # gpsdctl with no control socket launches a gpsd of its own, which takes
    # port 2947 from link705-gpsd (seen at boot on the bench).
    calls = []
    monkeypatch.setattr(mod.subprocess, "run", lambda cmd, **kw: calls.append(cmd))
    monkeypatch.setattr(mod, "is_socket", lambda path: False)
    assert mod.real_add_to_gpsd("/dev/ttyGPS0") is False
    assert calls == []


def test_is_socket_false_for_a_file_or_nothing(mod, tmp_path):
    f = tmp_path / "f"
    f.write_text("")
    assert mod.is_socket(str(f)) is False
    assert mod.is_socket(str(tmp_path / "missing")) is False


def test_gpsdctl_runs_once_the_socket_appears(mod, monkeypatch):
    calls = []

    class R:
        returncode = 0
    monkeypatch.setattr(mod, "add_to_gpsd", mod.real_add_to_gpsd)
    monkeypatch.setattr(mod.subprocess, "run", lambda cmd, **kw: calls.append(cmd) or R())
    monkeypatch.setattr(mod, "GPSDCTL_RETRY_S", 2)
    monkeypatch.setattr(mod, "GPSDCTL_TOTAL_S", 30)
    clock = {"t": 0.0}
    # gpsd's socket appears 5 s after the feeder found the module
    monkeypatch.setattr(mod, "is_socket", lambda path: clock["t"] >= 5.0)
    items = [(0.0, PAD)] + [(0.1 + 0.5 * i, c) for i, c in enumerate(chunked(GGA.encode()) * 6)]
    timed_bus(mod, monkeypatch, items)
    real_read = mod.read_chunk

    def read(fd):
        c = real_read(fd)
        clock["t"] = mod.monotonic()
        return c
    monkeypatch.setattr(mod, "read_chunk", read)
    mod.main(["3"])
    assert len(calls) == 1 and calls[0][-1].endswith("/ttyGPS0")


def test_missing_gpsdctl_is_a_failure_not_a_crash(mod, monkeypatch):
    def boom(*a, **k):
        raise FileNotFoundError("gpsdctl")
    monkeypatch.setattr(mod.subprocess, "run", boom)
    assert mod.real_add_to_gpsd("/x") is False


def test_feeder_never_writes_to_the_bus(mod):
    src = SCRIPT.read_text()
    assert "os.write(fd" not in src and "O_RDONLY" in src


def test_no_bytecode_left_beside_the_helper(mod):
    assert not (SCRIPT.parent / "__pycache__").exists()


def test_assembler_drops_non_ascii_line_even_with_a_matching_checksum(mod):
    a = mod.Assembler()
    raw = b"$GNGGA,1,\xe9,2*" + b"%02X" % mod_xor("GNGGA,1,?,2") + b"\r\n"
    assert a.feed(raw) == []
    assert a.feed(b"$GNGGA,1\x01,2*00\r\n") == []
    assert a.feed(GGA.encode()) == [GGA.strip()]


def mod_xor(text):
    c = 0
    for ch in text.encode():
        c ^= ch
    return c


def test_late_reader_gets_at_most_the_backlog_and_the_newest_sentence(mod, monkeypatch):
    sentences = [nmea("GNGGA,%06d,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,," % i) for i in range(60)]
    got = {}
    chunks = chunked("".join(sentences).encode())

    def read_chunk(fd):
        if chunks:
            return chunks.pop(0)
        r = os.open(str(mod.dev / "ttyGPS0"), os.O_RDONLY | os.O_NONBLOCK | os.O_NOCTTY)
        try:
            got["data"] = os.read(r, 65536)
        finally:
            os.close(r)
        raise OSError("end")
    fake_bus(mod, monkeypatch, [])
    monkeypatch.setattr(mod, "read_chunk", read_chunk)
    monkeypatch.setattr(mod, "sleep", lambda s: None)
    mod.main(["3"])
    data = got["data"]
    assert len(data) <= mod.BACKLOG_MAX + len(sentences[0]) + 2
    assert data.endswith(sentences[-1].encode())
    assert len(data) < sum(len(x) for x in sentences) / 2


def test_drop_old_decision_with_an_injected_queue_length(mod, monkeypatch):
    flushed = []
    monkeypatch.setattr(mod.termios, "tcflush", lambda fd, how: flushed.append(fd))
    for n, expect in ((0, []), (mod.BACKLOG_MAX, []), (mod.BACKLOG_MAX + 1, [7])):
        flushed.clear()
        monkeypatch.setattr(mod, "queue_len", lambda fd, n=n: n)
        mod.drop_old(7)
        assert flushed == expect


def test_assembler_keeps_a_sentence_after_junk_bytes(mod):
    a = mod.Assembler()
    assert a.feed(b"junk" + RMC.encode()) == [RMC.strip()]


# --- NMEA time to chrony through the ntpd shared memory (units 13 and 15) ---

# 18 December 2026, 12:35:19.50 UTC.
RMC26 = nmea("GNRMC,123519.50,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A")
RMC26_TIME = (1797597319, 500_000_000)


def test_rmc_time_of_a_valid_gn_sentence(mod):
    assert mod.rmc_time(RMC26.strip()) == RMC26_TIME


def test_rmc_time_of_a_gp_sentence_without_fraction(mod):
    line = nmea("GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W").strip()
    assert mod.rmc_time(line) == (1797597319, 0)


def test_rmc_time_none_without_a_fix(mod):
    line = nmea("GNRMC,123519.50,V,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,N").strip()
    assert mod.rmc_time(line) is None


def test_rmc_time_none_with_a_bad_checksum(mod):
    good = RMC26.strip()
    bad = good[:-2] + ("00" if good[-2:] != "00" else "01")
    assert mod.rmc_time(bad) is None


def test_rmc_time_none_without_date_or_time(mod):
    for body in ("GNRMC,123519.50,A,4807.038,N,01131.000,E,022.4,084.4,,003.1,W,A",
                 "GNRMC,,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A",
                 "GNRMC,123519.50,A,4807.038,N,01131.000,E"):
        assert mod.rmc_time(nmea(body).strip()) is None, body


def test_rmc_time_none_for_an_impossible_date(mod):
    for date in ("310226", "001226", "181326", "18122", "18122x"):
        body = "GNRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,%s,003.1,W,A" % date
        assert mod.rmc_time(nmea(body).strip()) is None, date
    # a second past 59 (a leap second) or a time that is not one
    for hms in ("123560", "246000", "1235"):
        body = "GNRMC,%s,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A" % hms
        assert mod.rmc_time(nmea(body).strip()) is None, hms


def test_rmc_time_none_before_2026(mod):
    # A module's GPS-week rollover gives a date some 19.6 years back: never set
    # the clock from it. The older RMC fixture is from 1994.
    assert mod.rmc_time(RMC.strip()) is None


def test_rmc_time_none_for_other_sentences(mod):
    assert mod.rmc_time(GGA.strip()) is None
    other = nmea("GLRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A").strip()
    assert mod.rmc_time(other) is None


def test_shm_units_outside_gpsds_and_keys(mod):
    assert mod.shm_unit(1) == 13 and mod.shm_unit(3) == 15
    assert mod.shm_key(15) == 0x4E54503F       # "NTP0" + 15


def test_shm_layout_is_ntpds_96_byte_shmtime(mod):
    S = mod.ShmTime
    offsets = {name: getattr(S, name).offset for name, _ in S._fields_}
    assert offsets == {
        "mode": 0, "count": 4, "clockTimeStampSec": 8, "clockTimeStampUSec": 16,
        "receiveTimeStampSec": 24, "receiveTimeStampUSec": 32, "leap": 36,
        "precision": 40, "nsamples": 44, "valid": 48, "clockTimeStampNSec": 52,
        "receiveTimeStampNSec": 56, "dummy": 60}
    import ctypes
    assert ctypes.sizeof(S) == 96


def test_put_sample_follows_the_count_valid_protocol(mod):
    seg = SegLog()
    mod.put_sample(seg, (1797597319, 500_000_000), (1797597320, 123_456_789))
    log = seg.log
    assert log[0] == ("valid", 0)
    assert log[1] == ("count", 1)
    assert log[-2] == ("count", 2)
    assert log[-1] == ("valid", 1)
    fields = dict(log[2:-2])
    assert fields == {
        "mode": 1,
        "clockTimeStampSec": 1797597319, "clockTimeStampUSec": 500000, "clockTimeStampNSec": 500_000_000,
        "receiveTimeStampSec": 1797597320, "receiveTimeStampUSec": 123456, "receiveTimeStampNSec": 123_456_789,
        "leap": 0, "precision": -1}
    mod.put_sample(seg, (1, 0), (2, 0))
    assert seg.count == 4


def test_put_sample_into_the_real_structure(mod):
    import struct
    buf = bytearray(96)
    seg = mod.ShmTime.from_buffer(buf)
    mod.put_sample(seg, (1797597319, 500_000_000), (1797597320, 123_456_789))
    got = struct.unpack_from("=ii q i 4x q iiiii II", buf)
    assert got == (1, 2, 1797597319, 500000, 1797597320, 123456, 0, -1, 0, 1,
                   500_000_000, 123_456_789)
    assert buf[60:] == bytes(36)


WALL0 = 1797597319_000_000_000


def timed_bus(mod, monkeypatch, items):
    """A fake bus whose chunks come at given monotonic times: items are (t, chunk).
    The wall clock is WALL0 + t."""
    items = list(items)
    now = {"t": 0.0}

    def read_chunk(fd):
        if not items:
            raise OSError("bus gone")
        now["t"], chunk = items.pop(0)
        return chunk
    monkeypatch.setattr(mod, "read_chunk", read_chunk)
    monkeypatch.setattr(mod, "open_bus", lambda bus: 99)
    monkeypatch.setattr(mod, "monotonic", lambda: now["t"])
    monkeypatch.setattr(mod, "wallclock_ns", lambda: WALL0 + int(now["t"] * 1e9))
    monkeypatch.setattr(mod, "write_master", lambda fd, data: len(data))


def at(t0, step, chunks):
    return [(t0 + i * step, c) for i, c in enumerate(chunks)]


def quiet(t0, t1):
    """Dry reads every 0.1 s from t0 to t1, as the feeder polls an idle bus."""
    return [(round(t0 + 0.1 * i, 3), PAD) for i in range(int(round((t1 - t0) / 0.1)) + 1)]


QUIET = quiet(-0.3, 0.0)


def test_a_fresh_rmc_gives_one_sample_to_its_bus_unit(mod, monkeypatch):
    parts = chunked(RMC26.encode())
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.05, parts) + [(0.5, PAD)])
    mod.main(["3"])
    assert mod.attached == [15]
    # received: the first read with data after the bus ran dry (the burst's start)
    assert mod.segs[0].samples() == [(RMC26_TIME, divmod(WALL0 + int(0.1 * 1e9), 10**9))]


def test_bus_1_uses_unit_13(mod, monkeypatch):
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.05, chunked(RMC26.encode())))
    mod.main(["1"])
    assert mod.attached == [13]
    assert len(mod.segs[0].samples()) == 1


def test_no_sample_without_a_fix_or_from_other_sentences(mod, monkeypatch):
    v = nmea("GNRMC,123519.50,V,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,N")
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.05, chunked((GGA + v + RMC).encode())))
    mod.main(["3"])
    assert mod.segs[0].samples() == []


def test_no_sample_from_a_backlog_read_after_a_stall(mod, monkeypatch):
    # The module keeps what the feeder did not read: after a stall (gpsdctl
    # hanging, say) the first sentences off the bus are seconds old. Only a
    # sentence read within a second of the bus last running dry is current.
    old = [nmea("GNRMC,1235%02d.00,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A" % s)
           for s in range(10, 16)]
    backlog = chunked("".join(old).encode())
    fresh = chunked(RMC26.encode())
    written = []
    timed_bus(mod, monkeypatch,
              QUIET + at(0.1, 0.03, chunked(GGA.encode()))
              + at(10.0, 0.03, backlog) + quiet(10.7, 11.0) + at(11.1, 0.03, fresh))
    monkeypatch.setattr(mod, "write_master", lambda fd, data: written.append(data) or len(data))
    mod.main(["3"])
    assert [c for c, r in mod.segs[0].samples()] == [RMC26_TIME]
    # gpsd still got every line; its own backlog is drop_old's business
    assert b"".join(written).count(b"$GNRMC") == len(old) + 1


def test_no_sample_before_the_bus_has_run_dry_once(mod, monkeypatch):
    # The first bytes after the feeder starts may be the module's old buffer.
    timed_bus(mod, monkeypatch, at(0.0, 0.03, chunked(RMC26.encode())))
    mod.main(["3"])
    assert mod.segs[0].samples() == []


def test_no_segment_without_a_module(mod, monkeypatch):
    timed_bus(mod, monkeypatch, at(0.0, 1.0, [PAD] * 8))
    assert mod.main(["3"]) == 0
    assert mod.attached == []


def test_a_segment_failure_keeps_feeding_gpsd(mod, monkeypatch, capsys):
    def boom(unit):
        raise OSError(13, "Permission denied")
    monkeypatch.setattr(mod, "attach_shm", boom)
    written = []
    data = (RMC26 + GGA + RMC26).encode()
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.03, chunked(data)))
    monkeypatch.setattr(mod, "write_master", lambda fd, d: written.append(d) or len(d))
    assert mod.main(["3"]) == 1          # ended by the fake bus going away
    assert b"".join(written) == data
    err = capsys.readouterr().err
    assert len(err.strip().splitlines()) == 1 and "15" in err


def test_real_attach_is_not_used_by_these_tests(mod):
    # The fixture's fake is in place; the real one is ctypes and libc only.
    src = SCRIPT.read_text()
    assert "import ctypes" in src and "shmget" in src and "shmat" in src
    assert "import sysv_ipc" not in src


GSA = nmea("GNGSA,A,3,10,23,32,27,08,,,,,,,,1.70,0.96,1.41")
GSV = nmea("GPGSV,3,1,11,10,63,137,17,07,61,098,15,05,59,290,20,08,54,157,30")


def stamp(t):
    return divmod(WALL0 + int(t * 1e9), 10**9)


def test_stamp_is_the_burst_start_when_rmc_comes_last(mod, monkeypatch):
    # The module sends GGA, GSA and GSV before RMC: the RMC is read some
    # hundreds of ms into the burst, but its time is that of the burst's start.
    burst = chunked((GGA + GSA + GSV + GSV + RMC26).encode())
    assert len(burst) > 8
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.035, burst) + [(0.9, PAD)])
    mod.main(["3"])
    assert mod.segs[0].samples() == [(RMC26_TIME, stamp(0.1))]


def test_a_pause_inside_the_burst_keeps_its_start(mod, monkeypatch):
    # The feeder may read faster than the module writes: padding in the middle
    # of a burst does not move its start.
    head = chunked((GGA + GSA).encode())
    tail = chunked((GSV + RMC26).encode())
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.035, head) + [(0.4, PAD)]
              + at(0.45, 0.035, tail))
    mod.main(["3"])
    assert mod.segs[0].samples() == [(RMC26_TIME, stamp(0.1))]


def test_each_second_gets_its_own_burst_start(mod, monkeypatch):
    rmc2 = nmea("GNRMC,123520.00,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A")
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.035, chunked((GGA + RMC26).encode()))
              + quiet(0.5, 1.0) + at(1.1, 0.035, chunked((GGA + rmc2).encode())) + [(1.5, PAD)])
    mod.main(["3"])
    assert mod.segs[0].samples() == [(RMC26_TIME, stamp(0.1)),
                                     ((RMC26_TIME[0] + 1, 0), stamp(1.1))]


def test_no_sample_without_a_burst_start(mod, monkeypatch):
    # An RMC whose burst start was used already (a second RMC in the same
    # burst) or never seen (data from the feeder's first read) gives none.
    timed_bus(mod, monkeypatch, QUIET + at(0.1, 0.035, chunked((RMC26 + GGA + RMC26).encode())))
    mod.main(["3"])
    assert mod.segs[0].samples() == [(RMC26_TIME, stamp(0.1))]


def test_never_replaces_a_device_of_that_name(mod, monkeypatch, capsys):
    # The port lives in /dev: a file there that is not the feeder's own link
    # is left alone, and the feeder stops.
    dev = mod.dev / "ttyGPS0"
    dev.write_text("a device")
    fake_bus(mod, monkeypatch, chunked(RMC.encode()) * 3)
    assert mod.main(["3"]) == 1
    assert dev.read_text() == "a device" and not dev.is_symlink()
    assert "ttyGPS0" in capsys.readouterr().err


def second(n, rmc_body_time, vtg=True, start=0.1):
    """One second of the module's output: a burst at n + start (GGA, RMC),
    one dry poll, then VTG, then the bus idle until the next second."""
    rmc = nmea("GNRMC,%s,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A" % rmc_body_time)
    vtg_s = nmea("GNVTG,084.4,T,,M,022.4,N,041.5,K,A")
    out = at(n + start, 0.035, chunked((GGA + rmc).encode()))
    if vtg:
        out += [(n + 0.45, PAD)] + at(n + 0.5, 0.035, chunked(vtg_s.encode()))
    return out + quiet(n + 0.6, n + 1.0)


def test_a_pause_between_rmc_and_vtg_does_not_start_a_burst(mod, monkeypatch):
    # The PA1010D sends VTG after RMC. A dry poll between them must not make
    # VTG the start of a burst whose stamp the next second's RMC would take.
    items = QUIET + second(0, "123519.00") + second(1, "123520.00") + second(2, "123521.00")
    timed_bus(mod, monkeypatch, items)
    mod.main(["3"])
    assert mod.segs[0].samples() == [((RMC26_TIME[0], 0), stamp(0.1)),
                                     ((RMC26_TIME[0] + 1, 0), stamp(1.1)),
                                     ((RMC26_TIME[0] + 2, 0), stamp(2.1))]


def test_a_lost_rmc_leaves_no_start_for_the_next_second(mod, monkeypatch):
    # Second 0's RMC fails its checksum: its start must not stamp second 1's
    # RMC. The idle polls are irregular (a loaded card).
    bad = nmea("GNRMC,123519.00,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A")
    bad = bad[:-4] + ("00" if bad[-4:-2] != "00" else "01") + "\r\n"
    rmc1 = nmea("GNRMC,123520.00,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A")
    # Second 0's burst is read late (0.28); second 1's starts at 1.10, less
    # than 0.9 s later.
    items = (quiet(-0.3, 0.2) + at(0.28, 0.035, chunked((GGA + bad).encode()))
             + [(0.52, PAD), (0.66, PAD), (0.73, PAD), (0.88, PAD), (1.01, PAD)]
             + at(1.10, 0.035, chunked((GGA + rmc1).encode())) + quiet(1.6, 1.9))
    timed_bus(mod, monkeypatch, items)
    mod.main(["3"])
    assert mod.segs[0].samples() == [((RMC26_TIME[0] + 1, 0), stamp(1.10))]


def test_no_start_when_the_loop_was_held_up(mod, monkeypatch):
    # The last dry read was long before the first data read (the loop was
    # busy): the burst may have begun any time in between, so no sample for
    # that second; the next second is stamped as usual.
    items = (QUIET + at(0.6, 0.035, chunked((GGA + RMC26).encode()))
             + quiet(1.4, 2.0) + second(2, "123521.00", vtg=False))
    timed_bus(mod, monkeypatch, items)
    mod.main(["3"])
    assert mod.segs[0].samples() == [((RMC26_TIME[0] + 2, 0), stamp(2.1))]


def test_gpsdctl_cannot_hold_the_read_loop_long(mod, monkeypatch):
    got = {}

    class R:
        returncode = 0
    monkeypatch.setattr(mod, "is_socket", lambda path: True)
    monkeypatch.setattr(mod.subprocess, "run", lambda cmd, **kw: got.update(kw) or R())
    mod.real_add_to_gpsd("/dev/ttyGPS0")
    assert got["timeout"] <= 1.0


def test_a_lost_rmc_then_a_short_gap_carries_no_start(mod, monkeypatch):
    # Re-review: second 19's RMC is lost, then only two dry polls before
    # second 20 (too short a gap to start a burst): second 20's RMC must not
    # take second 19's start (it was stamped at +0.35 instead of ~1.15).
    bad = RMC26[:-4] + ("00" if RMC26[-4:-2] != "00" else "01") + "\r\n"
    rmc2 = nmea("GNRMC,123520.00,A,4807.038,N,01131.000,E,022.4,084.4,181226,003.1,W,A")
    items = (quiet(0.0, 0.3) + at(0.35, 0.035, chunked((GGA + bad).encode()))
             + [(0.95, PAD), (1.05, PAD)] + at(1.15, 0.035, chunked((GGA + rmc2).encode()))
             + [(1.6, PAD)])
    timed_bus(mod, monkeypatch, items)
    mod.main(["3"])
    assert mod.segs[0].samples() == []
