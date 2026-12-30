"""A form's answer is never the result of a form in the browser's history.

On 2026-12-19 browsing the pages switched GPS off on a card: the browser sent
again the "GPS off" form of an hour before (a page that had been drawn as the
answer to that form, reloaded, gone back to or restored). Every form's answer
now leads with 303 See Other to a one-time address, /shown/<token>, which
hands the page out once. A reload, Back or a restored tab then loads that
address again and lands on the form's own page, freshly read: nothing is sent
again. Pages that show a password are the exception (a password is never in an
address, a cookie or a redirect): they stay the form's own answer, and the
bridge password's New and Set take a one-time token, so that a resent form
changes nothing.
"""
import re

import pytest

import link705web.app as appmod
from link705web.card import Result

SHOWN = re.compile(r"^/shown/[A-Za-z0-9_-]{20,}$")
TOKEN = re.compile(r'<input type="hidden" name="once" value="([A-Za-z0-9_-]{20,})">')
STALE = "This page was out of date: nothing was changed. Try again."


def gps_on(card):
    card.state_value["gps"].update(switch=True, answered=True)


def once_from(r):
    found = TOKEN.findall(r.get_data(as_text=True))
    assert found, "no one-time token on the page"
    return found[0]


def test_a_form_answer_leads_to_a_one_time_address(client, card):
    gps_on(card)
    r = client.post("/gps/switch", data={"to": "off"}, raw=True)
    assert r.status_code == 303
    assert SHOWN.match(r.headers["Location"])
    assert card.named("gps") == [("gps", "off")]
    assert r.headers["Cache-Control"] == "no-store"


def test_the_one_time_address_shows_the_answer_once(client, card):
    gps_on(card)
    card.state_value["timeserver"]["switch"] = True
    r = client.post("/gps/switch", data={"to": "off"}, raw=True)
    shown = r.headers["Location"]
    first = client.get(shown)
    assert first.status_code == 200
    assert "The time server was switched off too." in first.get_data(as_text=True)
    # A reload, Back or a restored tab: the form's own page, nothing sent again.
    again = client.get(shown)
    assert (again.status_code, again.headers["Location"]) == (303, "/")
    assert card.named("gps") == [("gps", "off")]


@pytest.mark.parametrize("path,data,page", [
    ("/sound/tx-level", {"level": "loud"}, "/sound"),
    ("/gps/port", {"port": ""}, "/gps"),
    ("/radio/save", {"model": "nonsense"}, "/radio"),
])
def test_a_used_address_leads_to_the_forms_own_page(client, card, path, data, page):
    gps_on(card)
    shown = client.post(path, data=data, raw=True).headers["Location"]
    client.get(shown)
    assert client.get(shown).headers["Location"] == page


def test_a_refusal_keeps_its_status(client, card):
    r = client.post("/gps/switch", data={"to": "maybe"}, raw=True)
    assert r.status_code == 303
    assert client.get(r.headers["Location"]).status_code == 400


def test_an_unknown_address_leads_to_the_main_page(client, card):
    r = client.get("/shown/" + "x" * 24)
    assert (r.status_code, r.headers["Location"]) == (303, "/")
    assert card.calls == []


def test_another_host_does_not_get_the_answer(client, card):
    gps_on(card)
    card.state_value["timeserver"]["switch"] = True
    shown = client.post("/gps/switch", data={"to": "off"}, raw=True).headers["Location"]
    other = client.get(shown, headers={"Host": "evil.example"})
    assert other.status_code == 303
    assert "switched off too" not in other.get_data(as_text=True)
    # The card's own browser still gets it.
    assert "The time server was switched off too." in client.get(shown).get_data(as_text=True)


def test_an_answer_not_fetched_in_time_is_gone(client, card, monkeypatch):
    clock = [1000.0]
    monkeypatch.setattr(appmod, "now", lambda: clock[0])
    gps_on(card)
    card.state_value["timeserver"]["switch"] = True
    shown = client.post("/gps/switch", data={"to": "off"}, raw=True).headers["Location"]
    clock[0] += 61
    r = client.get(shown)
    assert (r.status_code, r.headers["Location"]) == (303, "/")


def test_a_confirmation_posts_to_the_buttons_own_address(client, card):
    r = client.post("/power", data={"action": "reboot"})
    text = r.get_data(as_text=True)
    assert '<form method="post" action="/power" class="row">' in text
    assert card.named("power") == []


def test_a_confirmed_reboot_is_not_sent_again(client, card):
    r = client.post("/power", data={"action": "reboot", "confirm": "yes"}, raw=True)
    assert SHOWN.match(r.headers["Location"])
    client.get(r.headers["Location"])
    client.get(r.headers["Location"])
    assert card.named("power") == [("power", "reboot")]


def test_a_refused_change_from_elsewhere_is_not_kept(client, card):
    r = client.post("/mode", data={"mode": "bridge"}, headers={"Origin": "http://evil.example"}, raw=True)
    assert r.status_code == 403 and "Location" not in r.headers


@pytest.mark.parametrize("path,data", [
    ("/bridge-password", {"action": "show"}),
    ("/wifi/ap/show", {}),
])
def test_a_page_with_a_password_is_the_forms_own_answer(client, card, path, data):
    card.results["bridge_password"] = Result(True, "shown-pass-1\n", "")
    r = client.post(path, data=data, raw=True)
    assert r.status_code == 200
    assert "Location" not in r.headers


def test_a_new_password_is_made_once_per_confirmation(client, card):
    card.results["bridge_password"] = Result(True, "fresh-pass-9\n", "")
    ask = client.post("/bridge-password", data={"action": "new"})
    form = {"action": "new", "confirm": "yes", "once": once_from(ask)}
    r = client.post("/bridge-password", data=form, raw=True)
    assert r.status_code == 200 and "fresh-pass-9" in r.get_data(as_text=True)
    # The same form again (a reload of that answer): nothing is changed.
    again = client.post("/bridge-password", data=form)
    assert STALE in again.get_data(as_text=True)
    assert card.named("bridge_password") == [("bridge_password", "new")]


def test_a_set_password_is_set_once_per_main_page(client, card):
    card.results["bridge_password"] = Result(True, "my-own-pass-1\n", "")
    form = {"action": "set", "password": "my-own-pass-1", "once": once_from(client.get("/"))}
    assert client.post("/bridge-password", data=form, raw=True).status_code == 200
    assert STALE in client.post("/bridge-password", data=form).get_data(as_text=True)
    assert card.named("bridge_password") == [("bridge_password", "set", "my-own-pass-1")]


@pytest.mark.parametrize("form", [
    {"action": "new", "confirm": "yes"},
    {"action": "set", "password": "my-own-pass-1"},
    {"action": "set", "password": "my-own-pass-1", "once": "y" * 24},
])
def test_new_or_set_without_a_fresh_token_changes_nothing(client, card, form):
    r = client.post("/bridge-password", data=form)
    assert STALE in r.get_data(as_text=True)
    assert card.named("bridge_password") == []
