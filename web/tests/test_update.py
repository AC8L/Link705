"""The Update tab: this card's version, the latest release, and Update."""
import html
import re

from conftest import Client
from link705web.app import create_app
from link705web.card import Result

REFRESH = b'http-equiv="refresh"'
RELEASES = "https://github.com/AC8L/Link705/releases"
INSTALLER = "curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash"


def page(r):
    return r.get_data(as_text=True)


def text_of(r):
    return html.unescape(page(r))


def u(card, **kw):
    card.state_value["update"].update(**kw)


def newer(card, **kw):
    u(card, latest="1.4", tag="v1.4-build.7", newer=True, **kw)


def forms(text):
    """(action, button text, disabled) for each form with a button."""
    out = []
    for f in re.findall(r'<form method="post" action="([^"]*)"[^>]*>(.*?)</form>', text, re.S):
        for attrs, label in re.findall(r'<button([^>]*)>(.*?)</button>', f[1], re.S):
            out.append((f[0], label.strip(), "disabled" in attrs))
    return out


def kv(text, name):
    m = re.search(r'<div class="kv"><span>%s</span>(.*?)</div>' % re.escape(name), text, re.S)
    assert m, name
    return " ".join(re.sub(r"<[^>]+>", " ", m.group(1)).split())


def starts(text):
    return [f for f in forms(text) if f[0] == "/update/start"]


def test_the_tab_is_there_and_current(client):
    text = page(client.get("/update"))
    assert 'aria-current="page">Update<' in text
    assert '<a href="/update"' in text
    # After the others: qFT8's tab is hidden here (the bridge off, qFT8 installed).
    assert text.index(">Sound<") < text.index(">Update<")
    assert ">qFT8<" not in text


def test_the_footer_version_links_to_the_tab(card, tmp_path):
    f = tmp_path / "VERSION"
    f.write_text("1.3\n")
    text = page(Client(create_app(card, version_file=str(f))).get("/"))
    assert re.search(r'<footer class="foot">ver <a href="/update">[^<]+</a>', text)


def test_up_to_date(client, card):
    r = client.get("/update")
    text = page(r)
    assert kv(text, "This card") == "1.3"
    assert kv(text, "Latest release").startswith("1.3")
    assert "up to date" in text
    assert starts(text) == []
    assert REFRESH not in r.data
    assert card.named("update_check") == []


def test_a_newer_release_offers_the_button(client, card):
    newer(card, notes="Fixes things.")
    text = page(client.get("/update"))
    assert kv(text, "Latest release").startswith("1.4")
    assert starts(text) == [("/update/start", "Update to 1.4", False)]


def test_pressing_update_asks_first(client, card):
    newer(card)
    r = client.post("/update/start")
    assert r.status_code == 200
    text = text_of(r)
    assert "Update to 1.4?" in text
    assert "standby" in text
    assert "restart" in text
    assert "Settings, Wi-Fi, qFT8, the bridge password and Tailscale are kept" in text
    assert card.named("update_start") == []


def test_confirmed_update_starts_and_goes_back_to_the_page(client, card):
    newer(card)
    r = client.post("/update/start", data={"confirm": "yes"})
    assert r.status_code == 303
    assert r.headers["Location"].endswith("/update")
    assert card.named("update_start") == [("update_start",)]


def test_a_refusal_of_the_helper_is_shown(client, card):
    newer(card)
    card.results["update_start"] = Result(False, "", "another action is in progress; try again in a moment")
    r = client.post("/update/start", data={"confirm": "yes"})
    assert "another action is in progress; try again in a moment" in text_of(r)


def test_nothing_newer_is_refused_without_the_helper(client, card):
    r = client.post("/update/start", data={"confirm": "yes"})
    assert r.status_code == 400
    assert "the card is up to date" in text_of(r)
    assert card.named("update_start") == []


def test_not_looked_up_is_refused(client, card):
    u(card, latest="", tag="", newer=False)
    r = client.post("/update/start", data={"confirm": "yes"})
    assert r.status_code == 400
    assert "look the latest release up first" in text_of(r)
    assert card.named("update_start") == []


def test_a_release_with_no_update_file(client, card):
    newer(card, has_file=False)
    text = text_of(client.get("/update"))
    assert "this release has no update file" in text
    assert 'href="%s"' % RELEASES in text
    assert starts(text) == []
    r = client.post("/update/start", data={"confirm": "yes"})
    assert r.status_code == 400
    assert card.named("update_start") == []


def test_a_card_set_up_with_the_installer(client, card):
    newer(card, installer_card=True)
    text = text_of(client.get("/update"))
    assert "This card was set up with the installer: update it with the installer:" in text
    assert INSTALLER in text
    assert starts(text) == []
    assert client.post("/update/start", data={"confirm": "yes"}).status_code == 400
    assert card.named("update_start") == []


def test_a_release_for_another_os_says_so_with_the_releases_link(client, card):
    newer(card, fetch="failed", fetch_reason="this release needs a fresh flash: Raspberry Pi OS 2027-01-01")
    text = text_of(client.get("/update"))
    assert "this release needs a fresh flash: Raspberry Pi OS 2027-01-01" in text
    assert 'href="%s"' % RELEASES in text
    assert starts(text) == []


