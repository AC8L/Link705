"""Hamlib Streaming (Experimental) on the pages: its row and switch on the
Main page, the Hamlib tab (what is served and where a client connects) and
what the other pages say of it."""
import html
import re

import pytest

from conftest import Client, FakeCard

from link705web.app import create_app
from link705web.card import Card, Result

NAME = "Hamlib Streaming (Experimental)"
MISSING = "This card has no Hamlib for streaming."
OFF = "Hamlib Streaming is off: switch it on on the Main page."
NOTE = ("Only one holds the radio: switching the bridge, TCI, Varanny or Hamlib Streaming on switches the "
        "others off. All off = standby. The choice is kept across reboots.")


def page(r):
    return r.get_data(as_text=True)


def words(r):
    """The page's text as read: entities turned back."""
    return html.unescape(page(r))


def text_of(fragment):
    """A piece of a page as it reads: tags left out, spaces made single."""
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", fragment))).strip()


def row(text):
    m = re.search(r'<tr class="mode" id="hamlib">.*?</tr>', text, re.S)
    assert m
    return m.group(0)


def state_line(text):
    return text_of(re.search(r'<div class="state [a-z]+">.*?</div>', row(text), re.S).group(0))


def tab_labels(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="[^"]*"[^>]*>([^<]*)</a>', nav)


def server_box(text):
    return [(text_of(k), text_of(v)) for k, v in
            re.findall(r'<div class="kv"><span>(.*?)</span><span>(.*?)</span></div>', text, re.S)]


def hamlib_on(card, mode="active", serving=True, **more):
    """The mode on, serving the TX-500MP on Radio A (serving=False: no radio saved)."""
    card.state_value["modes"]["hamlib"] = mode
    h = card.state_value["hamlib"]
    h.update(dict({"version": "5.0"}, **more))
    if serving:
        h["radio"] = {"name": "Lab599 TX-500MP", "cat_device": "/dev/ttySC0", "cat_baud": 9600,
                      "chosen": True, "place": "radio A"}


# The Main page's row

@pytest.mark.parametrize("emulator_ready", [False, True])
def test_the_row_sits_before_tailscale(make_client, emulator_ready):
    text = page(make_client(emulator_ready=emulator_ready).get("/"))
    ids = re.findall(r'<tr class="mode" id="([^"]*)"', text)
    want = ["tci", "varanny", "emulator", "hamlib", "tailscale"]
    assert [i for i in ids if i in want] == [i for i in want if i != "emulator" or emulator_ready]
    assert '<div class="name">%s</div>' % NAME in row(text)


def test_the_row_off(client):
    text = page(client.get("/"))
    assert state_line(text) == "Hamlib Streaming is Off"
    h = row(text)
    assert 'class="state off"' in h and 'class="status off"' in h and "disabled" not in h
    assert '<input type="hidden" name="mode" value="hamlib">' in h
    assert "Hamlib" not in tab_labels(text)


@pytest.mark.parametrize("change", [
    lambda c: None, hamlib_on, lambda c: hamlib_on(c, serving=False), lambda c: hamlib_on(c, "failed"),
    lambda c: c.state_value["hamlib"].update(installed=False)])
def test_the_rows_hint_in_every_state(client, card, change):
    change(card)
    assert row(words(client.get("/"))).count(
        "<div class=\"hint\">rigctld of Hamlib 5.0, with the radio's audio</div>") == 1


def test_the_row_running_names_the_radio(client, card):
    hamlib_on(card)
    text = page(client.get("/"))
    assert state_line(text) == "Hamlib Streaming is On · Lab599 TX-500MP · Digirig Zero · Radio A"
    h = row(text)
    assert 'class="state on"' in h and 'class="status running"' in h
    assert '<input type="hidden" name="mode" value="standby">' in h


def test_the_row_with_no_radio(client, card):
    hamlib_on(card, serving=False)
    text = page(client.get("/"))
    assert state_line(text) == "Hamlib Streaming is On · no radio set · see the Radio tab"
    assert '<a href="/radio">Radio tab</a>' in row(text)


def test_the_row_failed_shows_its_reason_once(client, card):
    hamlib_on(card, "failed")
    card.state_value["modes"]["hamlib_error"] = "hamlib-run: rigctld ended (exit 1) <b>"
    h = row(page(client.get("/")))
    assert '<div class="state failed">Hamlib Streaming has failed</div>' in h and 'class="status failed"' in h
    assert '<div class="reason">hamlib-run: rigctld ended (exit 1) &lt;b&gt;</div>' in h
    assert ">Try again<" in h and ">Switch off<" in h
    assert ("state", True) in card.calls


def test_a_card_without_the_program_has_the_switch_disabled(client, card):
    card.state_value["hamlib"]["installed"] = False
    text = page(client.get("/"))
    assert state_line(text) == MISSING
    assert 'class="switch dis" disabled' in re.sub(r"\s+", " ", row(text))
    r = client.post("/mode", data={"mode": "hamlib"})
    assert r.status_code == 400 and '<p class="notice error">%s</p>' % MISSING in page(r)
    assert card.named("set_mode") == []


def test_a_state_without_the_part_is_a_card_without_the_program(client, card):
    del card.state_value["hamlib"], card.state_value["modes"]["hamlib"], card.state_value["modes"]["hamlib_error"]
    r = client.get("/")
    assert r.status_code == 200 and state_line(page(r)) == MISSING


def test_the_note_and_the_head_line(client, card):
    hamlib_on(card)
    r = client.get("/")
    assert NOTE in words(r)
    assert " · Hamlib Streaming is On · " in re.search(r'<p class="sub">(.*?)</p>', words(r), re.S).group(1)


