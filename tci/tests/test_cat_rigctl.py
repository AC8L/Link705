"""The Hamlib back end: the TCI server talks to rigctld on localhost.

rigctld's extended protocol (commands starting "+\\") answers every command
with its name, "Key: value" lines, and "RPRT n" (0 is success). TCI's mode
names map to Hamlib's; CW in any form is never sent.
"""
import pytest

from fake_rigctld import FakeRigctld
from link705tci.cat_rigctl import CatError, ModeBlocked, Rigctl


def test_status_reads_frequency_mode_and_ptt():
    s = Rigctl(FakeRigctld(freq=14078000, mode="PKTLSB", ptt=0)).status()
    assert (s.freq, s.mode, s.tx) == (14078000, "digl", False)


def test_a_reply_that_arrives_in_pieces_is_put_together():
    r = FakeRigctld()
    r.split_replies = True
    assert Rigctl(r).status().freq == 14078000


def test_set_frequency_is_sent_as_a_whole_number_of_hz():
    r = FakeRigctld()
    Rigctl(r).set_frequency(14074000)
    assert "+\\set_freq 14074000" in r.sent and r.freq == 14074000


@pytest.mark.parametrize("tci,hamlib", [("usb", "USB"), ("lsb", "LSB"), ("am", "AM"),
                                        ("nfm", "FM"), ("digu", "PKTUSB"), ("digl", "PKTLSB")])
def test_tci_modes_map_to_hamlib_modes_with_the_default_passband(tci, hamlib):
    r = FakeRigctld()
    Rigctl(r).set_mode(tci)
    assert f"+\\set_mode {hamlib} 0" in r.sent


@pytest.mark.parametrize("hamlib,tci", [("USB", "usb"), ("PKTUSB", "digu"), ("FM", "nfm"),
                                        ("CW", "cw"), ("CWR", "cwr"), ("RTTY", "rtty")])
def test_hamlib_modes_read_back_as_tci_names(hamlib, tci):
    assert Rigctl(FakeRigctld(mode=hamlib)).status().mode == tci


@pytest.mark.parametrize("name", ["cw", "cwr", "CW", "wfm", "drm"])
def test_cw_and_unknown_modes_are_never_sent(name):
    r = FakeRigctld()
    with pytest.raises(ModeBlocked):
        Rigctl(r).set_mode(name)
    assert r.sent == []


def test_key_and_unkey():
    r = FakeRigctld()
    c = Rigctl(r)
    c.key()
    assert r.ptt == 1
    c.unkey()
    assert r.ptt == 0 and r.sent[-1] == "+\\set_ptt 0"


def test_a_failed_command_is_an_error():
    with pytest.raises(CatError):
        Rigctl(FakeRigctld(fail={"set_freq"})).set_frequency(14074000)


def test_a_closed_socket_is_an_error():
    class Closed(FakeRigctld):
        def recv(self, n):
            return b""
    with pytest.raises(CatError):
        Rigctl(Closed()).status()


def test_the_modes_offered_include_both_data_modes():
    assert Rigctl(FakeRigctld()).modes == ("am", "lsb", "usb", "nfm", "digl", "digu")


# A radio whose data modes Hamlib names the other way round: the QMX+, where
# Hamlib 4.6.2's PKTLSB sends MD6; (its FT8 mode) and PKTUSB sends MD9;
# (bench, 2026-12-17). The radio profile says which Hamlib mode each is.

def test_a_profiles_digu_is_the_hamlib_mode_sent():
    r = FakeRigctld()
    Rigctl(r, digu="PKTLSB", digl=None).set_mode("digu")
    assert "+\\set_mode PKTLSB 0" in r.sent


def test_a_profiles_digu_reads_back_as_digu():
    assert Rigctl(FakeRigctld(mode="PKTLSB"), digu="PKTLSB", digl=None).status().mode == "digu"


def test_a_data_mode_the_profile_leaves_out_is_neither_offered_nor_sent():
    r = FakeRigctld()
    c = Rigctl(r, digu="PKTLSB", digl=None)
    assert "digl" not in c.modes and "digu" in c.modes
    with pytest.raises(ModeBlocked):
        c.set_mode("digl")
    assert r.sent == []


def test_a_data_mode_on_usb_reads_back_as_the_data_mode():
    # a radio with no data mode of its own: USB is its digital mode too
    assert Rigctl(FakeRigctld(mode="USB"), digu="USB", digl=None).status().mode == "digu"


# The link to rigctld, which the unit may restart

def test_link_connects_on_first_use_and_again_after_rigctld_went_away():
    from link705tci.cat_rigctl import RigctlLink
    made = []

    class Dies(FakeRigctld):
        def recv(self, n):
            return b"" if self.dead else super().recv(n)

    def connect():
        r = Dies(freq=7074000 + len(made))
        r.dead = False
        made.append(r)
        return r
    link = RigctlLink(connect)
    assert made == []
    assert link.status().freq == 7074000
    made[0].dead = True
    with pytest.raises(CatError):
        link.status()
    assert link.status().freq == 7074001       # a new connection
    assert len(made) == 2


def test_link_that_cannot_connect_is_a_cat_error():
    from link705tci.cat_rigctl import RigctlLink

    def refuse():
        raise ConnectionRefusedError("rigctld is not running")
    with pytest.raises(CatError):
        RigctlLink(refuse).status()


# A radio whose PTT is not used (CAT_PTT=NONE: VOX, or keyed by hand)

def test_without_ptt_the_radio_is_never_asked_for_it_nor_told():
    r = FakeRigctld(ptt=1)
    c = Rigctl(r, ptt=False)
    assert c.status().tx is False
    c.key()
    assert c.status().tx is True
    c.unkey()
    assert c.status().tx is False
    assert not [x for x in r.sent if "ptt" in x]


def test_a_link_without_ptt_passes_it_on():
    from link705tci.cat_rigctl import RigctlLink
    r = FakeRigctld()
    link = RigctlLink(lambda: r, ptt=False)
    link.key()
    assert link.status().tx is True
    link.unkey()
    assert link.status().tx is False
    assert not [x for x in r.sent if "ptt" in x]
