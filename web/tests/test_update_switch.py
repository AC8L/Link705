"""The Main page's Updates switch: the last row, under Tailscale. While it
is on, the Update tab, its addresses and the footer's link are there; off
(a fresh card, a factory reset) hides them."""
import html
import re

from link705web.card import Card, Result


def page(r):
    return r.get_data(as_text=True)


def off(card):
    card.state_value["update"]["switch"] = False


def words(r):
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", "", html.unescape(page(r))))


def rows(text):
    return re.findall(r'<tr class="mode" id="([a-z]+)"', text)


def test_the_updates_row_is_the_last_under_gps_and_the_time_server(client, make_client, card):
    assert rows(page(client.get("/"))) == ["bridge", "tci", "varanny", "hamlib", "tailscale", "gps", "timeserver",
                                           "updates"]
    assert rows(page(make_client(emulator_ready=True).get("/"))) == [
        "bridge", "tci", "varanny", "emulator", "hamlib", "tailscale", "gps", "timeserver", "updates"]


def test_on_the_row_says_so_and_links_the_update_page(client, card):
    text = html.unescape(page(client.get("/")))
    row = text[text.index('id="updates"'):text.index("</tr>", text.index('id="updates"'))]
    assert "Updates are On" in row
    assert '<a href="/update">Update page</a>' in row
    assert 'action="/update/switch"' in row and 'value="off"' in row


def test_on_with_a_newer_release_the_row_names_it(client, card):
    card.state_value["update"].update(latest="1.4", newer=True)
    assert "Updates are On · 1.4 is available" in words(client.get("/"))
    card.state_value["update"].update(fetch="installing")
    assert "Updates are On · updating" in words(client.get("/"))


def test_on_the_tab_and_the_footer_link_are_there(card, tmp_path):
    from conftest import Client
    from link705web.app import create_app
    f = tmp_path / "version"
    f.write_text("1.3\n")
    text = page(Client(create_app(card, version_file=str(f))).get("/"))
    assert '<a href="/update"' in text and ">Update</a>" in text
    assert '<footer class="foot">ver <a href="/update">1.3</a> AC8L' in text


def test_off_hides_the_tab_the_link_and_the_addresses(make_client, card, tmp_path):
    off(card)
    f = tmp_path / "version"
    f.write_text("1.3\n")
    from conftest import Client
    from link705web.app import create_app
    client = Client(create_app(card, version_file=str(f)))
    text = page(client.get("/"))
    assert ">Update</a>" not in text
    assert '<footer class="foot">ver 1.3 AC8L' in text
    row = text[text.index('id="updates"'):text.index("</tr>", text.index('id="updates"'))]
    assert "Updates are Off" in row and "Update page" not in row
    assert 'value="on"' in row
    # Sardar's call: the Main page, not an error (an Update page that
    # refreshed itself through the restart into a version with updates off).
    for r in (client.get("/update"), client.post("/update/check"),
              client.post("/update/start", data={"confirm": "yes"}), client.get("/update/start")):
        assert (r.status_code, r.headers.get("Location")) == (303, "/")
    assert card.named("update_check") == [] and card.named("update_start") == []


def test_the_switch_runs_the_helper_and_draws_the_main_page(client, card):
    r = client.post("/update/switch", data={"to": "off"})
    assert r.status_code == 200 and card.named("update_switch") == [("update_switch", "off")]
    assert 'id="updates"' in page(r)
    client.post("/update/switch", data={"to": "on"})
    assert card.named("update_switch")[-1] == ("update_switch", "on")


def test_the_switch_works_while_off(client, card):
    off(card)
    r = client.post("/update/switch", data={"to": "on"})
    assert r.status_code == 200 and card.named("update_switch") == [("update_switch", "on")]


def test_an_unknown_choice_is_refused_before_the_helper(client, card):
    r = client.post("/update/switch", data={"to": "maybe"})
    assert r.status_code == 400 and card.named("update_switch") == []


def test_a_refusal_of_the_helper_is_shown(client, card):
    card.results["update_switch"] = Result(
        False, "", "update: an update is in progress; switch updates off when it is done")
    text = html.unescape(page(client.post("/update/switch", data={"to": "off"})))
    assert "an update is in progress; switch updates off when it is done" in text


def test_the_switch_address_loaded_by_the_browser_goes_to_the_main_page(client, card):
    off(card)
    r = client.get("/update/switch")
    assert r.status_code == 303 and r.headers["Location"].endswith("/")


def test_the_card_asks_only_on_or_off():
    got = Card().update_switch("check")
    assert not got.ok and "not something the pages may ask for" in got.err


# The Update tab's Betas switch

def test_the_betas_switch_says_what_is_offered(client, card):
    text = html.unescape(page(client.get("/update")))
    assert 'action="/update/betas"' in text and 'name="to" value="on"' in text
    assert "Only releases are offered." in text
    card.state_value["update"]["betas"] = True
    text = html.unescape(page(client.get("/update")))
    assert 'name="to" value="off"' in text and "Betas are offered as well as releases." in text


def test_the_betas_switch_is_greyed_out_while_busy(client, card):
    card.state_value["update"].update(fetch="downloading")
    text = page(client.get("/update"))
    form = text[text.index('action="/update/betas"'):text.index("</form>", text.index('action="/update/betas"'))]
    assert "disabled" in form


def test_switching_betas_saves_and_looks_again(client, card):
    r = client.post("/update/betas", data={"to": "on"})
    assert r.status_code == 200
    names = [c for c in card.calls if c[0] in ("update_betas", "update_check")]
    assert names == [("update_betas", "on"), ("update_check",)]


def test_a_refused_betas_switch_is_shown_and_not_looked_up(client, card):
    card.results["update_betas"] = Result(False, "", "update: an update is in progress; change this when it is done")
    r = client.post("/update/betas", data={"to": "off"})
    assert "an update is in progress" in page(r)
    assert ("update_check",) not in card.calls


def test_betas_refuses_an_unknown_choice_and_a_busy_card(client, card):
    assert client.post("/update/betas", data={"to": "maybe"}).status_code == 400
    card.state_value["update"].update(fetch="installing")
    assert client.post("/update/betas", data={"to": "on"}).status_code == 400
    assert not [c for c in card.calls if c[0] == "update_betas"]


def test_betas_is_not_there_while_updates_are_off(client, card):
    off(card)
    for r in (client.post("/update/betas", data={"to": "on"}), client.get("/update/betas")):
        assert (r.status_code, r.headers.get("Location")) == (303, "/")
    assert not [c for c in card.calls if c[0] == "update_betas"]


def test_card_update_betas_refuses_anything_but_on_and_off():
    r = Card().update_betas("check")
    assert not r.ok
