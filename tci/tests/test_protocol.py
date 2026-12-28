"""TCI's text commands (TCI 2.1, section 4), as the card's server answers them.

Names go out in lower case: JTDX looks incoming names up as written, in lower
case ("channels_count", "vfo"), and the spec says case does not matter. Every
accepted change is sent back to every client, as ExpertSDR3 does; JTDX waits
for those echoes (vfo, modulation, trx, audio_start, start).
"""
import pytest

from link705tci import frames
from link705tci.protocol import (Key, Protocol, ReadFilter, SetFilter, SetFrequency, SetMode,
                                 Unkey, format_command, parse)

MODES = ("am", "lsb", "usb", "nfm", "digu")


def proto(**kw):
    args = dict(program="esdr", device="Lab599 TX-500MP", vfo_limits=(100000, 56000000),
                modes=MODES, freq=7074000, mode="digu")
    args.update(kw)
    return Protocol(**args)


# Parsing and formatting

def test_parse_splits_one_message_into_commands():
    assert parse("VFO:0,0,14074000;trx:0;START;") == [
        ("vfo", ["0", "0", "14074000"]), ("trx", ["0"]), ("start", [])]


def test_parse_ignores_whitespace_and_empty_commands():
    assert parse(" audio_start:0 ; ;\n") == [("audio_start", ["0"])]


def test_format_is_lower_case_with_booleans_as_words():
    assert format_command("TRX", 0, True) == "trx:0,true;"
    assert format_command("READY") == "ready;"


# The greeting

def test_greeting_starts_with_protocol_and_ends_with_ready_then_start():
    g = proto().greeting()
    assert g[0] == "protocol:esdr,2.1;"
    assert g[-2:] == ["ready;", "start;"]


def test_greeting_describes_one_transceiver_with_one_channel_and_no_cw():
    g = proto().greeting()
    for line in ("device:Lab599 TX-500MP;", "receive_only:false;", "trx_count:1;",
                 "channels_count:1;", "vfo_limits:100000,56000000;",
                 "modulations_list:am,lsb,usb,nfm,digu;"):
        assert line in g
    assert not any("cw" in line for line in g if line.startswith("modulations_list"))


def test_greeting_gives_the_current_state_before_ready():
    g = proto().greeting()
    state = g[: g.index("ready;")]
    for line in ("dds:0,7074000;", "if:0,0,0;", "vfo:0,0,7074000;", "modulation:0,digu;",
                 "trx:0,false;", "tune:0,false;", "tx_enable:0,true;",
                 "split_enable:0,false;"):
        assert line in state


def test_cw_is_never_listed_even_if_the_radio_offers_it():
    g = proto(modes=("usb", "cw", "CWR", "digu")).greeting()
    assert "modulations_list:usb,digu;" in g


# Frequency

def test_vfo_set_tunes_the_radio_and_tells_everyone():
    p = proto()
    r = p.handle("vfo:0,0,14074000;")
    assert r.actions == [SetFrequency(14074000)]
    assert r.to_all == ["vfo:0,0,14074000;", "dds:0,14074000;"]
    assert p.freq == 14074000


def test_dds_set_does_the_same_as_vfo():
    r = proto().handle("DDS:0,10136000;")
    assert r.actions == [SetFrequency(10136000)]
    assert "vfo:0,0,10136000;" in r.to_all


def test_vfo_read_answers_only_the_asker():
    r = proto().handle("vfo:0,0;")
    assert r.actions == [] and r.to_all == []
    assert r.to_me == ["vfo:0,0,7074000;"]


@pytest.mark.parametrize("cmd", ["vfo:0,0,50000;", "vfo:0,0,60000000;", "vfo:0,0,abc;",
                                 "vfo:1,0,14074000;", "vfo:0,1,14074000;"])
def test_vfo_out_of_range_or_for_another_receiver_or_channel_b_is_not_acted_on(cmd):
    r = proto().handle(cmd)
    assert r.actions == []
    assert r.to_me == ["vfo:0,0,7074000;"] or r.to_me[0].endswith(",7074000;")


def test_if_offset_stays_zero():
    r = proto().handle("if:0,0,1500;")
    assert r.actions == [] and r.to_me == ["if:0,0,0;"]


