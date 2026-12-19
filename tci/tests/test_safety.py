"""The transmit watchdog: the radio is never left keyed.

The server calls keyed() and unkeyed() as it keys the radio, audio() for every
frame of TX audio from the client, and check() several times a second; check()
says why the radio must be unkeyed now, or None. Times are seconds, passed in.
"""
from link705tci.safety import Watchdog


def dog(**kw):
    return Watchdog(silence=kw.get("silence", 1.0), limit=kw.get("limit", 180.0))


def test_nothing_to_do_while_not_keyed():
    w = dog()
    assert w.check(1000.0) is None


def test_audio_arriving_keeps_the_radio_keyed():
    w = dog()
    w.keyed(10.0)
    for t in (10.2, 10.9, 11.6, 12.3):
        w.audio(t)
        assert w.check(t + 0.5) is None


def test_no_audio_for_a_second_unkeys():
    w = dog()
    w.keyed(10.0)
    w.audio(10.5)
    assert w.check(11.4) is None
    assert "audio" in w.check(11.6)


def test_no_audio_at_all_after_keying_unkeys_a_second_later():
    w = dog()
    w.keyed(10.0)
    assert w.check(10.9) is None
    assert "audio" in w.check(11.1)


def test_the_key_down_limit_unkeys_even_with_audio():
    w = dog(limit=180.0)
    w.keyed(0.0)
    t = 0.0
    while t < 179.9:
        t += 0.5
        w.audio(t)
        if t < 180.0:
            assert w.check(t) is None
    w.audio(180.0)
    assert "180" in w.check(180.0)


def test_after_unkeyed_nothing_more_is_said():
    w = dog()
    w.keyed(10.0)
    w.unkeyed()
    assert w.check(50.0) is None


def test_keying_again_starts_both_clocks_again():
    w = dog(limit=5.0)
    w.keyed(0.0)
    w.audio(4.0)
    w.unkeyed()
    w.keyed(100.0)
    assert w.check(100.5) is None          # the silence clock starts at the new key
    for t in (100.5, 101.0, 101.5, 102.0, 102.5, 103.0, 103.5, 104.0, 104.5):
        w.audio(t)
    assert w.check(104.9) is None          # under the 5 s limit, counted from 100.0
    assert "5" in w.check(105.0)


def test_audio_while_not_keyed_is_ignored():
    w = dog()
    w.audio(5.0)
    w.keyed(10.0)
    assert "audio" in w.check(11.1)
