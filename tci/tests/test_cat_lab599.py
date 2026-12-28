"""The TX-500MP's CAT driver: what qFT8's TX-500MP entry does, in TS-2000 protocol.

From the bench (docs/bench-results.md, 2026-12-17): MD6; selects DIG, a
frequency set keeps it, and in TS-2000 protocol MD; and IF; say 2 for USB and
DIG alike, so the driver remembers the mode it set. MD3; and MD7; are never
written: the radio transmits continuously in CW and CW-R.
"""
import pytest

from fake_tx500mp import FakeTX500MP
from link705tci.cat_lab599 import CatError, Lab599, ModeBlocked


def drv(radio):
    return Lab599(radio, timeout=0.05)


def test_identify_accepts_both_protocols():
    assert drv(FakeTX500MP()).identify() == "019"
    assert drv(FakeTX500MP(lab599=True)).identify() == "505"


def test_identify_refuses_another_radio():
    class Other(FakeTX500MP):
        def _do(self, cmd):
            self._say("ID021;") if cmd == "ID" else super()._do(cmd)
    with pytest.raises(CatError):
        drv(Other()).identify()


def test_a_silent_radio_times_out():
    with pytest.raises(CatError):
        drv(FakeTX500MP(silent=True)).identify()


def test_a_rejected_command_is_an_error():
    with pytest.raises(CatError):
        drv(FakeTX500MP(rejects={"ID"})).identify()


def test_bytes_waiting_before_a_query_are_thrown_away():
    r = FakeTX500MP()
    r.noise = b"FA00014074000;"
    assert drv(r).identify() == "019"


def test_set_frequency_writes_eleven_digits_and_reads_it_back():
    r = FakeTX500MP()
    drv(r).set_frequency(14074000)
    assert r.freq == 14074000
    assert "FA00014074000;" in r.writes and "FA;" in r.writes


def test_a_frequency_the_radio_did_not_take_is_an_error():
    class Stuck(FakeTX500MP):
        def _do(self, cmd):
            if cmd.startswith("FA") and cmd != "FA":
                return
            super()._do(cmd)
    with pytest.raises(CatError):
        drv(Stuck()).set_frequency(14074000)


@pytest.mark.parametrize("name,digit", [("lsb", 1), ("usb", 2), ("nfm", 4), ("am", 5),
                                        ("digu", 6)])
def test_each_mode_is_its_ts2000_digit(name, digit):
    r = FakeTX500MP(mode=1 if digit != 1 else 2)
    drv(r).set_mode(name)
    assert r.mode == digit and f"MD{digit};" in r.writes


@pytest.mark.parametrize("name", ["cw", "cwr", "CW", "digl", "wfm"])
def test_cw_and_unknown_modes_are_never_written(name):
    r = FakeTX500MP()
    with pytest.raises(ModeBlocked):
        drv(r).set_mode(name)
    assert r.writes == []


@pytest.mark.parametrize("cmd", ["MD3;", "MD7;", "FA;MD7;", "MD3;MD2;"])
def test_raw_cw_commands_are_refused_at_the_port(cmd):
    r = FakeTX500MP()
    with pytest.raises(ModeBlocked):
        drv(r).send(cmd)
    assert r.writes == []


def test_status_reads_frequency_and_transmit():
    r = FakeTX500MP(freq=10136000)
    r.tx = True
    s = drv(r).status()
    assert (s.freq, s.tx) == (10136000, True)


def test_dig_is_remembered_because_the_radio_says_2():
    r = FakeTX500MP(mode=2)
    d = drv(r)
    d.set_mode("digu")
    assert r.mode == 6
    assert d.status().mode == "digu"
    d.set_frequency(14074000)          # a frequency set keeps DIG (bench)
    assert d.status().mode == "digu"


def test_mode_2_is_usb_when_the_driver_did_not_set_dig():
    assert drv(FakeTX500MP(mode=2)).status().mode == "usb"


def test_mode_6_read_back_in_lab599_protocol_is_dig():
    assert drv(FakeTX500MP(mode=6, lab599=True)).status().mode == "digu"


