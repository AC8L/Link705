"""The pages' editions: the card's pages stay as they are, and the install
packages (linux, mac) get fewer tabs, rows and addresses, their own texts and
a guard that compares ports too."""
import html
import re

import pytest

import card_pages
from conftest import Client, FakeCard, default_state

from link705web.app import create_app
from link705web.card import CardError, Result
from link705web.editions import EDITIONS

PACKAGES = ["linux", "mac"]
both = pytest.mark.parametrize("edition", PACKAGES)
HERE = {"Host": "localhost:8705", "Origin": "http://localhost:8705"}
TEXT_KEYS = {"state_unread", "other_site", "names", "too_large", "main_note", "sound_default",
             "sound_defaults", "sound_none", "radio_off"}
# The methods of the card that only read.
READS = {"state", "sound_list"}


class PackageClient(Client):
    DEFAULT = HERE


def package_card(*modes, **words):
    """A stand-in with everything of the card on that a package does not
    have, so that a page that shows any of it is found out. modes: what is
    on; words: a mode's word, tci="failed"."""
    card = FakeCard(state_value=default_state())
    state = card.state_value
    card_pages.extras_on(state, card)
    card_pages.ssh_offered(state, card)
    card_pages.tci_on(state, card)
    card_pages.varanny_on(state, card)
    card_pages.hamlib_on(state, card)
    state["tcibridge"].update(installed=True, chosen=True)
    state["qft8"].update(installed=False, present=False)
    state["hosts"] = ["localhost", "127.0.0.1"]
    state["network"].update(on="none", mdns="shack.local")
    state["modes"].update(tci="inactive", varanny="inactive", hamlib="inactive")
    state["modes"].update({m: "active" for m in modes}, **words)
    return card


def client_for(edition, card, **kw):
    return PackageClient(create_app(card, edition=edition, **kw))


def text_of(response):
    return html.unescape(response.get_data(as_text=True))


def tabs(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r">([^<]+)</a>", nav)


def head(text):
    return re.search(r'</h1><p class="sub">(.*?)</p>', text).group(1)


def changes(card):
    return [c for c in card.calls if c[0] not in READS]


# The card

@pytest.mark.parametrize("kw", [{}, {"edition": "card"}], ids=["no edition", "edition card"])
def test_the_cards_pages_are_byte_for_byte_the_same(kw):
    def table(lines):
        return {what: print_ for print_, what in (line.split("  ", 1) for line in lines)}
    was = table(card_pages.RECORD.read_text().splitlines())
    now = table(card_pages.lines(**kw))
    differ = sorted(what for what in was.keys() | now.keys() if was.get(what) != now.get(what))
    assert not differ, (
        "these pages of the card are not what they were:\n  %s\nIf that is meant, look at them and renew "
        "the record:\n  .venv/bin/python web/tests/card_pages.py > web/tests/card-pages.sha256"
        % "\n  ".join(differ))


def test_the_card_still_ignores_ports():
    card = FakeCard()
    client = Client(create_app(card))
    h = {"Host": "tx-500mp.local:80", "Origin": "http://tx-500mp.local:3000"}
    assert client.post("/mode", data={"mode": "tci"}, headers=h).status_code == 200
    assert card.named("set_mode") == [("set_mode", "tci")]


def test_the_card_has_no_station_address():
    assert Client(create_app(FakeCard())).get("/station").status_code == 404


# The table

def test_the_table_names_only_real_routes():
    real = {r.rule for r in create_app(FakeCard()).url_map.iter_rules()}
    assert EDITIONS["card"].routes is None
    for name in PACKAGES:
        assert EDITIONS[name].routes and EDITIONS[name].routes <= real, name


def test_no_edition_installs_or_removes_tcibridge():
    gone = {"/tci/tcibridge/install", "/tci/tcibridge/remove"}
    for name in EDITIONS:
        rules = {r.rule for r in create_app(FakeCard(), edition=name).url_map.iter_rules()}
        assert not rules & gone and not (EDITIONS[name].routes or set()) & gone, name


def test_every_edition_has_every_text():
    assert set(EDITIONS) == {"card", "linux", "mac"}
    for name, edition in EDITIONS.items():
        assert set(edition.texts) == TEXT_KEYS and all(edition.texts.values()), name


def test_an_unknown_edition_is_refused():
    for name in ("windows", "", None):
        with pytest.raises(ValueError):
            create_app(FakeCard(), edition=name)


# The addresses

@both
def test_every_other_route_is_404(edition):
    card = package_card("tci", "varanny")
    app = create_app(card, edition=edition)
    client = PackageClient(app)
    own = EDITIONS[edition].routes | {"/static/<path:filename>", "/shown/<token>"}
    assert {r.rule for r in app.url_map.iter_rules()} == own
    others = {r.rule for r in create_app(FakeCard()).url_map.iter_rules()} - own
    assert {"/power", "/factory-reset", "/wifi", "/ssh", "/tci/server", "/sound/tx-level"} <= others
    for path in sorted(others):
        for method in ("GET", "POST"):
            assert client.open(method, path).status_code == 404, (method, path)
    assert changes(card) == []


