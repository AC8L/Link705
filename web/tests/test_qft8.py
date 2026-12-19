"""The qFT8 page: what is installed, the latest release, Install, Update and
Go back."""
import html
import re

import pytest

from link705web.card import TIMED_OUT, Result

REFRESH = b'http-equiv="refresh"'
NEWER = ('qFT8 %s is newer than the version this card was tested with (%s). If the bridge '
         'misbehaves after the update, come back here and press "Go back".')
NOT_PART = ("qFT8 is not part of this card's software. The card downloads it from qFT8's own "
            "release page when you press the button, and checks the download before it is used.")


def page(r):
    return r.get_data(as_text=True)


def text_of(r):
    """The page as text: tags left in, entities undone."""
    return html.unescape(page(r))


def q(card, **kw):
    card.state_value["qft8"].update(**kw)


def forms(text):
    """(action, button text, disabled) for each form with a button."""
    out = []
    for f in re.findall(r'<form method="post" action="([^"]*)"[^>]*>(.*?)</form>', text, re.S):
        for attrs, label in re.findall(r'<button([^>]*)>(.*?)</button>', f[1], re.S):
            out.append((f[0], label.strip(), "disabled" in attrs))
    return out


def kv(text, name):
    """The value of one line of the box, its tags removed."""
    m = re.search(r'<div class="kv"><span>%s</span>(.*?)</div>' % re.escape(name), text, re.S)
    assert m, name
    return " ".join(re.sub(r"<[^>]+>", " ", m.group(1)).split())


def main_buttons(text):
    return [f for f in forms(text) if f[0] in ("/qft8/fetch", "/qft8/back")]


# The page

def test_the_page_and_its_tab(client, card):
    r = client.get("/qft8")
    assert r.status_code == 200
    text = page(r)
    assert 'aria-current="page">qFT8<' in text
    for tab in ("Main", "Wi-Fi", "qFT8"):
        assert ">%s<" % tab in text
    assert ">Initialize<" not in text and 'href="/initialize"' not in text
    assert "qFT8 on this card" in text
    assert kv(text, "Installed") == "3.39"
    assert kv(text, "Latest available").startswith("3.39")
    assert kv(text, "Tested with this card") == "3.39"
    assert NOT_PART in text_of(r)
    assert ("/qft8/check", "Check again", False) in forms(text)
    assert REFRESH not in r.data
    assert card.named("qft8_check") == []


def test_not_installed_offers_install(client, card):
    q(card, installed=False, version="", fetch="")
    text = page(client.get("/qft8"))
    assert kv(text, "Installed") == "not installed"
    assert main_buttons(text) == [("/qft8/fetch", "Install", False)]


def test_installed_with_a_newer_release_offers_update(client, card):
    q(card, latest="3.40")
    text = page(client.get("/qft8"))
    assert main_buttons(text) == [("/qft8/fetch", "Update to 3.40", False)]
    assert "up to date" not in text


def test_up_to_date_has_no_button(client, card):
    text = page(client.get("/qft8"))
    assert main_buttons(text) == []
    assert "qFT8 is up to date." in text


def test_latest_unknown_offers_a_disabled_update(client, card):
    q(card, latest="", latest_age=30)
    text = page(client.get("/qft8"))
    assert main_buttons(text) == [("/qft8/fetch", "Update", True)]
    assert "Look the latest version up first." in text
    assert kv(text, "Latest available") == ("could not be looked up: is the card on a network "
                                            "with internet? Check again")


def test_installed_with_an_unknown_version(client, card):
    q(card, version="", latest="3.40")
    text = page(client.get("/qft8"))
    assert kv(text, "Installed") == "installed (version unknown)"
    assert main_buttons(text) == [("/qft8/fetch", "Update to 3.40", False)]


@pytest.mark.parametrize("age, words", [
    (0, "just now"), (59, "just now"), (60, "1 minute ago"), (119, "1 minute ago"),
    (300, "5 minutes ago"), (3599, "59 minutes ago"), (3600, "1 hour ago"), (7300, "2 hours ago"),
])
def test_when_the_latest_was_looked_up(client, card, age, words):
    q(card, latest="3.39", latest_age=age)
    assert words in kv(page(client.get("/qft8")), "Latest available")


