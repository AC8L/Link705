"""The Tailscale tab (GET /tailscale and its buttons), the Main page's switch
(POST /tailscale/switch) and Card.tailscale. The tab is there only while the
switch is on; every other address answers as an unknown page does while it is
off. There is no button that signs the card out, joins it to another network
or starts a second join: these pages ask nobody who they are."""
import html
import re

import pytest

from link705web.card import TIMED_OUT, Card, Result

REFRESH = 'http-equiv="refresh" content="3; url=/tailscale"'
SIGN_IN = "https://login.tailscale.com/a/1a2b3c4d5e"
SSH_WARNING = ("Once the card has joined, SSH answers on its Tailscale address only, and only a "
               "factory reset undoes the join.")
JOIN_REASON = "SSH's lock could not be written"
KEY_STEP = ("After the sign-in one step is left: switch key expiry off for this card in Tailscale's "
            "console. This page shows whether it is done.")
KEY_NOTICE = ("Switch key expiry off for this card: in Tailscale's console open Machines, then this "
              "card's menu, then \"Disable key expiry\". While it is on, the card drops out of your "
              "Tailscale network on 2027-06-11; SSH then answers nowhere, and only a factory reset "
              "brings the card back. Reload this page afterwards: it shows \"off\" when it is done.")
KEY_FOOT = ("Key expiry: switch it off for this card in Tailscale's console, or the card drops out "
            "of the network after 180 days.")
ROUTES = ("/tailscale/check", "/tailscale/install", "/tailscale/connect")


def page(r):
    return r.get_data(as_text=True)


def text_of(r):
    return html.unescape(page(r))


def ts(card, **kw):
    """Tailscale switched on, installed and up to date, on a Wi-Fi network; kw changes it."""
    card.state_value["network"]["on"] = "client"
    card.state_value["tailscale"].update(
        switch=True, installed=True, version="1.106.5", tested="1.106.5", latest="1.106.5",
        latest_age=120, state="starting", qft8_binds=True)
    card.state_value["tailscale"].update(**kw)


def joined(card, **kw):
    fields = dict(joined=True, state="connected", network="example.ts.net", name="link705",
                  dns_name="link705.example.ts.net", address="100.101.102.103", in_force=True, bridge_bind="100.101.102.103",
                  ssh_only="100.101.102.103")
    ts(card, **{**fields, **kw})


def forms(text):
    """(action, button text, disabled) for each form with a button."""
    out = []
    for action, body in re.findall(r'<form method="post" action="([^"]*)"[^>]*>(.*?)</form>', text, re.S):
        for attrs, label in re.findall(r'<button([^>]*)>(.*?)</button>', body, re.S):
            out.append((action, label.strip(), "disabled" in attrs))
    return out


def tab_forms(text):
    return [f for f in forms(text) if f[0].startswith("/tailscale/")]


def kv(text, name):
    m = re.search(r'<div class="kv"><span>%s</span>(.*?)</div>' % re.escape(name), text, re.S)
    assert m, name
    return " ".join(re.sub(r"<[^>]+>", " ", m.group(1)).split())


# --- Off: no tab, no page ---

def test_no_tab_and_404_while_off(client, card):
    for path in ("/", "/wifi", "/sound", "/qft8", "/tailscale"):
        r = client.get(path)
        assert 'href="/tailscale"' not in page(r) or path == "/", path
    # The Main page's own row points at the tab only when it is on.
    assert 'href="/tailscale"' not in page(client.get("/"))
    unknown = client.get("/nothing-here")
    r = client.get("/tailscale")
    assert (r.status_code, page(r)) == (unknown.status_code, page(unknown).replace("nothing-here", ""))
    assert r.status_code == 404
    for path in ROUTES:
        r = client.post(path, data={"confirm": "yes"})
        assert r.status_code == 404, path
    assert card.named("tailscale") == []


def test_the_404_is_the_unknown_pages_own(client, card):
    a, b = client.get("/tailscale"), client.get("/no-such-page")
    assert (a.status_code, page(a)) == (b.status_code, page(b))


# --- The switch ---

def test_switch_on_calls_the_helper(client, card):
    r = client.post("/tailscale/switch", data={"to": "on"})
    assert r.status_code == 200
    assert card.named("tailscale") == [("tailscale", "on")]
    assert '<tr class="mode" id="tailscale">' in page(r)          # the Main page back


def test_switch_off_calls_the_helper(client, card):
    ts(card)
    r = client.post("/tailscale/switch", data={"to": "off"})
    assert r.status_code == 200
    assert card.named("tailscale") == [("tailscale", "off")]


# Since Task 22 its last sentence: SSH is stopped while Tailscale is off.
SWITCH_OFF_TEXT = ("Switching Tailscale off ends every connection through Tailscale, this one included if you "
                   "came that way. It can be switched on again only from the card's own Wi-Fi. SSH is stopped "
                   "until Tailscale is switched on again.")