@both
def test_an_address_added_to_the_program_is_there_and_guarded(edition):
    app = create_app(package_card(), edition=edition)
    app.get("/station")(lambda: {"name": "link705"})
    client = PackageClient(app)
    assert client.get("/station").get_json() == {"name": "link705"}
    assert client.get("/station", headers={"Host": "evil.example"}).status_code == 403


@both
@pytest.mark.parametrize("card", [
    package_card(), package_card("tci"), package_card("varanny"),
    package_card(tci="failed"), package_card(varanny="failed")],
    ids=["standby", "tci", "varanny", "tci failed", "varanny failed"])
def test_no_link_leads_to_a_404(edition, card):
    client = client_for(edition, card)
    for path in sorted(EDITIONS[edition].routes):
        page = client.get(path)
        if page.status_code == 303:
            continue  # takes only a form
        assert page.status_code == 200, path
        text = text_of(page)
        for link in set(re.findall(r'(?:href|src)="(/[^"]*)"', text)):
            assert client.get(link).status_code == 200, (path, link)
        for action in set(re.findall(r'action="([^"]*)"', text)):
            assert client.post(action).status_code != 404, (path, action)


# The pages

@both
def test_main_has_only_the_two_rows(edition):
    for card in (package_card(), package_card("tci"), package_card("varanny")):
        text = text_of(client_for(edition, card).get("/"))
        assert re.findall(r'<tr class="mode" id="([^"]*)"', text) == ["tci", "varanny"]
        for gone in ("qFT8", "Wi-Fi", "SD card", "Reboot", "Shut down", "Factory reset", "Tailscale", "GPS",
                     "Time server", "Updates", "TCIBridge", "SSH", "Bridge", "bridge", "network", "Hamlib"):
            assert gone not in text, gone


@both
def test_the_emulator_is_in_no_package(edition):
    text = text_of(client_for(edition, package_card(), emulator_ready=True).get("/"))
    assert "Emulator" not in text and "Initialize" not in text
    assert EDITIONS[edition].texts["main_note"] in text


@both
def test_tabs(edition):
    sound = ["Sound"] if edition == "linux" else []
    for card, more in ((package_card(), []), (package_card("tci"), ["Radio", "TCI"]),
                       (package_card("varanny"), ["Radio", "Varanny"]),
                       (package_card(tci="failed"), ["Radio", "TCI"]),
                       (package_card(varanny="failed"), ["Radio", "Varanny"])):
        text = text_of(client_for(edition, card).get("/"))
        assert tabs(text) == ["Main"] + sound + more
        assert 'href="/update"' not in text


@both
def test_page_texts(edition):
    client = client_for(edition, package_card())
    unread = client_for(edition, FakeCard(state_value=CardError("not read")))
    r = unread.get("/")
    assert r.status_code == 503
    assert "<p>Link705's state could not be read. Look again in a minute.</p>" in text_of(r)
    r = client.post("/mode", data={"mode": "tci"}, headers={"Origin": "http://evil.example"})
    assert r.status_code == 403
    assert "<p>This change did not come from Link705's own pages.</p>" in text_of(r)
    r = client.get("/", headers={"Host": "evil.example"})
    assert r.status_code == 403
    assert "<p>Open these pages under one of these names:</p>" in text_of(r)
    assert "<ul><li>localhost:8705</li><li>127.0.0.1:8705</li></ul>" in text_of(r)
    r = client.post("/mode", data={"mode": card_pages.TOO_LARGE}, content_type="multipart/form-data")
    assert r.status_code == 413
    assert "<p>This request is too large.</p>" in text_of(r)
    assert ('<p class="note">Only one holds the radio: switching TCI or Varanny on switches the other off. '
            'All off = standby. The choice is kept.</p>') in text_of(client.get("/"))
    if edition == "linux":
        text = text_of(client.get("/sound"))
        assert ("Too much playback distorts the signal on the air. Link705's default of 100 % may be too much "
                "for a radio other than the TX-500MP: lower it with the radio on a dummy load. "
                "Saved levels are kept across reboots.</p>") in text
        assert ("A USB device whose levels were never saved is set to Link705's defaults each time it is "
                "found: transmit (playback) 100 %, receive (capture) 100 %, Auto Gain Control off. Save makes "
                "the levels shown the ones kept from then on.</p>") in text
        none = package_card()
        none.results["sound_list"] = Result(True, "[]", "")
        assert ("<p>No radio is saved, or its sound device is not plugged in.</p>"
                in text_of(client_for(edition, none).get("/sound")))


@both
def test_an_ipv6_address_is_named_with_its_port(edition):
    card = package_card()
    card.state_value["hosts"].append("fe80::1")
    client = client_for(edition, card)
    assert "<li>[fe80::1]:8705</li>" in text_of(client.get("/", headers={"Host": "evil.example"}))
    h = {"Host": "[fe80::1]:8705", "Origin": "http://[fe80::1]:8705"}
    assert client.post("/mode", data={"mode": "tci"}, headers=h).status_code == 200
    assert client.post("/mode", data={"mode": "tci"},
                       headers=dict(h, Origin="http://[fe80::1]:3000")).status_code == 403