@pytest.mark.parametrize("latest, tested, shown", [
    ("3.40", "3.39", True), ("3.100", "3.39", True), ("4.0", "3.39", True),
    ("3.39.1", "3.39", True), ("3.39", "3.39", False), ("3.38", "3.39", False),
    ("3.40", "", False),
])
def test_the_note_for_a_release_newer_than_the_tested_one(client, card, latest, tested, shown):
    q(card, latest=latest, tested=tested, version="3.38")
    assert (NEWER % (latest, tested) in text_of(client.get("/qft8"))) is shown


def test_go_back_only_with_an_earlier_version(client, card):
    assert "Go back to" not in page(client.get("/qft8"))
    q(card, previous="3.38")
    text = page(client.get("/qft8"))
    assert ("/qft8/back", "Go back to 3.38", False) in forms(text)


@pytest.mark.parametrize("word, line", [
    ("downloading", "Downloading qFT8 3.40…"),
    ("checking", "Checking the download…"),
    ("installing", "Installing qFT8…"),
    ("removing", "Removing qFT8…"),
])
def test_in_progress_has_no_buttons_and_refreshes_every_3_seconds(client, card, word, line):
    q(card, fetch=word, latest="3.40", previous="3.38")
    r = client.get("/qft8")
    text = page(r)
    assert '<p class="notice wait">%s</p>' % line in text
    assert "<button" not in text and "<form" not in text
    assert b'content="3; url=/qft8"' in r.data
    assert b'content="5; url=/qft8"' not in r.data
    assert card.named("qft8_check") == []


def test_downloading_without_a_latest_version_says_so_plainly(client, card):
    q(card, fetch="downloading", latest="")
    assert '<p class="notice wait">Downloading qFT8…</p>' in page(client.get("/qft8"))


def bars(text):
    """Each progress element's attributes as written, and the text beside it."""
    return re.findall(r'<progress([^>]*)></progress>(?:<span>([^<]*)</span>)?', text)


MB = 1000 * 1000


@pytest.mark.parametrize("done, total, attrs, said", [
    (42 * MB + 999999, 101 * MB + 1, ' max="101000001" value="42999999"', "42 of 101 MB"),
    (0, 101 * MB, ' max="101000000" value="0"', "0 of 101 MB"),
    (101 * MB, 101 * MB, ' max="101000000" value="101000000"', "101 of 101 MB"),
    (42 * MB + 5, None, "", "42 MB so far"),
    (42 * MB, 41 * MB, "", "42 MB so far"),            # above the total: drawn as unknown
    (None, 101 * MB, "", ""),                          # nothing downloaded yet
    (None, None, "", ""),
    (42 * MB, 0, "", "42 MB so far"),
    (True, 101 * MB, "", ""), (-1, 101 * MB, "", ""), ("42", 101 * MB, "", ""),
    (42 * MB, "101", "", "42 MB so far"),
])
def test_the_bar_while_downloading(client, card, done, total, attrs, said):
    q(card, fetch="downloading", latest="3.40", fetch_bytes=done, fetch_total=total)
    text = page(client.get("/qft8"))
    assert bars(text) == [(attrs, said)]
    assert text.index("Downloading qFT8 3.40…") < text.index("<progress")
    assert "style=" not in text


@pytest.mark.parametrize("word", ["checking", "installing", "removing"])
def test_the_bar_is_busy_while_checking_installing_or_removing(client, card, word):
    q(card, fetch=word, fetch_bytes=42 * MB, fetch_total=101 * MB)
    text = page(client.get("/qft8"))
    assert bars(text) == [("", "")]
    assert " MB" not in text


def test_no_bar_when_nothing_is_in_progress(client, card):
    q(card, fetch_bytes=42 * MB, fetch_total=101 * MB)
    assert "<progress" not in page(client.get("/qft8"))


def test_a_removal_does_not_say_how_long_or_that_the_bridge_is_off(client, card):
    q(card, fetch="removing")
    text = page(client.get("/qft8"))
    assert "Removing qFT8…" in text
    assert "This takes a few minutes." not in text
    assert "The bridge is off until it is done." not in text