def test_switching_off_a_joined_card_asks_first(client, card):
    joined(card)
    r = client.post("/tailscale/switch", data={"to": "off"})
    assert r.status_code == 200
    assert card.named("tailscale") == []
    text = text_of(r)
    assert SWITCH_OFF_TEXT in text
    assert "SSH stays off the Wi-Fi." not in text
    body = page(r)
    # The confirmation's text ends with the sentence on SSH.
    said = re.search(r'<h2>Switch Tailscale off\?</h2>\s*<p>(.*?)</p>', body, re.S).group(1)
    assert said.endswith("SSH is stopped until Tailscale is switched on again.")
    form = re.search(r'<form method="post" class="row">(.*?)</form>', body, re.S).group(1)
    assert '<input type="hidden" name="to" value="off">' in form
    assert '<input type="hidden" name="confirm" value="yes">' in form
    assert '<button class="btn">Switch Tailscale off</button>' in form
    assert '<a class="btn plain" href="/">Cancel</a>' in form
    r = client.post("/tailscale/switch", data={"to": "off", "confirm": "yes"})
    assert r.status_code == 200
    assert card.named("tailscale") == [("tailscale", "off")]
    assert '<tr class="mode" id="tailscale">' in page(r)          # the Main page back


def test_switching_off_a_card_that_has_not_joined_does_not_ask(client, card):
    ts(card, state="needs-login")
    r = client.post("/tailscale/switch", data={"to": "off"})
    assert card.named("tailscale") == [("tailscale", "off")]
    assert SWITCH_OFF_TEXT not in text_of(r)


def test_switching_on_never_asks(client, card):
    joined(card, switch=False, state="off")
    r = client.post("/tailscale/switch", data={"to": "on"})
    assert card.named("tailscale") == [("tailscale", "on")]
    assert '<tr class="mode" id="tailscale">' in page(r)          # the Main page, not a question
    assert SWITCH_OFF_TEXT not in text_of(r)


@pytest.mark.parametrize("to", ["reset", "", "ON", "connect", "on off", "start-install"])
def test_switch_rejects_other_words(client, card, to):
    r = client.post("/tailscale/switch", data={"to": to})
    assert r.status_code == 400
    assert card.named("tailscale") == []
    assert client.post("/tailscale/switch", data={}).status_code == 400
    assert card.named("tailscale") == []


def test_the_state_is_read_again_after_the_switch(client, card):
    client.post("/tailscale/switch", data={"to": "on"})
    assert [c for c in card.calls if c[0] == "state"][-1] == ("state", True)


def test_a_refused_switch_shows_the_helpers_words(client, card):
    card.results["tailscale"] = Result(False, "", "tailscale: another install or removal is in progress\n")
    r = client.post("/tailscale/switch", data={"to": "off"})
    assert "tailscale: another install or removal is in progress" in text_of(r)


def test_a_switch_that_timed_out_says_so(client, card):
    card.results["tailscale"] = TIMED_OUT
    assert "still working on it" in text_of(client.post("/tailscale/switch", data={"to": "on"}))


# --- Card.tailscale ---

def test_the_card_runs_only_the_five_verbs(tmp_path):
    lib = tmp_path / "lib"
    lib.mkdir()
    out = tmp_path / "args"
    h = lib / "tailscale"
    h.write_text('#!/bin/sh\nfor a in "$@"; do printf "%%s|" "$a"; done >> "%s"\n' % out)
    h.chmod(0o755)
    c = Card(helper_dir=str(lib), sudo=())
    for verb in ("on", "off", "connect", "check", "start-install"):
        assert c.tailscale(verb).ok
    assert out.read_text() == "on|off|connect|check|start-install|"
    for verb in ("reset", "save", "up", "", "on;reboot", "start-install ", "ON", None, "start-remove", "remove"):
        r = c.tailscale(verb)
        assert r.ok is False
    assert out.read_text() == "on|off|connect|check|start-install|"


# --- The tab ---

def test_tab_between_sound_and_qft8_when_on(client, card):
    ts(card)
    text = page(client.get("/"))
    assert text.index('href="/sound"') < text.index('<a href="/tailscale">Tailscale</a>') < text.index('href="/qft8"')
    r = client.get("/tailscale")
    assert r.status_code == 200
    assert '<a href="/tailscale" class="on" aria-current="page">Tailscale</a>' in page(r)


def test_not_installed_offers_install(client, card):
    ts(card, installed=False, version="", state="not-installed")
    text = page(client.get("/tailscale"))
    assert tab_forms(text) == [("/tailscale/check", "Check again", False), ("/tailscale/install", "Install", False)]
    assert "Connect" not in text and "Remove" not in text
    assert kv(text, "Installed") == "not installed"


def test_install_needs_a_wi_fi_network_and_says_so(client, card):
    ts(card, installed=False, version="", state="not-installed")
    card.state_value["network"]["on"] = "ap"
    text = page(client.get("/tailscale"))
    assert ("/tailscale/install", "Install", True) in tab_forms(text)
    assert "Install needs a Wi-Fi network with internet" in text


def test_install_starts_and_shows_progress(client, card):
    ts(card, installed=False, version="", state="not-installed")
    r = client.post("/tailscale/install")
    assert card.named("tailscale") == [("tailscale", "start-install")]
    ts(card, installed=False, version="", state="not-installed", fetch="downloading",
       fetch_bytes=42_500_000, fetch_total=101_000_000)
    text = page(client.get("/tailscale"))
    assert REFRESH in text
    assert 'max="101000000" value="42500000"' in text and "42 of 101 MB" in text
    assert "Downloading Tailscale 1.106.5…" in text
    assert tab_forms(text) == []
    assert r.status_code == 200