# Mode

def test_modulation_set_changes_the_radio_mode():
    p = proto(mode="usb")
    r = p.handle("modulation:0,DIGU;")
    assert r.actions == [SetMode("digu")]
    assert r.to_all == ["modulation:0,digu;"]


@pytest.mark.parametrize("m", ["cw", "CW", "cwr", "cwl", "cwu"])
def test_cw_is_refused_and_the_current_mode_said_again(m):
    p = proto(modes=MODES + ("cw",))
    r = p.handle(f"modulation:0,{m};")
    assert r.actions == []
    assert r.to_me == ["modulation:0,digu;"]
    assert r.refused


def test_a_mode_the_radio_does_not_list_is_not_acted_on():
    r = proto().handle("modulation:0,wfm;")
    assert r.actions == [] and r.to_me == ["modulation:0,digu;"]


# Transmit

def test_trx_true_keys_and_false_unkeys():
    p = proto()
    r = p.handle("trx:0,true,tci;")
    assert r.actions == [Key()] and r.to_all == ["trx:0,true;"] and p.trx
    r = p.handle("trx:0,false;")
    assert r.actions == [Unkey()] and r.to_all == ["trx:0,false;"] and not p.trx


def test_trx_for_another_transceiver_is_answered_false():
    r = proto().handle("trx:1,true;")
    assert r.actions == [] and r.to_me == ["trx:1,false;"]


def test_trx_true_is_refused_while_in_a_mode_that_must_not_transmit():
    # A radio left in CW by hand: the server never keys it.
    p = proto(mode="cw")
    r = p.handle("trx:0,true;")
    assert r.actions == [] and r.to_me == ["trx:0,false;"] and r.refused


def test_tune_is_refused():
    r = proto().handle("tune:0,true;")
    assert r.actions == [] and r.to_me == ["tune:0,false;"]


def test_stop_unkeys_a_keyed_radio():
    p = proto()
    p.handle("trx:0,true;")
    r = p.handle("stop;")
    assert Unkey() in r.actions and "trx:0,false;" in r.to_all


def test_start_is_answered():
    assert proto().handle("start;").to_me == ["start;"]


# Settings JTDX and others ask for

def test_split_and_a_second_receiver_are_answered_off():
    p = proto()
    assert p.handle("split_enable:0,true;").to_me == ["split_enable:0,false;"]
    assert p.handle("rx_enable:1,true;").to_me == ["rx_enable:1,false;"]


@pytest.mark.parametrize("cmd", ["drive:50;", "drive:0,50;"])
def test_drive_is_not_acted_on(cmd):
    r = proto().handle(cmd)
    assert r.actions == [] and r.to_me == ["drive:0,100;"]


def test_unknown_commands_are_ignored_without_an_answer():
    r = proto().handle("spot:AB1CD,FT8,14074000,0,x;iq_start:0;rx_smeter:0,0;")
    assert r.actions == [] and r.to_all == [] and r.to_me == []


def test_several_commands_in_one_message_are_all_handled():
    r = proto().handle("vfo:0,0,14074000;modulation:0,usb;")
    assert r.actions == [SetFrequency(14074000), SetMode("usb")]


# Audio stream settings (per client)

def test_audio_start_and_stop_are_answered_and_recorded():
    p = proto()
    r = p.handle("audio_start:0;")
    assert r.to_me == ["audio_start:0;"] and p.audio.on
    r = p.handle("audio_stop:0;")
    assert r.to_me == ["audio_stop:0;"] and not p.audio.on


def test_audio_defaults_are_the_specs():
    a = proto().audio
    assert (a.rate, a.fmt, a.channels, a.samples) == (48000, frames.FLOAT32, 2, 2048)


def test_only_48_khz_is_offered():
    p = proto()
    assert p.handle("audio_samplerate:12000;").to_me == ["audio_samplerate:48000;"]
    assert p.audio.rate == 48000


def test_sample_type_is_set_and_answered_in_lower_case():
    p = proto()
    assert p.handle("AUDIO_STREAM_SAMPLE_TYPE:INT16;").to_me == ["audio_stream_sample_type:int16;"]
    assert p.audio.fmt == frames.INT16
    assert p.handle("audio_stream_sample_type:int8;").to_me == ["audio_stream_sample_type:int16;"]