@pytest.mark.parametrize("installed", [False, True])
def test_in_progress_says_how_long_and_that_the_bridge_is_off(client, card, installed):
    q(card, fetch="downloading", installed=installed, version="3.39" if installed else "")
    text = page(client.get("/qft8"))
    assert "This takes a few minutes." in text
    assert "five minutes" not in text
    assert ("The bridge is off until it is done." in text) is installed
    assert text.index("Downloading qFT8") < text.index("This takes a few minutes.")


def test_the_latest_still_on_the_card_offers_only_go_back(client, card):
    # After a Go back from 3.40: 3.39 in use, 3.40 kept, and 3.40 the latest.
    q(card, version="3.39", previous="3.40", latest="3.40")
    text = page(client.get("/qft8"))
    assert main_buttons(text) == [("/qft8/back", "Go back to 3.40", False)]
    assert "qFT8 3.40 is still on the card." in text
    assert text.index("qFT8 3.40 is still on the card.") < text.index('action="/qft8/back"')
    for data in ({}, {"confirm": "yes"}):
        r = client.post("/qft8/fetch", data=data)
        assert r.status_code == 400
        assert 'qFT8 3.40 is still on the card: press "Go back to 3.40".' in text_of(r)
    assert card.named("qft8_fetch") == []


def test_a_failure_is_shown_escaped_above_the_button(client, card):
    q(card, fetch="failed", fetch_reason="<script>alert(1)</script> did not work", latest="3.40")
    text = page(client.get("/qft8"))
    assert "The last install failed: &lt;script&gt;alert(1)&lt;/script&gt; did not work" in text
    assert "<script>" not in text
    assert text.index("The last install failed") < text.index('action="/qft8/fetch"')


def test_a_hostile_version_in_the_state_is_only_text(client, card):
    bad = '<b onmouseover="x">3.40</b>'
    q(card, latest=bad, version="3.39", tested=bad, previous=bad)
    text = page(client.get("/qft8"))
    assert "<b " not in text
    assert "&lt;b onmouseover=&#34;x&#34;&gt;3.40&lt;/b&gt;" in text
    assert not re.search(r'(href|action|src|style)="[^"]*3\.40', text)


# The lookup when the page is opened

@pytest.mark.parametrize("latest, age, looks", [
    ("3.39", None, True),
    ("", None, True),
    ("", 61, True),
    ("3.39", 901, True),
    ("", 60, False),
    ("3.39", 900, False),
    ("3.39", 0, False),
])
def test_the_latest_is_looked_up_when_missing_or_old(client, card, latest, age, looks):
    q(card, latest=latest, latest_age=age)

    def checked():
        card.calls.append(("qft8_check",))
        card.state_value["qft8"].update(latest="3.40", latest_age=0)
        return Result(True, "3.40\n", "")
    card.qft8_check = checked
    text = page(client.get("/qft8"))
    assert (card.named("qft8_check") == [("qft8_check",)]) is looks
    if looks:
        assert card.calls[-1] == ("state", False)
        assert main_buttons(text) == [("/qft8/fetch", "Update to 3.40", False)]


def test_no_lookup_while_busy(client, card):
    q(card, latest="", latest_age=None, fetch="downloading")
    client.get("/qft8")
    assert card.named("qft8_check") == []


def test_a_failed_lookup_on_open_still_draws_the_page(client, card):
    q(card, latest="", latest_age=None)
    card.results["qft8_check"] = Result(False, "", "qft8-fetch: the latest qFT8 version could not be looked up")
    r = client.get("/qft8")
    assert r.status_code == 200
    assert card.named("qft8_check") == [("qft8_check",)]


# Check again

def test_check_again(client, card):
    def checked():
        card.calls.append(("qft8_check",))
        card.state_value["qft8"].update(latest="3.40", latest_age=0)
        return Result(True, "3.40\n", "")
    card.qft8_check = checked
    r = client.post("/qft8/check")
    assert r.status_code == 200
    assert card.named("qft8_check") == [("qft8_check",)]
    assert card.calls[-1] == ("state", False)
    assert "Update to 3.40" in page(r)


def test_check_again_that_fails_says_why(client, card):
    card.results["qft8_check"] = Result(
        False, "", "qft8-fetch: the latest qFT8 version could not be looked up: is there internet?\n")
    r = client.post("/qft8/check")
    assert r.status_code == 200
    assert "the latest qFT8 version could not be looked up: is there internet?" in page(r)
    assert 'aria-current="page">qFT8<' in page(r)