@pytest.mark.parametrize("word, line", [("checking", "Checking the download…"),
                                        ("installing", "Installing Tailscale…")])
def test_every_busy_word_refreshes_and_has_no_buttons(client, card, word, line):
    ts(card, fetch=word)
    text = page(client.get("/tailscale"))
    assert REFRESH in text and line in text
    assert tab_forms(text) == []


def test_a_busy_card_refuses_a_second_install(client, card):
    ts(card, fetch="installing", latest="1.108.0")
    r = client.post("/tailscale/install", data={"confirm": "yes"})
    assert r.status_code == 400
    assert "Tailscale is being installed. Wait until it is done." in text_of(r)
    assert "removed" not in text_of(r)
    assert card.named("tailscale") == []


def test_a_removing_left_by_an_earlier_build_is_no_fetch(client, card):
    """The page is drawn as if no fetch were going on: no busy line, the
    buttons of an idle card, the same page."""
    for kw in ({}, {"latest": "1.108.0"}, {"state": "needs-login"}, {"joined": True, "state": "connected"}):
        ts(card, fetch="", **kw)
        idle = page(client.get("/tailscale"))
        ts(card, fetch="removing", **kw)
        text = page(client.get("/tailscale"))
        assert text == idle, kw
        assert "Removing" not in text and 'class="notice wait"' not in text, kw
    assert REFRESH not in text                                         # joined and connected: no refresh
    ts(card, fetch="removing", latest="1.108.0")
    assert client.post("/tailscale/install").status_code == 200       # not refused as busy


def test_a_failed_install_says_why(client, card):
    ts(card, installed=False, version="", state="not-installed", fetch="failed",
       fetch_reason="the download did not match its checksum")
    assert "The last install failed: the download did not match its checksum" in page(client.get("/tailscale"))
    ts(card, installed=False, fetch="failed", fetch_reason="interrupted")
    assert "was cut short" in page(client.get("/tailscale"))


def test_the_install_box_shows_what_is_installed(client, card):
    ts(card, tested="1.106.4")
    text = page(client.get("/tailscale"))
    assert kv(text, "Installed") == "1.106.5"
    assert kv(text, "Latest available") == "1.106.5, looked up 2 minutes ago Check again"
    assert kv(text, "Tested with this card") == "1.106.4"
    assert "Tailscale is up to date." in text


GREYED_UPDATE = ("/tailscale/install", "Update", True)
LOOK_UP_FIRST = '<p class="note">Look the latest version up first.</p>'


def test_installed_with_the_latest_unknown_shows_the_greyed_update(client, card):
    for kw in ({}, {"joined": True, "state": "connected"}):
        ts(card, latest="", latest_age=None, **kw)
        text = page(client.get("/tailscale"))
        assert ('<form method="post" action="/tailscale/install"><button class="btn" disabled>Update</button>'
                '</form>') in text
        assert LOOK_UP_FIRST in text
        assert "Tailscale is up to date." not in text
        assert "/tailscale/install" not in [f[0] for f in tab_forms(text) if not f[2]]


def test_a_newer_version_offers_the_update_and_no_greyed_button(client, card):
    ts(card, latest="1.108.0")
    text = page(client.get("/tailscale"))
    f = tab_forms(text)
    assert ("/tailscale/install", "Update to 1.108.0", False) in f and GREYED_UPDATE not in f
    assert LOOK_UP_FIRST not in text


def test_the_same_version_says_up_to_date_and_has_no_update_button(client, card):
    ts(card)
    text = page(client.get("/tailscale"))
    assert "Tailscale is up to date." in text
    assert "/tailscale/install" not in [x[0] for x in tab_forms(text)]
    assert LOOK_UP_FIRST not in text


def test_not_installed_offers_install_alone(client, card):
    ts(card, installed=False, version="", state="not-installed", latest="")
    text = page(client.get("/tailscale"))
    assert [x for x in tab_forms(text) if x[0] == "/tailscale/install"] == [("/tailscale/install", "Install", False)]
    assert LOOK_UP_FIRST not in text and "Update" not in text.replace(">Update</a>", "")


def test_an_update_asks_first(client, card):
    ts(card, latest="1.108.0")
    assert ("/tailscale/install", "Update to 1.108.0", False) in tab_forms(page(client.get("/tailscale")))
    r = client.post("/tailscale/install")
    assert r.status_code == 200 and card.named("tailscale") == []
    assert "Update Tailscale to 1.108.0?" in page(r)
    r = client.post("/tailscale/install", data={"confirm": "yes"})
    assert card.named("tailscale") == [("tailscale", "start-install")]


def test_an_update_that_is_not_newer_is_refused(client, card):
    ts(card, latest="1.100.0")
    assert client.post("/tailscale/install", data={"confirm": "yes"}).status_code == 400
    assert card.named("tailscale") == []


def test_a_newer_release_than_the_tested_one_says_so(client, card):
    ts(card, latest="1.108.0")
    assert "1.108.0 is newer than the version this card was tested with (1.106.5)" in page(client.get("/tailscale"))


