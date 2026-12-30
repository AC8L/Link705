"""The program's settings, from the environment the unit gives it."""
import subprocess

import pytest

from fake_rigctld import FakeRigctld
from link705tci import main
from link705tci.catbase import CatError


def env(**kw):
    e = {"CAT_DRIVER": "lab599", "CAT_DEVICE": "/dev/ttySC1", "CAT_BAUD": "9600",
         "TCI_AUDIO_DEVICE": "plughw:CARD=DigirigZero,DEV=0", "TCI_DEVICE_NAME": "Lab599 TX-500MP"}
    e.update(kw)
    return {k: v for k, v in e.items() if v is not None}


def test_defaults():
    c = main.config(env())
    assert (c.port, c.bind, c.max_tx, c.silence, c.program) == (40001, "", 180.0, 1.0, "esdr")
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


def not_asked():
    raise AssertionError("avahi was asked")


def test_link705_name_takes_the_place_of_avahis_answer(monkeypatch):
    from link705tci.main import card_device
    monkeypatch.setenv("LINK705_NAME", "Shack-Pi")
    assert card_device(not_asked) == "link705-shack-pi"
    monkeypatch.setenv("LINK705_NAME", "Link705")
    assert card_device(not_asked) == "link705"


@pytest.mark.parametrize("name", ["", "a b", "x" * 64, "x;trx:0,true", "shack\n"])
def test_link705_name_that_is_no_name_is_plain_link705(monkeypatch, name):
    from link705tci.main import card_device
    monkeypatch.setenv("LINK705_NAME", name)
    assert card_device(not_asked) == "link705"


def test_without_link705_name_avahi_is_asked_as_before(monkeypatch):
    from link705tci.main import card_device
    monkeypatch.delenv("LINK705_NAME", raising=False)
    asked = []

    def ask():
        asked.append(True)
        return 's "tx500mp"\n'
    assert card_device(ask) == "link705-tx500mp"
    assert asked == [True]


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


# The PTT method

def test_the_ptt_method_defaults_to_cat():
    assert main.config(env()).ptt == "RIG"
    assert main.config(env(CAT_PTT="")).ptt == "RIG"


@pytest.mark.parametrize("ptt", ["RIG", "RTS", "DTR", "NONE"])
def test_the_ptt_methods(ptt):
    assert main.config(env(CAT_DRIVER="hamlib", HAMLIB_MODEL="3073", CAT_PTT=ptt)).ptt == ptt


@pytest.mark.parametrize("bad", ["CAT", "rts", "VOX"])
def test_an_unknown_ptt_method_is_refused(bad):
    with pytest.raises(main.ConfigError):
        main.config(env(CAT_PTT=bad))


@pytest.mark.parametrize("ptt,used", [("RIG", True), ("RTS", True), ("DTR", True), ("NONE", False)])
def test_the_link_leaves_ptt_alone_only_with_no_method(monkeypatch, ptt, used):
    r = FakeRigctld()
    monkeypatch.setattr(main.socket, "create_connection", lambda *a, **kw: r)
    cat = main.make_cat(main.config(env(CAT_DRIVER="hamlib", HAMLIB_MODEL="3073", CAT_PTT=ptt)))
    cat.key()
    cat.unkey()
    assert [x for x in r.sent if "ptt" in x] == (["+\\set_ptt 1", "+\\set_ptt 0"] if used else [])


@pytest.mark.parametrize("model", ["2050", "2060"])
def test_a_lab599_radio_through_hamlib_is_keyed_by_cat_whatever_is_set(model):
    c = main.config(env(CAT_DRIVER="hamlib", HAMLIB_MODEL=model, CAT_PTT="NONE"))
    assert c.ptt == "RIG"


# Whether the radio answers, on record from the start

class StartCat:
    def __init__(self, unkey_fails):
        self.unkey_fails = unkey_fails

    def identify(self):
        return "019"

    def unkey(self):
        if self.unkey_fails:
            raise CatError("no answer")


@pytest.mark.parametrize("driver", ["lab599", "hamlib"])
@pytest.mark.parametrize("fails,word", [(False, "connected\n"), (True, "disconnected\n")])
def test_the_start_up_exchange_is_noted_and_the_server_gets_the_record(
        monkeypatch, tmp_path, driver, fails, word):
    path = tmp_path / "rig-status"
    for k, v in env(CAT_DRIVER=driver, TCI_RIG_STATUS=str(path)).items():
        monkeypatch.setenv(k, v)
    monkeypatch.setattr(main, "make_cat", lambda c: StartCat(fails))
    seen = []

    async def serve(c, cat, log, rig_status):
        seen.append(path.read_text())
        rig_status.note(fails)
        seen.append(path.read_text())
    monkeypatch.setattr(main, "serve", serve)
    assert main.main() == 0
    assert seen[0] == word and seen[1] != word


def test_without_the_variable_nothing_is_written(monkeypatch, tmp_path):
    for k, v in env().items():
        monkeypatch.setenv(k, v)
    monkeypatch.delenv("TCI_RIG_STATUS", raising=False)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(main, "make_cat", lambda c: StartCat(False))

    async def serve(c, cat, log, rig_status):
        rig_status.note(False)
    monkeypatch.setattr(main, "serve", serve)
    assert main.main() == 0
    assert list(tmp_path.iterdir()) == []
