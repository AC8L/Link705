"""link705tci.rigctld's log of the frequency: what a client asked, and what the radio then says.

A frequency a client sets is answered as soon as the radio (or Hamlib) takes
it. When someone sees the radio stay where it was, the card's log has to tell
whether the client asked at all and whether the radio followed.
"""
import asyncio
import logging
from types import SimpleNamespace

import pytest

from link705tci import rigctld
from link705tci.catbase import CatError


class Radio:
    """Takes a frequency, or keeps the one it has (stuck), or answers nothing (set_fails, read_fails)."""

    def __init__(self, stuck=False, set_fails=False, read_fails=False):
        self.freq = 14074000
        self.stuck, self.set_fails, self.read_fails = stuck, set_fails, read_fails
        self.reads = 0

    def set_frequency(self, hz):
        if self.set_fails:
            raise CatError("no answer to FA;")
        if not self.stuck:
            self.freq = hz

    def status(self):
        self.reads += 1
        if self.read_fails:
            raise CatError("no answer to IF;")
        return SimpleNamespace(freq=self.freq)

    def key(self):
        pass

    unkey = key


@pytest.fixture
def talk(monkeypatch, caplog):
    """Runs command lines on a server; returns the answers and what was logged."""
    monkeypatch.setattr(rigctld, "READ_BACK_SECONDS", 0.05)
    caplog.set_level(logging.INFO)

    def run(cat, *lines, wait=0.2):
        async def go():
            srv = rigctld.RigServer(cat, bind="127.0.0.1", port=0, max_tx=60)
            out = [await srv.command(x, "me", "192.168.8.126 port 5") for x in lines]
            await asyncio.sleep(wait)
            await srv.close()
            return out
        return asyncio.run(go()), [(r.levelname, r.getMessage()) for r in caplog.records
                                   if "Hz" in r.getMessage()]
    return run


ASKED = ("INFO", "192.168.8.126 port 5: frequency 3592000 Hz set")


def test_a_radio_that_follows(talk):
    assert talk(Radio(), "\\set_freq 3592000") == (["RPRT 0\n"], [ASKED, ("INFO", "the radio is on 3592000 Hz")])


def test_a_radio_that_stays_where_it_was(talk):
    out, said = talk(Radio(stuck=True), "F 3592000")
    assert out == ["RPRT 0\n"]
    assert said == [ASKED, ("WARNING", "the radio is on 14074000 Hz, not on the 3592000 Hz set")]


def test_a_frequency_the_radio_does_not_take(talk):
    cat = Radio(set_fails=True)
    out, said = talk(cat, "F 3592000")
    assert out == ["RPRT -6\n"] and cat.reads == 0
    assert said == [("WARNING", "192.168.8.126 port 5: frequency 3592000 Hz not set: no answer to FA;")]


def test_a_radio_that_does_not_say_where_it_is(talk):
    out, said = talk(Radio(read_fails=True), "F 3592000")
    assert out == ["RPRT 0\n"]
    assert said == [ASKED, ("WARNING", "3592000 Hz was set, and the radio does not say where it is: no answer to IF;")]


def test_only_the_last_of_two_is_read_back(talk):
    cat = Radio()
    _, said = talk(cat, "F 7100000", "F 3592000")
    assert cat.reads == 1 and said[-1] == ("INFO", "the radio is on 3592000 Hz")


def test_a_keyed_radio_is_not_asked(talk):
    cat = Radio()
    _, said = talk(cat, "F 3592000", "T 1")
    assert cat.reads == 0 and said == [ASKED]


def test_a_stop_before_the_read_back(talk):
    cat = Radio()
    _, said = talk(cat, "F 3592000", wait=0)
    assert cat.reads == 0 and said == [ASKED]