def test_the_page_looks_the_latest_up_only_when_it_is_stale_and_online(client, card):
    ts(card)
    client.get("/tailscale")
    assert card.named("tailscale") == []
    ts(card, latest="", latest_age=None)
    client.get("/tailscale")
    assert card.named("tailscale") == [("tailscale", "check")]
    card.calls.clear()
    card.state_value["network"]["on"] = "ap"
    client.get("/tailscale")
    assert card.named("tailscale") == []


def test_check_again(client, card):
    ts(card)
    r = client.post("/tailscale/check")
    assert r.status_code == 200 and card.named("tailscale") == [("tailscale", "check")]


def test_installed_not_joined_offers_connect(client, card):
    ts(card, state="needs-login")
    text = page(client.get("/tailscale"))
    assert ("/tailscale/connect", "Connect", False) in tab_forms(text)
    assert SSH_WARNING in text
    assert text.index(SSH_WARNING) < text.index('action="/tailscale/connect"')   # said before it is pressed
    r = client.post("/tailscale/connect")
    assert card.named("tailscale") == [("tailscale", "connect")]
    assert r.status_code == 200


def test_connect_shows_the_link(client, card):
    ts(card, state="needs-login", auth_url=SIGN_IN)
    r = client.get("/tailscale")
    text = page(r)
    assert text.count('href="%s"' % SIGN_IN) == 1 and SIGN_IN not in text.replace('href="%s"' % SIGN_IN, "")
    assert '<a href="%s" rel="noreferrer">' % SIGN_IN in text
    assert "sign in to Tailscale" in text
    assert REFRESH in text
    assert "/tailscale/connect" not in text            # one sign-in at a time


def test_no_link_tag_without_auth_url(client, card):
    ts(card, state="needs-login", auth_url="")
    text = page(client.get("/tailscale"))
    assert "login.tailscale.com" not in text and 'rel="noreferrer"' not in text
    assert REFRESH not in text


def test_waiting_for_approval(client, card):
    ts(card, state="needs-approval")
    text = page(client.get("/tailscale"))
    assert "administrator" in text and REFRESH in text
    assert "/tailscale/connect" not in text


def test_starting_refreshes_until_the_card_has_joined(client, card):
    ts(card, state="starting")
    assert REFRESH in page(client.get("/tailscale"))
    joined(card)
    card.state_value["tailscale"]["state"] = "starting"
    assert REFRESH not in page(client.get("/tailscale"))     # a stopped daemon: no reloading for ever


def test_a_join_that_cannot_be_finished_says_why(client, card):
    ts(card, state="connected", join_reason=JOIN_REASON)
    text = text_of(client.get("/tailscale"))
    assert ("The card is connected to Tailscale but could not finish joining: %s. Put that right over SSH "
            "through Tailscale or on the card itself (SSH from other networks may no longer answer) "
            "and the card finishes joining by itself; nothing is saved until then." % JOIN_REASON) in text
    assert "/tailscale/connect" not in text


@pytest.mark.parametrize("reason", [
    "the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address",
    "the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out"])
def test_the_two_filter_reasons_are_said_as_the_others(client, card, reason):
    ts(card, state="connected", join_reason=reason)
    text = text_of(client.get("/tailscale"))
    assert ("The card is connected to Tailscale but could not finish joining: %s. Put that right over SSH "
            "through Tailscale or on the card itself (SSH from other networks may no longer answer) "
            "and the card finishes joining by itself; nothing is saved until then." % reason) in text
    assert "/tailscale/connect" not in text


def test_no_join_reason_says_nothing_of_it(client, card):
    ts(card, state="needs-login", join_reason="")
    assert "could not finish joining" not in page(client.get("/tailscale"))


def test_joined_shows_state_name_address(client, card):
    joined(card)
    text = page(client.get("/tailscale"))
    assert kv(text, "State") == "connected"
    assert kv(text, "Name") == "link705.example.ts.net"
    assert kv(text, "Address") == "100.101.102.103"
    assert kv(text, "Bridge") == "listens on Tailscale only"
    assert REFRESH not in text


def test_the_full_name_is_one_row_and_the_network_and_host_name_are_not(client, card):
    joined(card, key_expiry="off")
    text = page(client.get("/tailscale"))
    assert kv(text, "Name") == "link705.example.ts.net"
    assert "<span>Network</span>" not in text
    assert "<span>link705</span>" not in text                 # the host name alone is no row's value
    assert kv_names(text)[-6:] == ["State", "Name", "Address", "Key expiry", "Bridge", "Web UI"]


def test_without_a_full_name_the_row_is_the_network(client, card):
    joined(card, dns_name="")
    text = page(client.get("/tailscale"))
    assert kv(text, "Network") == "example.ts.net"
    assert "<span>Name</span>" not in text
    assert "<span>link705</span>" not in text
    assert kv_names(text)[-5:] == ["State", "Network", "Address", "Bridge", "Web UI"]


def test_without_a_full_name_or_a_network_neither_row(client, card):
    joined(card, dns_name="", network="")
    text = page(client.get("/tailscale"))
    assert "<span>Name</span>" not in text and "<span>Network</span>" not in text
    assert kv_names(text)[-4:] == ["State", "Address", "Bridge", "Web UI"]