@pytest.mark.parametrize("latest", ["3.39", "3.40", ""])
def test_not_unpacked_offers_finish_installing(client, card, latest):
    # A power cut during an update's first run: installed, never unpacked.
    q(card, unpacked=False, latest=latest)
    r = client.get("/qft8")
    text = page(r)
    assert "qFT8 3.39 has not finished installing." in text
    assert main_buttons(text) == [("/qft8/fetch", "Finish installing", False)]
    assert "up to date" not in text and "Update" not in text.replace(">Update</a>", "")
    assert REFRESH not in r.data


def test_finish_installing_needs_no_confirm(client, card):
    q(card, unpacked=False)
    r = client.post("/qft8/fetch")
    assert r.status_code == 200
    assert card.named("qft8_fetch") == [("qft8_fetch",)]
    assert 'aria-current="page">qFT8<' in page(r)
    assert 'name="confirm"' not in page(r)


def test_a_state_without_unpacked_counts_as_unpacked(client, card):
    del card.state_value["qft8"]["unpacked"]
    text = page(client.get("/qft8"))
    assert "has not finished installing" not in text
    assert "qFT8 is up to date." in text


# Install and Update

def test_install_needs_no_confirm(client, card):
    q(card, installed=False, version="", latest="3.40")

    def started():
        card.calls.append(("qft8_fetch",))
        card.state_value["qft8"]["fetch"] = "downloading"
        return Result(True, "", "")
    card.qft8_fetch = started
    r = client.post("/qft8/fetch")
    assert r.status_code == 200
    assert card.named("qft8_fetch") == [("qft8_fetch",)]
    assert card.calls[-1] == ("state", False)
    assert 'aria-current="page">qFT8<' in page(r)
    assert "Downloading qFT8 3.40…" in page(r)
    assert b'content="3; url=/qft8"' in r.data


def test_update_asks_first(client, card):
    q(card, latest="3.40")
    r = client.post("/qft8/fetch")
    assert r.status_code == 200
    text = text_of(r)
    assert "Update qFT8 to 3.40?" in text
    assert ("The bridge is switched off while the new version is downloaded and installed, a "
            "few minutes, and comes back by itself. The bridge password stays the same.") in text
    assert "five minutes" not in text
    assert 'name="confirm" value="yes"' in text
    assert re.search(r'<button class="btn">Update</button>', text)
    assert 'href="/qft8"' in text
    assert card.named("qft8_fetch") == []
    r = client.post("/qft8/fetch", data={"confirm": "yes"})
    assert r.status_code == 200
    assert card.named("qft8_fetch") == [("qft8_fetch",)]
    assert 'aria-current="page">qFT8<' in page(r)


@pytest.mark.parametrize("latest, words", [("3.39", "qFT8 is up to date."),
                                           ("", "Look the latest version up first.")])
def test_update_refused(client, card, latest, words):
    q(card, latest=latest)
    for data in ({}, {"confirm": "yes"}):
        r = client.post("/qft8/fetch", data=data)
        assert r.status_code == 400
        assert words in page(r)
    assert card.named("qft8_fetch") == []


def test_a_fetch_that_could_not_be_started_says_why(client, card):
    q(card, installed=False, version="")
    card.results["qft8_fetch"] = Result(False, "", "Failed to start link705-qft8-fetch.service\n")
    r = client.post("/qft8/fetch")
    assert "Failed to start link705-qft8-fetch.service" in page(r)
    card.results["qft8_fetch"] = TIMED_OUT
    assert "still working on it" in page(client.post("/qft8/fetch"))


# Go back

def test_go_back_asks_first(client, card):
    q(card, version="3.40", latest="3.40", previous="3.39")
    r = client.post("/qft8/back")
    assert r.status_code == 200
    text = text_of(r)
    assert "Go back to qFT8 3.39?" in text
    assert ("The bridge is stopped for about a minute and started again. "
            "The bridge password stays the same.") in text
    assert re.search(r'<button class="btn">Go back</button>', text)
    assert card.named("qft8_back") == []

    def went_back():
        card.calls.append(("qft8_back",))
        card.state_value["qft8"].update(version="3.39", previous="3.40")
        return Result(True, "3.39\n", "")
    card.qft8_back = went_back
    r = client.post("/qft8/back", data={"confirm": "yes"})
    assert r.status_code == 200
    assert card.named("qft8_back") == [("qft8_back",)]
    assert card.calls[-1] == ("state", False)
    assert kv(page(r), "Installed") == "3.39"


