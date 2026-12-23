"""The program's settings, from the environment the unit gives it."""
import subprocess

import pytest

from link705tci import main


def env(**kw):
    e = {"CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600",
         "TCI_AUDIO_DEVICE": "plughw:CARD=DigirigZero,DEV=0", "TCI_DEVICE_NAME": "Lab599 TX-500MP"}
    e.update(kw)
    return {k: v for k, v in e.items() if v is not None}


def test_defaults():
    c = main.config(env())
    assert (c.port, c.bind, c.max_tx, c.silence, c.program) == (40001, "", 180.0, 1.0, "Link705")
    assert c.vfo_limits == (100000, 56000000)
    assert c.tx_buffer_ms == 300


def test_values_from_the_environment():
    c = main.config(env(TCI_PORT="40002", TCI_BIND="100.64.1.2", TCI_MAX_TX_SECONDS="120",
                        CAT_DRIVER="hamlib", RIGCTLD_PORT="4533"))
    assert (c.port, c.bind, c.max_tx, c.driver, c.rigctld_port) == \
        (40002, "100.64.1.2", 120.0, "hamlib", 4533)


@pytest.mark.parametrize("bad", [dict(CAT_DRIVER="yaesu"), dict(CAT_DRIVER=None),
                                 dict(TCI_AUDIO_DEVICE=None), dict(TCI_PORT="http"),
                                 dict(TCI_MAX_TX_SECONDS="0"), dict(TCI_MAX_TX_SECONDS="601"),
                                 dict(CAT_DEVICE=None), dict(CAT_BAUD="fast")])
def test_bad_settings_are_refused_with_a_message(bad):
    with pytest.raises(main.ConfigError):
        main.config(env(**bad))


def test_the_hamlib_data_modes_default_to_hamlibs_own_names():
    c = main.config(env(CAT_DRIVER="hamlib"))
    assert (c.hamlib_digu, c.hamlib_digl) == ("PKTUSB", "PKTLSB")


def test_a_profile_can_name_the_data_modes_or_leave_one_out():
    c = main.config(env(CAT_DRIVER="hamlib", HAMLIB_DIGU="pktlsb", HAMLIB_DIGL="none"))
    assert (c.hamlib_digu, c.hamlib_digl) == ("PKTLSB", None)
    cat = main.make_cat(c)
    assert "digl" not in cat.modes and "digu" in cat.modes


@pytest.mark.parametrize("bad", [dict(HAMLIB_DIGU="CW"), dict(HAMLIB_DIGL="CWR"),
                                 dict(HAMLIB_DIGU="RTTY"), dict(HAMLIB_DIGU="PKTLSB", HAMLIB_DIGL="PKTLSB")])
def test_bad_data_modes_are_refused(bad):
    with pytest.raises(main.ConfigError):
        main.config(env(CAT_DRIVER="hamlib", **bad))


def test_hamlib_needs_no_serial_device_here():
    c = main.config(env(CAT_DRIVER="hamlib", CAT_DEVICE=None, CAT_BAUD=None))
    assert c.driver == "hamlib"


def test_config_channel_default_mono_and_rejects_other():
    assert main.config(env()).channel == "mono"
    assert main.config(env(TCI_AUDIO_CHANNEL="")).channel == "mono"
    assert main.config(env(TCI_AUDIO_CHANNEL="left")).channel == "left"
    assert main.config(env(TCI_AUDIO_CHANNEL="right")).channel == "right"
    with pytest.raises(main.ConfigError):
        main.config(env(TCI_AUDIO_CHANNEL="both"))


# The name clients are told

@pytest.mark.parametrize("answer,want", [
    ('s "tx500mp"\n', "link705-tx500mp"),
    ('s "TX500MP"\n', "link705-tx500mp"),
    ('s "qmx-p"\n', "link705-qmx-p"),
    ('s "link705"\n', "link705"),
    ('s "Link705"\n', "link705"),
    ('s "link705-2"\n', "link705-link705-2"),   # avahi's own name for a second card called link705
    ('', "link705"),
    ('s "a b"\n', "link705"),
    ('s "x;trx:0,true"\n', "link705"),
])
def test_clients_are_told_link705_and_the_cards_name_when_it_has_another(answer, want):
    from link705tci.main import card_device
    assert card_device(lambda: answer) == want


@pytest.mark.parametrize("error", [OSError("no busctl"),
                                   subprocess.TimeoutExpired("busctl", 2),
                                   subprocess.CalledProcessError(1, "busctl")])
def test_clients_are_told_link705_when_avahi_does_not_answer(error):
    from link705tci.main import card_device

    def ask():
        raise error
    assert card_device(ask) == "link705"


def test_a_trial_name_takes_the_place_of_the_cards_name():
    """TCI_DEVICE_AS, given to the unit by hand: RadioMail 2.1.0 (13) lists only a
    server that says device:OpenX6X00."""
    assert main.config(env()).device_as == ""
    assert main.config(env(TCI_DEVICE_AS=" OpenX6X00 ")).device_as == "OpenX6X00"
    assert main.device_for(main.config(env(TCI_DEVICE_AS="OpenX6X00"))) == "OpenX6X00"
    assert main.device_for(main.config(env())) is main.card_device


@pytest.mark.parametrize("bad", ["a;trx:0,true", "a,b", "a:b", "x" * 33, "-x", "ä"])
def test_a_trial_name_that_would_break_a_tci_line_is_refused(bad):
    with pytest.raises(main.ConfigError):
        main.config(env(TCI_DEVICE_AS=bad))