@pytest.mark.parametrize("value", [5, None, ["link705.example.ts.net"], {"x": 1}])
def test_a_full_name_that_is_not_a_string_is_drawn_as_empty(client, card, value):
    joined(card, dns_name=value)
    text = page(client.get("/tailscale"))
    assert "<span>Name</span>" not in text
    assert kv(text, "Network") == "example.ts.net"


@pytest.mark.parametrize("value", ["<script>x</script>", "link 705.example.ts.net", "<b>.example.ts.net", "l\u00efnk705.example.ts.net",
                                 "link705", "-x.example.ts.net", "a" * 64 + ".example.ts.net", "x..example.ts.net"])
def test_a_full_name_that_is_not_a_dns_name_does_not_arrive(client, card, value):
    joined(card, dns_name=value)
    text = page(client.get("/tailscale"))
    assert "<span>Name</span>" not in text and "script" not in text and "705.example" not in text
    assert kv(text, "Network") == "example.ts.net"
    joined(card, dns_name=value, network="")
    text = page(client.get("/tailscale"))
    assert "<span>Name</span>" not in text and "<span>Network</span>" not in text


def test_a_full_name_in_capitals_or_with_labels_of_63_is_drawn(client, card):
    for value in ("Link705.Example.TS.net", "a" * 63 + ".example.ts.net", "link705-1.example.ts.net"):
        joined(card, dns_name=value)
        assert kv(page(client.get("/tailscale")), "Name") == value


def test_joined_has_no_connect_and_no_sign_out(client, card):
    for state in ("connected", "offline", "starting", "ap", "invalid", "needs-login"):
        joined(card)
        card.state_value["tailscale"]["state"] = state
        text = page(client.get("/tailscale"))
        assert "/tailscale/connect" not in text, state
        assert "sign out" not in text.lower() and "sign-out" not in text.lower(), state
        assert "log out" not in text.lower() and "leave" not in text.lower(), state
        assert [f[0] for f in tab_forms(text)] == ["/tailscale/check"], state
    joined(card, latest="1.108.0")
    assert [f[0] for f in tab_forms(page(client.get("/tailscale")))] == [
        "/tailscale/check", "/tailscale/install"]


def test_a_second_connect_is_refused_before_the_helper_is_asked(client, card):
    joined(card)
    r = client.post("/tailscale/connect")
    assert r.status_code == 400 and card.named("tailscale") == []
    assert "already joined" in text_of(r)


def test_connect_without_the_program_is_refused(client, card):
    ts(card, installed=False, state="not-installed")
    assert client.post("/tailscale/connect").status_code == 400
    assert card.named("tailscale") == []


def test_connect_on_the_cards_own_network_is_left_to_the_helper(client, card):
    ts(card, state="needs-login")
    card.results["tailscale"] = Result(False, "", "tailscale: the card is not on a Wi-Fi network with internet\n")
    r = client.post("/tailscale/connect")
    assert "the card is not on a Wi-Fi network with internet" in text_of(r)


def test_a_network_or_name_that_is_not_known_has_no_row(client, card):
    joined(card, network="", name="", dns_name="")
    text = page(client.get("/tailscale"))
    assert '<span>Network</span>' not in text and '<span>Name</span>' not in text


def test_invalid_names_the_factory_reset(client, card):
    joined(card)
    card.state_value["tailscale"]["state"] = "invalid"
    text = page(client.get("/tailscale"))
    assert "This card's sign-in to Tailscale is no longer valid. A factory reset (Main page) allows a new one." in text.replace("&#39;", "'")
    assert "/tailscale/connect" not in text and kv(text, "State") == "sign-in no longer valid"


def test_ap_says_stopped(client, card):
    joined(card)
    card.state_value["tailscale"]["state"] = "ap"
    assert kv(page(client.get("/tailscale")), "State") == "stopped: the card is its own network, Link-705"


@pytest.mark.parametrize("state, words", [("offline", "no connection to Tailscale (no internet)"),
                                          ("starting", "starting"), ("needs-approval", "waiting for approval")])
def test_the_other_state_words(client, card, state, words):
    joined(card)
    card.state_value["tailscale"]["state"] = state
    assert kv(page(client.get("/tailscale")), "State") == words


def test_old_qft8_says_update(client, card):
    joined(card, qft8_binds=False, bridge_bind="all")
    text = page(client.get("/tailscale"))
    assert "update qFT8 to 3.45 or later" in text
    card.state_value["qft8"]["installed"] = False
    assert "update qFT8 to 3.45 or later" not in page(client.get("/tailscale"))
    joined(card)
    assert "update qFT8 to 3.45 or later" not in page(client.get("/tailscale"))


def test_the_bridge_row_when_it_is_not_bound(client, card):
    joined(card, bridge_bind="all", in_force=False)
    assert kv(page(client.get("/tailscale")), "Bridge") == "not limited to Tailscale"
    joined(card, bridge_bind="")
    assert kv(page(client.get("/tailscale")), "Bridge") == "not running"


def test_the_three_notes(client, card):
    joined(card)
    text = page(client.get("/tailscale"))
    assert "switch it off for this card in Tailscale's console" in text.replace("&#39;", "'")
    assert "after 180 days" in text
    assert "Every device in your Tailscale network can open these pages" in text
    assert "qFT8 on the other device needs Tailscale too" in text