def test_go_back_that_fails_says_why(client, card):
    q(card, version="3.40", latest="3.40", previous="3.39")
    card.results["qft8_back"] = Result(False, "", "qft8-fetch: qFT8 3.39 did not start, so the card stays on qFT8 3.40\n")
    r = client.post("/qft8/back", data={"confirm": "yes"})
    assert r.status_code == 200
    assert "qFT8 3.39 did not start, so the card stays on qFT8 3.40" in page(r)


def test_go_back_refused_without_an_earlier_version(client, card):
    for data in ({}, {"confirm": "yes"}):
        r = client.post("/qft8/back", data=data)
        assert r.status_code == 400
        assert "There is no earlier version on the card." in page(r)
    assert card.named("qft8_back") == []


# Remove

REMOVE_TEXT = ("The bridge is switched off and qFT8 is deleted. The bridge password and your settings "
               "are kept, so installing it again needs nothing new on the clients.")


@pytest.mark.parametrize("state", [{}, {"latest": "3.40"}, {"previous": "3.38"}, {"unpacked": False}])
def test_remove_is_offered_below_the_other_buttons_when_installed(client, card, state):
    q(card, **state)
    text = page(client.get("/qft8"))
    assert ("/qft8/remove", "Remove qFT8", False) in forms(text)
    others = [text.index('action="%s"' % a) for a in ("/qft8/fetch", "/qft8/back")
              if 'action="%s"' % a in text]
    assert all(i < text.index('action="/qft8/remove"') for i in others)


def test_a_half_installed_qft8_offers_remove(client, card):
    # the program there, its first run never made the password: not installed, but present
    q(card, installed=False, version="", present=True)
    assert ("/qft8/remove", "Remove qFT8", False) in forms(page(client.get("/qft8")))


@pytest.mark.parametrize("state", [{"installed": False, "version": "", "present": False},
                                   {"fetch": "downloading"}, {"fetch": "removing"}])
def test_no_remove_when_nothing_is_there_or_busy(client, card, state):
    q(card, **state)
    assert 'action="/qft8/remove"' not in page(client.get("/qft8"))


def test_remove_asks_first(client, card):
    r = client.post("/qft8/remove")
    assert r.status_code == 200
    text = text_of(r)
    assert "<h2>Remove qFT8 from the card?</h2>" in text
    assert REMOVE_TEXT in text
    assert re.search(r'<button class="btn">Remove</button>', text)
    assert 'name="confirm" value="yes"' in text
    assert 'href="/qft8"' in text and 'aria-current="page">qFT8<' in text
    assert card.named("qft8_remove") == []


def test_remove_starts_the_removal_and_goes_to_the_page_with_the_bar(client, card):
    def started():
        card.calls.append(("qft8_remove",))
        card.state_value["qft8"].update(fetch="removing")
        return Result(True, "", "")
    card.qft8_remove = started
    r = client.post("/qft8/remove", data={"confirm": "yes"})
    assert r.status_code == 303
    assert r.headers["Location"].endswith("/qft8")
    assert card.named("qft8_remove") == [("qft8_remove",)]
    r = client.get("/qft8")
    text = page(r)
    assert '<p class="notice wait">Removing qFT8…</p>' in text
    assert bars(text) == [("", "")]
    assert b'content="3; url=/qft8"' in r.data
    card.state_value["qft8"].update(installed=False, version="", fetch="done", present=False)
    text = page(client.get("/qft8"))
    assert kv(text, "Installed") == "not installed"
    assert main_buttons(text) == [("/qft8/fetch", "Install", False)]
    assert 'action="/qft8/remove"' not in text


def test_a_remove_that_fails_says_why(client, card):
    card.results["qft8_remove"] = Result(False, "", "qft8-fetch: could not remove /opt/qft8/qFT8-v3.39-linux-arm64\n")
    r = client.post("/qft8/remove", data={"confirm": "yes"})
    assert r.status_code == 200
    assert "could not remove /opt/qft8/qFT8-v3.39-linux-arm64" in page(r)
    card.results["qft8_remove"] = TIMED_OUT
    assert "still working on it" in page(client.post("/qft8/remove", data={"confirm": "yes"}))