def test_a_fresh_flash_failure_of_the_latest_release_offers_no_button(client, card):
    newer(card, fetch="failed", fetch_reason="this release needs a fresh flash: 1.4 is made for "
          "Raspberry Pi OS 2027-01-01, and this card has 2026-10-06")
    text = text_of(client.get("/update"))
    assert "this release needs a fresh flash: 1.4 is made for" in text
    assert starts(text) == []


def test_a_fresh_flash_failure_of_an_earlier_release_offers_the_newer_one(client, card):
    u(card, latest="1.5", tag="v1.5-build.9", newer=True, fetch="failed",
      fetch_reason="this release needs a fresh flash: 1.4 is made for Raspberry Pi OS 2027-01-01, "
      "and this card has 2026-10-06")
    text = text_of(client.get("/update"))
    assert starts(text) == [("/update/start", "Update to 1.5", False)]


def test_a_fresh_flash_failure_of_the_latest_beta_offers_no_button(client, card):
    u(card, latest="1.3-beta2", tag="v1.3-beta2-build.31", newer=True, fetch="failed",
      fetch_reason="this release needs a fresh flash: 1.3-beta2 is made for Raspberry Pi OS 2027-01-01, "
      "and this card has 2026-10-06")
    assert starts(text_of(client.get("/update"))) == []


def test_a_fresh_flash_failure_of_an_earlier_beta_offers_the_newer_one(client, card):
    u(card, latest="1.3-beta2", tag="v1.3-beta2-build.31", newer=True, fetch="failed",
      fetch_reason="this release needs a fresh flash: 1.3-beta1 is made for Raspberry Pi OS 2027-01-01, "
      "and this card has 2026-10-06")
    assert starts(text_of(client.get("/update"))) == [("/update/start", "Update to 1.3-beta2", False)]


def test_another_failure_shows_its_reason(client, card):
    newer(card, fetch="failed", fetch_reason="downloading: could not reach github.com")
    text = text_of(client.get("/update"))
    assert "The last update failed: downloading: could not reach github.com" in text
    assert 'href="%s"' % RELEASES not in text
    assert starts(text) == [("/update/start", "Update to 1.4", False)]


def test_downloading_shows_the_bar_and_refreshes(client, card):
    newer(card, fetch="downloading", fetch_bytes=42_500_000, fetch_total=101_000_000)
    r = client.get("/update")
    text = page(r)
    assert REFRESH in r.data
    assert 'url=/update"' in text
    assert '<progress max="101000000" value="42500000">' in text
    assert "42 of 101 MB" in text
    assert "Downloading 1.4" in text
    assert starts(text) == []
    assert card.named("update_check") == []


def test_checking_and_installing_refresh(client, card):
    for word, line in (("checking", "Checking the download"), ("installing", "Installing 1.4")):
        newer(card, fetch=word)
        r = client.get("/update")
        assert REFRESH in r.data
        assert line in text_of(r)


PAGES_STOP = "The pages stop for a few seconds while they are replaced: open this page again."


def test_installing_warns_that_the_pages_stop(client, card):
    newer(card, fetch="installing")
    assert PAGES_STOP in text_of(client.get("/update"))
    for word in ("downloading", "checking", "restarting"):
        newer(card, fetch=word)
        assert PAGES_STOP not in text_of(client.get("/update"))


def test_restarting(client, card):
    newer(card, fetch="restarting")
    r = client.get("/update")
    assert REFRESH in r.data
    assert "The card is restarting with 1.4. Open this page again in a minute." in text_of(r)
    assert starts(page(r)) == []
    assert card.named("update_check") == []


def test_restarting_with_nothing_looked_up(client, card):
    # A resume at boot: nothing has been looked up since the start.
    u(card, latest="", tag="", newer=False, fetch="restarting")
    text = text_of(client.get("/update"))
    assert "The card is restarting. Open this page again in a minute." in text
    assert "restarting with" not in text


def test_done_shows_the_new_version_and_no_refresh(client, card):
    u(card, version="1.4", latest="1.4", fetch="done")
    r = client.get("/update")
    assert REFRESH not in r.data
    assert kv(page(r), "This card") == "1.4"


def test_a_cut_short_update_is_said(client, card):
    newer(card, pending=True)
    text = text_of(client.get("/update"))
    assert "An update was cut short. It is finished at the next start, or when you press Update." in text


def test_the_release_notes_are_not_shown(client, card):
    # Sardar's call: the release page's text (the whole pull request) is
    # too long for the page; the release page is linked where it matters.
    newer(card, notes="Fixes things.\n<script>alert(1)</script>")
    text = page(client.get("/update"))
    assert "Fixes things." not in text and "alert(1)" not in text
    assert 'class="notes"' not in text


def test_opening_looks_a_stale_answer_up_once(client, card):
    u(card, latest_age=None, latest="")
    client.get("/update")
    assert card.named("update_check") == [("update_check",)]


def test_check_again_runs_the_check(client, card):
    r = client.post("/update/check")
    assert r.status_code == 200
    assert card.named("update_check") == [("update_check",)]


def test_a_foreign_origin_is_refused(client, card):
    newer(card)
    for path in ("/update/start", "/update/check"):
        r = client.post(path, data={"confirm": "yes"}, headers={"Origin": "http://evil.example"})
        assert r.status_code == 403
    assert card.named("update_start") == []
    assert card.named("update_check") == []


def test_get_of_a_button_address_goes_back_to_the_page(client):
    r = client.get("/update/start")
    assert r.status_code == 303
    assert r.headers["Location"].endswith("/update")