INSTALLED_STATES = [
    ("not joined", dict(state="needs-login")),
    ("not joined, with the link", dict(state="needs-login", auth_url=SIGN_IN)),
    ("joined", dict(joined=True, state="starting", network="example.ts.net")),
    ("connected", dict(joined=True, state="connected", network="example.ts.net",
                       address="100.101.102.103", in_force=True, bridge_bind="100.101.102.103")),
    ("invalid", dict(joined=True, state="invalid")),
    ("Access Point", dict(joined=True, state="ap")),
]


@pytest.mark.parametrize("latest", ["1.106.5", "1.108.0", ""])
@pytest.mark.parametrize("name, fields", INSTALLED_STATES, ids=[n for n, _ in INSTALLED_STATES])
def test_an_installed_card_offers_no_removal(client, card, name, fields, latest):
    """Below the boxes: Update or "up to date" or the greyed Update, Connect
    while not joined, and nothing else."""
    ts(card, latest=latest, latest_age=120 if latest else None, **fields)
    if not latest:
        card.results["tailscale"] = Result(False, "", "")      # the lookup on the way in fails
    text = page(client.get("/tailscale"))
    assert "Remove Tailscale" not in text and "/tailscale/remove" not in text
    assert "Remove" not in text
    below = [f for f in tab_forms(text) if f[0] != "/tailscale/check"]
    allowed = {("/tailscale/install", "Update to 1.108.0", False), ("/tailscale/install", "Update", True),
               ("/tailscale/connect", "Connect", False)}
    assert set(below) <= allowed, below


def test_a_post_to_the_old_removal_address_is_an_unknown_page(client, card):
    for kw in ({}, {"joined": True, "state": "connected"}):
        ts(card, **kw)
        unknown = client.post("/tailscale/no-such-button")
        for data in ({}, {"confirm": "yes"}):
            r = client.post("/tailscale/remove", data=data)
            assert r.status_code == 404
            assert page(r) == page(unknown)
    assert client.get("/tailscale/remove").status_code == 404
    assert card.named("tailscale") == []


def test_helper_refusal_is_shown(client, card):
    ts(card, state="needs-login")
    card.results["tailscale"] = Result(False, "", "tailscale: this card has already joined a Tailscale network; "
                                                  "a factory reset allows another\n")
    r = client.post("/tailscale/connect")
    assert "tailscale: this card has already joined a Tailscale network; a factory reset allows another" in text_of(r)
    assert 'class="notice error"' in page(r)
    assert r.status_code == 200      # as the qFT8 and SSH pages show a helper's refusal


def test_a_helper_that_timed_out_is_said_to_be_still_working(client, card):
    ts(card)
    card.results["tailscale"] = TIMED_OUT
    assert "still working on it" in page(client.post("/tailscale/check"))


def test_post_from_elsewhere_is_refused(client, card):
    ts(card, state="needs-login")
    for path, data in (("/tailscale/switch", {"to": "off"}), ("/tailscale/check", {}),
                       ("/tailscale/install", {"confirm": "yes"}),
                       ("/tailscale/connect", {})):
        r = client.post(path, data=data, headers={"Origin": "http://evil.example"})
        assert r.status_code == 403, path
        r = client.post(path, data=data, headers={"Origin": None})
        assert r.status_code == 403, path
    assert card.named("tailscale") == []


def test_a_get_of_a_post_address_goes_back_to_its_page(client, card):
    ts(card)
    for path in ROUTES:
        r = client.get(path)
        assert (r.status_code, r.headers["Location"]) == (303, "/tailscale"), path
    r = client.get("/tailscale/switch")
    assert (r.status_code, r.headers["Location"]) == (303, "/")
    assert card.named("tailscale") == []


def test_a_get_of_a_post_address_while_off_is_a_404_at_once(client, card):
    unknown = client.get("/no-such-page")
    for path in ROUTES:
        r = client.get(path)
        assert (r.status_code, page(r)) == (unknown.status_code, page(unknown)), path
        assert "Location" not in r.headers, path
    # the switch is on the Main page's own and is never hidden
    r = client.get("/tailscale/switch")
    assert (r.status_code, r.headers["Location"]) == (303, "/")


def test_the_ssh_warning_is_in_the_sign_in_box_above_the_link(client, card):
    ts(card, state="needs-login", auth_url=SIGN_IN)
    text = page(client.get("/tailscale"))
    box = re.search(r'<div class="box" id="sign-in">.*?\n</div>', text, re.S).group(0)
    assert text.count(SSH_WARNING) == 1
    assert box.index(SSH_WARNING) < box.index('<a href="%s"' % SIGN_IN)


# --- Key expiry ---

def kv_names(text):
    return re.findall(r'<div class="kv"><span>([^<]*)</span>', text)


def test_key_expiry_on_has_the_row_and_the_notice(client, card):
    joined(card, key_expiry="2027-06-11")
    r = client.get("/tailscale")
    text, words = page(r), text_of(r)
    assert kv(text, "Key expiry") == "on: the key runs out on 2027-06-11"
    names = kv_names(text)
    assert names.index("Address") + 1 == names.index("Key expiry") == names.index("Bridge") - 1
    assert '<p class="notice wait">%s</p>' % KEY_NOTICE in words
    assert words.count(KEY_NOTICE) == 1
    assert words.count("2027-06-11") == 2                       # once in the row, once in the notice
    # Under the box, never above it.
    assert text.index("Tailnet settings") < text.index("Switch key expiry off for this card")
    assert KEY_FOOT not in words
    assert REFRESH not in text                                  # the page does not ask again for it


