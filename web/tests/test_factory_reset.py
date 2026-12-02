"""The factory reset on the Main page: its button, its confirmation with the
typed word, the helper run with RESET, and the answer before the card
restarts."""
import html
import re
from pathlib import Path

import pytest

from link705web.card import TIMED_OUT, Result

CSS = (Path(__file__).resolve().parent.parent / "link705web" / "static" / "style.css").read_text()

TITLE = "Reset the card to its factory state?"
TEXT = ('This deletes qFT8, the bridge password, every saved Wi-Fi network, the sound levels and all '
        'settings. The card then restarts as its own network "Link-705" with the password "abcdefgh", '
        "as a freshly made card does. It cannot be undone.")
HINT = "Type RESET, in capital letters, to confirm."
RESETTING = ('In about a minute it comes up as its own network "Link-705" with the password "abcdefgh". '
             "Join it and open http://10.42.0.1.")
BUSY = "factory-reset: another action is in progress; try again in a moment\n"


def page(r):
    return r.get_data(as_text=True)


def text_of(r):
    return html.unescape(page(r))


def is_confirm(text):
    assert "<h2>%s</h2>" % TITLE in text
    assert "<p>%s</p>" % TEXT in text
    form = re.search(r'<form method="post" action="/factory-reset"[^>]*>(.*?)</form>', text, re.S).group(1)
    label = re.search(r'<label class="field">(.*?)</label>', form, re.S).group(1)
    assert label.split("<input")[0].strip() == "Type RESET to confirm"
    field = re.search(r'<input ([^>]*)>', label).group(1)
    for attr in ('type="text"', 'name="word"', 'autocapitalize="characters"', 'autocomplete="off"'):
        assert attr in field, attr
    assert 'value=' not in field
    assert '<input type="hidden" name="confirm" value="yes">' in form
    assert re.search(r'<button class="btn danger">Reset the card</button>', form)
    assert re.search(r'<a class="btn plain" href="/">Cancel</a>', form)
    assert 'aria-current="page">Main<' in text
    return True


def test_the_button_leads_to_its_own_confirm_page(client, card):
    r = client.post("/factory-reset")
    assert r.status_code == 200
    text = text_of(r)
    assert is_confirm(text)
    assert HINT not in text
    assert card.named("factory_reset") == []


def test_reset_with_the_word_runs_the_helper_and_answers_before_the_restart(client, card):
    card.results["factory_reset"] = Result(True, "factory-reset: done; the card restarts as Link-705\n", "")
    r = client.post("/factory-reset", data={"confirm": "yes", "word": "RESET"})
    assert r.status_code == 200
    assert card.named("factory_reset") == [("factory_reset",)]
    text = text_of(r)
    assert "<h2>The card is resetting</h2>" in text
    assert "<p>%s</p>" % RESETTING in text


@pytest.mark.parametrize("data", [
    {"confirm": "yes", "word": "reset"}, {"confirm": "yes", "word": " RESET "},
    {"confirm": "yes", "word": "RESET "}, {"confirm": "yes", "word": "Reset"},
    {"confirm": "yes", "word": ""}, {"confirm": "yes"}, {"confirm": "yes", "word": "RESET\n"},
])
def test_any_other_word_asks_again(client, card, data):
    r = client.post("/factory-reset", data=data)
    assert r.status_code == 400
    text = text_of(r)
    assert is_confirm(text)
    assert '<p class="notice error">%s</p>' % HINT in text
    assert card.named("factory_reset") == []


def test_the_word_without_the_confirm_page_only_asks(client, card):
    r = client.post("/factory-reset", data={"word": "RESET"})
    assert r.status_code == 200
    assert is_confirm(text_of(r))
    assert card.named("factory_reset") == []


def test_another_action_in_progress_gives_the_main_page_with_its_message(client, card):
    card.results["factory_reset"] = Result(False, "", BUSY)
    r = client.post("/factory-reset", data={"confirm": "yes", "word": "RESET"})
    assert r.status_code == 200
    text = page(r)
    assert 'aria-current="page">Main<' in text and 'id="bridge"' in text
    assert "another action is in progress; try again in a moment" in text
    assert "The card is resetting" not in text


def test_a_step_that_failed_still_answers_that_the_card_restarts(client, card):
    card.results["factory_reset"] = Result(
        False, "factory-reset: qFT8 removed\n",
        "factory-reset: the factory copy x is missing\nfactory-reset: failed: the settings were not all put "
        "back as shipped\nfactory-reset: finished with 1 step failed; the card restarts\n")
    r = client.post("/factory-reset", data={"confirm": "yes", "word": "RESET"})
    assert r.status_code == 200
    text = text_of(r)
    assert "<h2>The card is resetting</h2>" in text
    assert RESETTING in text
    assert "finished with 1 step failed; the card restarts" in text


def test_a_reset_that_did_not_reach_the_restart_gives_the_main_page(client, card):
    card.results["factory_reset"] = Result(
        False, "", "factory-reset: the bridge could not be switched off; nothing was removed\n")
    text = page(client.post("/factory-reset", data={"confirm": "yes", "word": "RESET"}))
    assert 'id="bridge"' in text and "nothing was removed" in text
    card.results["factory_reset"] = TIMED_OUT
    text = page(client.post("/factory-reset", data={"confirm": "yes", "word": "RESET"}))
    assert 'id="bridge"' in text and "still working on it" in text


def test_the_reset_is_guarded(client, card):
    data = {"confirm": "yes", "word": "RESET"}
    assert client.post("/factory-reset", data=data, headers={"Origin": "http://evil.example"}).status_code == 403
    assert client.post("/factory-reset", data=data, headers={"Origin": None}).status_code == 403
    h = {"Host": "evil.example", "Origin": "http://evil.example"}
    assert client.post("/factory-reset", data=data, headers=h).status_code == 403
    assert card.named("factory_reset") == []


def test_a_get_goes_back_to_the_main_page(client, card):
    r = client.get("/factory-reset")
    assert r.status_code == 303
    assert r.headers["Location"].endswith("/")
    assert card.named("factory_reset") == []


def test_no_scripts_no_inline_style_on_the_confirm_page(client):
    text = page(client.post("/factory-reset"))
    assert "<script" not in text and "style=" not in text


def test_the_dangerous_button_is_red_on_white():
    rule = re.search(r'\.btn\.danger\s*\{([^}]*)\}', CSS)
    assert rule, "no .btn.danger rule"
    body = rule.group(1)
    assert re.search(r'(^|;)\s*color:\s*#a01010', body)
    assert re.search(r'border:\s*1px solid #a01010', body)
    assert re.search(r'background:\s*#fff\b', body)


def test_the_bar_takes_the_accent_colour():
    rule = re.search(r'(^|\n)progress\s*\{([^}]*)\}', CSS)
    assert rule, "no rule for progress"
    body = rule.group(2)
    assert re.search(r'width:\s*100%', body)
    assert re.search(r'height:\s*14px', body)
    assert re.search(r'accent-color:\s*#2a6fb5', body)