def test_remove_refused_when_nothing_is_there(client, card):
    q(card, installed=False, version="", fetch="", present=False)
    for data in ({}, {"confirm": "yes"}):
        r = client.post("/qft8/remove", data=data)
        assert r.status_code == 400
        assert "qFT8 is not installed." in page(r)
    assert card.named("qft8_remove") == []


@pytest.mark.parametrize("word", ["downloading", "checking", "installing", "removing"])
def test_remove_refused_while_busy(client, card, word):
    q(card, fetch=word)
    for data in ({}, {"confirm": "yes"}):
        r = client.post("/qft8/remove", data=data)
        assert r.status_code == 400
        assert "Wait until it is done." in page(r)
    assert card.named("qft8_remove") == []


def test_a_half_installed_qft8_can_be_removed(client, card):
    q(card, installed=False, version="", present=True)
    assert "Remove qFT8 from the card?" in page(client.post("/qft8/remove"))
    assert client.post("/qft8/remove", data={"confirm": "yes"}).status_code == 303
    assert card.named("qft8_remove") == [("qft8_remove",)]


@pytest.mark.parametrize("reason, said", [
    ("removing qFT8: could not remove /opt/qft8/x", "Removing qFT8 failed: could not remove /opt/qft8/x"),
    ("the download failed", "The last install failed: the download failed"),
])
def test_a_failed_removal_says_so(client, card, reason, said):
    q(card, fetch="failed", fetch_reason=reason)
    text = text_of(client.get("/qft8"))
    assert '<p class="notice error">%s</p>' % said in text
    assert "failed: removing qFT8" not in text and "Removing qFT8 failed: removing" not in text
    if reason.startswith("removing"):
        assert "The last install failed" not in text


# The guard

@pytest.mark.parametrize("path", ["/qft8/check", "/qft8/fetch", "/qft8/back", "/qft8/remove"])
def test_the_new_changes_are_guarded(client, card, path):
    q(card, installed=False, version="", previous="3.38")
    r = client.post(path, data={"confirm": "yes"}, headers={"Origin": "http://evil.example"})
    assert r.status_code == 403
    h = {"Host": "evil.example", "Origin": "http://evil.example"}
    r = client.post(path, data={"confirm": "yes"}, headers=h)
    assert r.status_code == 403
    assert (card.named("qft8_check") == card.named("qft8_fetch") == card.named("qft8_back")
            == card.named("qft8_remove") == [])
    r = client.get(path)
    assert r.status_code == 303  # back to its page, no change
    assert r.headers["Location"].endswith("/qft8")


def test_no_scripts_and_no_outside_resources(client, card):
    q(card, latest="3.40", previous="3.38", tested="3.39")
    text = page(client.get("/qft8"))
    assert "<script" not in text
    assert "style=" not in text
    assert not re.search(r'(src|href)="(https?:)?//', text)


def test_the_initialize_tab_is_there_once_the_emulator_is_built(make_client):
    text = page(make_client(emulator_ready=True).get("/qft8"))   # the page you are on keeps its tab
    for tab in ("Main", "Wi-Fi", "Initialize", "qFT8"):
        assert ">%s<" % tab in text
    assert text.index(">Wi-Fi<") < text.index(">Initialize<") < text.index(">qFT8<")


FIRST = "qFT8 %s is newer than the version this card was tested with (%s)."
SECOND = 'If the bridge misbehaves after the update, come back here and press "Go back".'


@pytest.mark.parametrize("state, go_back", [
    ({"installed": False, "version": "", "present": False}, False),       # not installed: Install
    ({"version": "3.40", "previous": ""}, False),                          # up to date, nothing kept
    ({"version": "3.39", "previous": ""}, True),                           # an update on offer keeps 3.39
    ({"version": "3.40", "previous": "3.39"}, True),                       # Go back is on the page
])
def test_the_note_names_go_back_only_when_there_is_one(client, card, state, go_back):
    q(card, latest="3.40", tested="3.39", **state)
    text = text_of(client.get("/qft8"))
    assert FIRST % ("3.40", "3.39") in text
    assert (SECOND in text) is go_back