@pytest.mark.parametrize("cmd,want", [("audio_stream_channels:1;", 1),
                                      ("audio_stream_channels:5;", 2),
                                      ("audio_stream_channels:0;", 1)])
def test_channels_are_limited_to_one_or_two(cmd, want):
    p = proto()
    assert p.handle(cmd).to_me == [f"audio_stream_channels:{want};"]
    assert p.audio.channels == want


@pytest.mark.parametrize("n,want", [(512, 512), (50, 100), (9000, 2048)])
def test_samples_per_frame_are_limited_to_100_to_2048(n, want):
    p = proto()
    assert p.handle(f"audio_stream_samples:{n};").to_me == [f"audio_stream_samples:{want};"]


@pytest.mark.parametrize("n,want", [(150, 150), (10, 50), (900, 500)])
def test_tx_buffering_is_limited_to_50_to_500_ms(n, want):
    p = proto()
    assert p.handle(f"tx_stream_audio_buffering:{n};").to_me == [
        f"tx_stream_audio_buffering:{want};"]


def test_a_command_with_a_bad_number_is_answered_with_the_current_value():
    assert proto().handle("audio_stream_samples:lots;").to_me == ["audio_stream_samples:2048;"]


# The server reports what the radio really did

def test_radio_state_change_is_told_to_everyone():
    p = proto()
    assert p.radio_frequency(3573000) == ["vfo:0,0,3573000;", "dds:0,3573000;"]
    assert p.radio_mode("usb") == ["modulation:0,usb;"]
    assert p.radio_trx(False) == []           # no change, nothing said
    p.handle("trx:0,true;")
    assert p.radio_trx(False) == ["trx:0,false;"]


# The receive filter (rx_filter_band). The radio is asked each time, so the
# protocol answers nothing itself: it names the action and words the answer.

def test_the_greeting_gives_the_receive_filter_when_it_is_known():
    g = proto(rx_filter=(220, 3200)).greeting()
    assert "rx_filter_band:0,220,3200;" in g[: g.index("ready;")]
    assert not any(line.startswith("rx_filter_band") for line in proto().greeting())


def test_a_read_of_the_receive_filter_asks_the_radio():
    r = proto(rx_filter=(220, 3200)).handle("rx_filter_band:0;")
    assert r.actions == [ReadFilter()] and not r.to_me and not r.to_all


def test_a_set_of_the_receive_filter_is_an_action_with_the_band_asked_for():
    r = proto().handle("RX_FILTER_BAND:0,800,2200;")
    assert r.actions == [SetFilter(800, 2200)] and not r.to_me and not r.to_all


@pytest.mark.parametrize("text", ["rx_filter_band:0,2200,800;", "rx_filter_band:0,a,b;",
                                  "rx_filter_band:0,800;", "rx_filter_band;"])
def test_a_set_that_is_not_a_band_is_answered_as_a_read(text):
    assert proto().handle(text).actions == [ReadFilter()]


def test_the_receive_filter_of_another_receiver_is_not_answered():
    r = proto(rx_filter=(220, 3200)).handle("rx_filter_band:1,800,2200;")
    assert not r.actions and not r.to_me and not r.to_all


def test_the_answer_to_a_read_or_a_set_is_the_band_in_use():
    p = proto()
    assert p.filter_is((270, 2250)) == ["rx_filter_band:0,270,2250;"]
    assert "rx_filter_band:0,270,2250;" in p.greeting()
    assert p.filter_is((270, 2250)) == ["rx_filter_band:0,270,2250;"]   # said again when asked again
    assert p.filter_is(None) == []                                        # a mode with no known band
    assert not any(line.startswith("rx_filter_band") for line in p.greeting())


def test_a_filter_the_radio_changed_is_told_once():
    p = proto(rx_filter=(220, 3200))
    assert p.radio_filter((220, 3200)) == []
    assert p.radio_filter((270, 2250)) == ["rx_filter_band:0,270,2250;"]
    assert p.radio_filter((270, 2250)) == []
    assert p.radio_filter(None) == []