# The switch

def test_switching_on_runs_set_mode_and_names_the_radio(client, card):
    hamlib_on(card)
    r = client.post("/mode", data={"mode": "hamlib"})
    assert r.status_code == 200 and card.named("set_mode") == [("set_mode", "hamlib")]
    assert '<p class="notice ok">Hamlib Streaming is On. Lab599 TX-500MP · Digirig Zero · Radio A.</p>' in page(r)


def test_switching_on_with_no_radio(client, card):
    hamlib_on(card, serving=False)
    r = client.post("/mode", data={"mode": "hamlib"})
    assert '<p class="notice wait">Hamlib Streaming is On. No radio set: see the Radio tab.</p>' in page(r)


def test_a_failed_set_mode_is_said(client, card):
    said = "set-mode: Hamlib Streaming cannot be started; nothing was changed"
    card.results["set_mode"] = Result(False, "", said)
    assert said in words(client.post("/mode", data={"mode": "hamlib"}))


def test_set_mode_may_take_as_long_as_detection(monkeypatch):
    seen = []
    monkeypatch.setattr(Card, "_run", lambda self, name, *a, **kw: seen.append((name, a, kw.get("timeout"))))
    Card().set_mode("hamlib")
    assert seen == [("set-mode", ("hamlib",), Card.DETECT_TIMEOUT)]


# The tab

@pytest.mark.parametrize("word", ["active", "failed"])
def test_the_tab_is_shown_while_the_mode_is_on_or_failed(client, card, word):
    hamlib_on(card, word)
    assert tab_labels(page(client.get("/"))) == ["Main", "Wi-Fi", "Sound", "Radio", "Hamlib", "Update"]
    assert 'aria-current="page">Hamlib<' in page(client.get("/hamlib"))


def test_the_tab_while_off(client):
    r = client.get("/hamlib")
    assert r.status_code == 200 and OFF in words(r)
    assert "Hamlib" not in tab_labels(page(r)) and "<form" not in page(r)


def test_the_tab_says_what_is_served_and_the_limits(client, card):
    hamlib_on(card, port=4600, max_tx=90)
    text = words(client.get("/hamlib"))
    assert re.findall(r"<h2>(.*?)</h2>", text) == ["Server", "Limits"]
    assert server_box(text) == [
        ("Address", "tx-500mp.local"), ("Port", "4600"), ("Hamlib", "5.0"),
        ("Radio", "Lab599 TX-500MP · Digirig Zero · Radio A"), ("Transmit limit", "90 seconds")]
    limits = text[text.index("<h2>Limits</h2>"):]
    assert re.findall(r"<p[^>]*>(.*?)</p>", limits, re.S) == [
        "Audio at 48000 Hz only.", "CW and CW-R are refused.",
        "A CW mode chosen on the radio itself is not stopped.",
        "A client has to be built from the same Hamlib as the card's."]


def test_the_tab_gives_only_the_tailscale_address_while_it_is_set(client, card):
    hamlib_on(card, tailscale="100.64.0.5")
    text = words(client.get("/hamlib"))
    assert dict(server_box(text))["Address"] == "100.64.0.5"
    assert "tx-500mp.local" not in text


@pytest.mark.parametrize("bind, tailscale, want", [
    ("192.168.1.5", "", "192.168.1.5"), ("192.168.1.5", "100.64.0.5", "100.64.0.5"),
    ("0.0.0.0", "", "tx-500mp.local"), ("", "", "tx-500mp.local")])
def test_the_tab_gives_the_address_set_by_hand(client, card, bind, tailscale, want):
    hamlib_on(card, bind=bind, tailscale=tailscale)
    assert dict(server_box(words(client.get("/hamlib"))))["Address"] == want


def test_the_tab_with_no_radio_no_version_and_no_address(client, card, monkeypatch):
    import link705web.app as app_module
    monkeypatch.setattr(app_module, "card_host", lambda state: "")
    hamlib_on(card, serving=False, version="")
    assert server_box(page(client.get("/hamlib"))) == [
        ("Port", "4532"), ("Radio", "no radio"), ("Transmit limit", "180 seconds")]


def test_what_the_card_reports_is_never_markup(client, card):
    hamlib_on(card, version="<b>5", tailscale="<i>1")
    card.state_value["hamlib"]["radio"]["name"] = "<script>x</script>"
    for path in ("/", "/hamlib"):
        text = page(client.get(path))
        assert "<script" not in text and "<b>5" not in text and "<i>1" not in text


# The install packages

@pytest.mark.parametrize("edition", ["linux", "mac"])
def test_the_packages_have_neither_row_nor_tab_nor_mode(edition):
    card = FakeCard()
    hamlib_on(card)
    client = Client(create_app(card, edition=edition))
    here = {"Host": "tx-500mp.local", "Origin": "http://tx-500mp.local"}
    r = client.get("/", headers=here)
    assert r.status_code == 200 and "Hamlib" not in page(r)
    assert client.get("/hamlib", headers=here).status_code == 404
    card.state_value["modes"]["hamlib"] = "inactive"
    off = words(client.get("/radio", headers=here))
    assert "The Radio tab is for the TCI Server and Varanny: switch one of them on on the Main page." in off
    r = client.post("/mode", data={"mode": "hamlib"}, headers=here)
    assert r.status_code == 400 and "Unknown mode. Choose tci, varanny or standby." in words(r)
    assert card.named("set_mode") == []