def test_key_expiry_off_has_the_row_alone(client, card):
    joined(card, key_expiry="off")
    r = client.get("/tailscale")
    text, words = page(r), text_of(r)
    assert kv(text, "Key expiry") == "off"
    assert "Switch key expiry off" not in words
    assert KEY_FOOT not in words and "after 180 days" not in words


def test_key_expiry_unknown_has_no_row_and_the_foot_note(client, card):
    joined(card, key_expiry="")
    r = client.get("/tailscale")
    assert "Key expiry" not in kv_names(page(r))
    assert "Switch key expiry off" not in text_of(r)
    assert text_of(r).count(KEY_FOOT) == 1


def test_key_expiry_of_a_card_that_has_not_joined_has_no_row(client, card):
    ts(card, state="connected", key_expiry="2027-06-11")
    r = client.get("/tailscale")
    assert "Key expiry" not in kv_names(page(r))
    assert "Switch key expiry off" not in text_of(r)


@pytest.mark.parametrize("value", ["<b>x</b>", "2027-06-11<b>", "2027-6-11", "on", "OFF", 20270611, None,
                                   ["2027-06-11"], "\uff12\uff10\uff12\uff17-06-11"])
def test_key_expiry_in_another_form_is_drawn_as_unknown(client, card, value):
    joined(card, key_expiry=value)
    r = client.get("/tailscale")
    text = page(r)
    assert "<b>" not in text
    assert "Key expiry" not in kv_names(text)
    assert "Switch key expiry off" not in text_of(r)
    assert text_of(r).count(KEY_FOOT) == 1
    assert "<b>" not in page(client.get("/")) and "key expiry is on" not in page(client.get("/"))


def test_the_key_expiry_step_is_said_before_the_join_beside_connect(client, card):
    ts(card, state="needs-login")
    words = text_of(client.get("/tailscale"))
    assert words.count(KEY_STEP) == 1
    assert words.index(SSH_WARNING) < words.index(KEY_STEP) < words.index('action="/tailscale/connect"')
    assert '<p class="note">%s</p>' % KEY_STEP in words


def test_the_key_expiry_step_is_said_in_the_sign_in_box_above_the_link(client, card):
    ts(card, state="needs-login", auth_url=SIGN_IN)
    text = page(client.get("/tailscale"))
    box = html.unescape(re.search(r'<div class="box" id="sign-in">.*?\n</div>', text, re.S).group(0))
    assert html.unescape(text).count(KEY_STEP) == 1
    assert box.index(SSH_WARNING) < box.index(KEY_STEP) < box.index('<a href="%s"' % SIGN_IN)
    assert '<p>%s</p>' % KEY_STEP in box


def test_the_key_expiry_step_is_not_said_once_joined(client, card):
    joined(card)
    assert KEY_STEP not in text_of(client.get("/tailscale"))


# --- What comes from outside is text ---

def test_names_are_escaped(client, card):
    joined(card, network="<script>x</script>", name="<b>n</b>", dns_name="", version="<i>v</i>",
           latest="<u>l</u>", fetch_reason="")
    text = page(client.get("/tailscale"))
    assert "<script>x</script>" not in text and "&lt;script&gt;x&lt;/script&gt;" in text
    assert "<b>n</b>" not in text and "<i>v</i>" not in text and "<u>l</u>" not in text
    r = client.get("/")
    assert "<script>x</script>" not in page(r) and "&lt;script&gt;x&lt;/script&gt;" in page(r)


def test_a_failure_reason_is_escaped(client, card):
    ts(card, fetch="failed", fetch_reason="<script>alert(1)</script>")
    text = page(client.get("/tailscale"))
    assert "<script>alert(1)</script>" not in text and "&lt;script&gt;" in text


def test_a_sign_in_link_is_only_an_href_with_the_pages_own_text(client, card):
    ts(card, state="needs-login", auth_url="https://login.tailscale.com/a/x?y=1&z=2")
    text = page(client.get("/tailscale"))
    assert re.findall(r'<a href="([^"]*)" rel="noreferrer">([^<]*)</a>', text) == [
        ("https://login.tailscale.com/a/x?y=1&amp;z=2", "Open the Tailscale sign-in")]


def test_a_link_that_is_not_tailscales_is_not_drawn_as_one(client, card):
    # card-state never passes one; the pages do not rely on it alone.
    for url in ("http://login.tailscale.com/a/x", "https://evil.example/a/x", "javascript:alert(1)",
                "https://login.tailscale.com.evil.example/a", "https://login.tailscale.com/a/x y",
                'https://login.tailscale.com/a/x"><script>y</script>', "https://login.tailscale.com/a/x\n"):
        ts(card, state="needs-login", auth_url=url)
        text = page(client.get("/tailscale"))
        assert "noreferrer" not in text, url


def test_the_link_is_not_drawn_once_the_card_has_joined(client, card):
    joined(card, auth_url=SIGN_IN)
    assert "noreferrer" not in page(client.get("/tailscale"))
    ts(card, state="connected", auth_url=SIGN_IN)
    assert "noreferrer" not in page(client.get("/tailscale"))