def test_a_radio_found_in_cw_is_reported_as_cw():
    # So that the protocol refuses to key it.
    assert drv(FakeTX500MP(mode=3)).status().mode == "cw"
    assert drv(FakeTX500MP(mode=7)).status().mode == "cwr"


def test_a_mode_changed_by_hand_from_dig_is_seen_when_it_is_not_2():
    r = FakeTX500MP(mode=2)
    d = drv(r)
    d.set_mode("digu")
    r.mode = 1                          # LSB selected on the radio
    assert d.status().mode == "lsb"
    r.mode = 2                          # USB by hand reads like DIG: unknowable
    assert d.status().mode == "usb"     # once the radio left DIG, 2 means USB again


def test_key_and_unkey():
    r = FakeTX500MP()
    d = drv(r)
    d.key()
    assert r.tx
    d.unkey()
    assert not r.tx and r.writes[-1] == "RX;"


def test_the_modes_offered():
    assert Lab599.modes == ("am", "lsb", "usb", "nfm", "digu")


def test_the_fake_answers_IF_as_the_radio_did_on_the_bench():
    r = FakeTX500MP(freq=7074000, mode=2)
    r.write(b"IF;")
    assert r.read(64) == b"IF00007074000     +000000000020000000;"


# The receive filter (FL), for TCI's rx_filter_band. The radio has four
# receive filters chosen by number; their widths were measured on the bench
# (docs/bench-results.md, 2026-12-28) and differ between DIG and USB.

def test_the_band_of_the_filter_in_use_by_mode():
    radio = FakeTX500MP(mode=6)
    d = drv(radio)
    assert d.filter_band("digu") == (220, 3200)
    radio.fl = "21"
    assert d.filter_band("digu") == (350, 1500)
    assert d.filter_band("usb") == (320, 2710)


def test_a_mode_whose_filters_were_not_measured_has_no_band():
    radio = FakeTX500MP()
    d = drv(radio)
    assert d.filter_band("lsb") is None
    assert d.set_filter_band("am", 200, 2800) is None
    assert not any(w.startswith("FL") and w != "FL;" for w in radio.writes)


@pytest.mark.parametrize("asked, number, band", [
    ((200, 2800), 0, (220, 3200)),     # wider than any at the low end: the widest
    ((800, 2200), 1, (270, 2250)),     # the narrowest that holds it
    ((1100, 1900), 1, (270, 2250)),
    ((400, 1400), 2, (350, 1500)),
    ((600, 900), 3, (530, 980)),
    ((270, 2250), 1, (270, 2250)),     # a filter's own band selects that filter again
    ((100, 5000), 0, (220, 3200)),
])
def test_a_set_selects_the_narrowest_filter_that_holds_the_band(asked, number, band):
    radio = FakeTX500MP(mode=6)
    radio.fl = "31"
    assert drv(radio).set_filter_band("digu", *asked) == band
    assert radio.fl == f"{number}1"          # the transmit filter is left as it was


def test_a_set_writes_nothing_when_the_filter_is_in_use_already():
    radio = FakeTX500MP(mode=6)
    radio.fl = "10"
    assert drv(radio).set_filter_band("digu", 800, 2200) == (270, 2250)
    assert not any(w.startswith("FL") and w != "FL;" for w in radio.writes)


def test_a_filter_the_radio_does_not_take_is_an_error():
    class Stuck(FakeTX500MP):
        def _do(self, cmd):
            if cmd.startswith("FL") and cmd != "FL":
                return
            super()._do(cmd)
    with pytest.raises(CatError):
        drv(Stuck(mode=6)).set_filter_band("digu", 800, 2200)


def test_an_fl_answer_that_is_not_understood_is_an_error():
    class Odd(FakeTX500MP):
        def _do(self, cmd):
            self._say("FL9;") if cmd == "FL" else super()._do(cmd)
    with pytest.raises(CatError):
        drv(Odd()).filter_band("usb")