@both
def test_other_modes_are_refused(edition):
    card = package_card()
    client = client_for(edition, card, emulator_ready=True)
    for mode in ("bridge", "emulator", "hamlib", "", "x"):
        r = client.post("/mode", data={"mode": mode})
        assert r.status_code == 400
        assert "Unknown mode. Choose tci, varanny or standby." in text_of(r)
    assert changes(card) == []
    for mode in ("tci", "varanny", "standby"):
        assert client.post("/mode", data={"mode": mode}).status_code == 200
    assert card.named("set_mode") == [("set_mode", m) for m in ("tci", "varanny", "standby")]


def test_the_card_names_its_six_modes():
    r = Client(create_app(FakeCard())).post("/mode", data={"mode": "x"})
    assert "Unknown mode. Choose bridge, emulator, tci, varanny, hamlib or standby." in text_of(r)


def test_sound_has_no_qft8_part():
    client = client_for("linux", package_card())
    text = text_of(client.get("/sound"))
    assert "qFT8" not in text and "Digirig" not in text and "bridge" not in text
    assert 'action="/sound/save"' in text and 'action="/sound/tx-level"' not in text


@both
def test_the_tci_tab_has_no_choice_of_server(edition):
    client = client_for(edition, package_card("tci"))
    text = text_of(client.get("/tci"))
    assert "Choose TCI server" not in text and "TCIBridge" not in text and "<form" not in text
    assert '<div class="box first">\n  <h2>TCI Server</h2>' in text
    assert "Icom IC-7300 · USB" in text and "TCI server shack.local:40001" in text
    said = text_of(client.post("/mode", data={"mode": "tci"}))
    assert "TCI is On. Icom IC-7300 · USB." in said


@both
def test_head_line(edition):
    for card, line in ((package_card("tci"), "TCI is On"), (package_card("varanny"), "Varanny is On"),
                       (package_card(varanny="failed"), "Varanny has failed"),
                       (package_card(tci="failed"), "TCI has failed"),
                       (package_card(bridge="active"), "TCI is Off"), (package_card(), "TCI is Off")):
        client = client_for(edition, card)
        for path in ("/", "/tci", "/nowhere"):
            assert head(text_of(client.get(path))) == line, path


# The guard

@both
@pytest.mark.parametrize("headers", [
    {"Origin": "http://localhost:3000"},
    {"Origin": "http://localhost"},
    {"Origin": "http://127.0.0.1:8705"},
    {"Origin": "http://evil.example:8705"},
    {"Origin": "http://localhost:8705.evil.example"},
    {"Origin": "http://localhost:8705@evil.example"},
    {"Origin": "http://localhost:x"},
    {"Origin": "http://localhost:99999"},
    {"Origin": "http://[localhost:8705"},
    {"Origin": "localhost:8705"},
    {"Origin": "file://localhost:8705"},
    {"Origin": "null"},
    {"Origin": None},
    {"Origin": None, "Referer": "http://localhost:3000/"},
    {"Origin": None, "Referer": "http://evil.example/localhost:8705"},
    # A foreign Origin is not saved by a good Referer.
    {"Origin": "http://localhost:3000", "Referer": "http://localhost:8705/"},
    {"Host": "localhost"},
    {"Host": "localhost:80", "Origin": "http://localhost:0"},
    {"Host": "localhost:"},
    {"Host": "localhost:x"},
    {"Host": "localhost:3000"},
    {"Host": "evil.example:8705", "Origin": "http://evil.example:8705"},
], ids=str)
def test_origin_of_another_port_is_refused(edition, headers):
    card = package_card()
    client = client_for(edition, card)
    r = client.post("/mode", data={"mode": "tci"}, headers=headers)
    assert r.status_code == 403
    assert changes(card) == []


@both
@pytest.mark.parametrize("headers", [
    {},
    {"Host": "localhost:9000", "Origin": "http://localhost:9000"},
    {"Host": "127.0.0.1:8705", "Origin": "http://127.0.0.1:8705"},
    {"Host": "LocalHost:8705", "Origin": "http://LOCALHOST:8705"},
    {"Host": "localhost", "Origin": "http://localhost"},
    {"Host": "localhost:80", "Origin": "http://localhost"},
    {"Origin": None, "Referer": "http://localhost:8705/tci"},
], ids=str)
def test_a_tunnel_on_another_port_is_accepted(edition, headers):
    card = package_card()
    client = client_for(edition, card)
    r = client.post("/mode", data={"mode": "tci"}, headers=headers)
    assert r.status_code == 200
    assert card.named("set_mode") == [("set_mode", "tci")]


@both
def test_unreadable_state_lets_no_post_through(edition):
    card = FakeCard(state_value=CardError("not read"))
    assert client_for(edition, card).post("/mode", data={"mode": "tci"}).status_code == 503
    assert changes(card) == []