def test_a_full_name_of_253_characters_is_drawn_and_of_254_is_not(client, card):
    name = "a" * 63 + "." + "b" * 63 + "." + "c" * 63 + "." + "d" * 61
    joined(card, dns_name=name)
    assert kv(page(client.get("/tailscale")), "Name") == name
    joined(card, dns_name=name + "d")
    text = page(client.get("/tailscale"))
    assert "<span>Name</span>" not in text and kv(text, "Network") == "example.ts.net"


# --- The pages answer through Tailscale only while the card can be reached through it (Task 18) ---

PAGES_FIRST = ("Once the card has joined, these pages answer through Tailscale only while the card is "
               "connected to it: this page stops answering from the Wi-Fi. Open the pages then from a "
               "device in your Tailscale network, by the card's name there")
PAGES_FOOT = ("While the card is connected to Tailscale, these pages answer through Tailscale only. "
              "Without Tailscale (no internet, the card as its own network Link-705, Tailscale switched "
              "off) they answer on the Wi-Fi as before.")


def pages_before(example):
    """The before-the-join sentence, with the example address or without one."""
    return (PAGES_FIRST + (" (for example %s)" % example if example else "")
            + " or its Tailscale address; your Tailscale app shows both.")


def test_the_two_boxes_are_headed_version_and_tailnet_settings(client, card):
    # Sardar, 2026-12-13.
    joined(card)
    text = page(client.get("/tailscale"))
    assert re.findall(r"<h2>(.*?)</h2>", text) == ["Version", "Tailnet settings"]
    assert "Tailscale on this card" not in text and "This card in Tailscale" not in text


def test_the_pages_row_through_tailscale_only_after_the_bridge_row(client, card):
    joined(card, web_only=True)
    text = page(client.get("/tailscale"))
    assert kv(text, "Web UI") == "answers through Tailscale only"
    names = kv_names(text)
    assert names.index("Bridge") + 1 == names.index("Web UI")


def test_the_pages_row_on_the_wi_fi_too(client, card):
    joined(card, web_only=False)
    text = page(client.get("/tailscale"))
    assert kv(text, "Web UI") == "answers on the Wi-Fi too"
    names = kv_names(text)
    assert names.index("Bridge") + 1 == names.index("Web UI")
    joined(card, web_only="yes")                               # anything but True is "too"
    assert kv(page(client.get("/tailscale")), "Web UI") == "answers on the Wi-Fi too"


def test_no_pages_row_before_the_join(client, card):
    ts(card, state="connected", web_only=True)
    assert "Web UI" not in kv_names(page(client.get("/tailscale")))


@pytest.mark.parametrize("name, example", [("TX-500MP", "http://tx-500mp/"), ("link705", "http://link705/"),
                                           ("A" * 63, "http://%s/" % ("a" * 63))])
def test_the_pages_sentence_before_the_join_beside_connect(client, card, name, example):
    card.state_value["bridge"]["name"] = name
    ts(card, state="needs-login")
    words = text_of(client.get("/tailscale"))
    sentence = pages_before(example)
    assert words.count(sentence) == 1
    assert '<p class="note">%s</p>' % sentence in words
    assert (words.index(SSH_WARNING) < words.index(sentence) < words.index(KEY_STEP)
            < words.index('action="/tailscale/connect"'))


def test_the_pages_sentence_in_the_sign_in_box_above_the_link(client, card):
    ts(card, state="needs-login", auth_url=SIGN_IN)
    text = page(client.get("/tailscale"))
    box = html.unescape(re.search(r'<div class="box" id="sign-in">.*?\n</div>', text, re.S).group(0))
    sentence = pages_before("http://tx-500mp/")
    assert html.unescape(text).count(sentence) == 1
    assert '<p>%s</p>' % sentence in box
    assert box.index(SSH_WARNING) < box.index(sentence) < box.index(KEY_STEP) < box.index('<a href="%s"' % SIGN_IN)


@pytest.mark.parametrize("name", ["TX_500", "TX 500", "-tx", "tx-", "tx.500", "A" * 64, "",
                                  "ТХ500", "<b>x</b>", None, 5])
def test_the_pages_sentence_without_an_example_for_a_name_that_is_not_a_plain_label(client, card, name):
    card.state_value["bridge"]["name"] = name
    ts(card, state="needs-login")
    r = client.get("/tailscale")
    words = text_of(r)
    assert words.count(pages_before("")) == 1
    assert "for example http" not in words
    assert "<b>" not in page(r)


def test_the_pages_sentence_is_not_said_once_joined(client, card):
    joined(card)
    assert PAGES_FIRST not in text_of(client.get("/tailscale"))


@pytest.mark.parametrize("how", ["joined", "not joined", "busy"])
def test_the_pages_foot_note_before_every_device(client, card, how):
    if how == "joined":
        joined(card)
    elif how == "busy":
        ts(card, fetch="downloading")
    else:
        ts(card, state="needs-login")
    words = text_of(client.get("/tailscale"))
    assert words.count(PAGES_FOOT) == 1
    assert '<p class="note">%s</p>' % PAGES_FOOT in words
    assert words.index(PAGES_FOOT) < words.index("Every device in your Tailscale network can open these pages")
