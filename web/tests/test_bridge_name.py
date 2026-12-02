"""The bridge's name on the Main page: the form in the box of what to enter
in qFT8, POST /bridge-name, and Card.bridge_name, which gives the
bridge-name helper the name on standard input."""
import html
import re

import pytest

from link705web.card import TIMED_OUT, Card, Result

RULE = "bridge-name: a name is 1 to 32 letters, digits or - and starts and ends with a letter or a digit"


def page(r):
    return r.get_data(as_text=True)


def name_form(text):
    m = re.search(r'<form method="post" action="/bridge-name" class="row">(.*?)</form>\s*<p class="note">(.*?)</p>',
                  text, re.S)
    assert m, "no Set name form with its note"
    return m.group(1), m.group(2)


def field(form):
    m = re.search(r'<input type="text" name="name"[^>]*>', form)
    assert m, "no name field"
    return m.group(0)


def test_the_form_with_a_name_set(client, card):
    form, note = name_form(page(client.get("/")))
    f = field(form)
    assert 'value="TX-500MP"' in f
    assert 'placeholder="qFT8-bridge-3517"' in f
    for attr in ('maxlength="32"', 'autocapitalize="off"', 'autocomplete="off"', 'spellcheck="false"'):
        assert attr in f
    assert "disabled" not in form
    assert re.search(r'<label class="field">Bridge name\s*<input', form)
    assert '<button class="btn small plain">Set name</button>' in form
    assert note == ("1 to 32 letters, digits or -. Leave it empty for the card's own name "
                    "(qFT8-bridge-3517). The bridge restarts, and in qFT8 the bridge is then found "
                    "under its new name. The card's address changes with it: &lt;name&gt;.local.")
    assert "phone" not in note


def test_the_form_without_a_name_set(client, card):
    card.state_value["bridge"].update(name="qFT8-bridge-3517", name_set=False)
    text = page(client.get("/"))
    assert re.search(r'<div class="kv"><span>Bridge name</span><span>qFT8-bridge-3517</span></div>', text)
    f = field(name_form(text)[0])
    assert 'value=""' in f
    assert 'placeholder="qFT8-bridge-3517"' in f


def test_the_form_is_there_without_qft8(client, card):
    card.state_value["qft8"].update(installed=False, present=False, version="")
    form, _ = name_form(page(client.get("/")))
    f = field(form)
    assert 'value="TX-500MP"' in f and "disabled" not in form


def test_the_form_comes_after_the_password_forms(client):
    text = page(client.get("/"))
    assert text.index('action="/bridge-name"') > text.index('name="password"')


@pytest.mark.parametrize("name", [
    "a" * 33, "-start", ".start", "_start", "a_b", "a.b", "-ab", "ab-", "end.", "Shack_2", "Shack radio", "name!", "tx/500", "é-bridge", "naïve",
    "two\nlines", "tab\there", " lead", "trail ", "x\r",
])
def test_a_name_against_the_rule_is_refused_and_no_helper_runs(client, card, name):
    r = client.post("/bridge-name", data={"name": name})
    assert r.status_code == 400
    text = page(r)
    assert html.escape(RULE) in text
    assert card.named("bridge_name") == []
    # The typed text is kept in the field, escaped.
    assert 'value="%s"' % html.escape(name, quote=True) in field(name_form(text)[0])


def test_typed_text_is_escaped_in_the_field(client, card):
    r = client.post("/bridge-name", data={"name": '"><script>x</script>'})
    assert r.status_code == 400
    text = page(r)
    assert "<script>x" not in text
    assert 'value="&#34;&gt;&lt;script&gt;x&lt;/script&gt;"' in field(name_form(text)[0])


@pytest.mark.parametrize("name", ["TX-500MP", "a", "A-1", "9", "a--b", "A" * 32, "qFT8-bridge-0001"])
def test_a_good_name_goes_to_the_helper_and_back_to_main(client, card, name):
    r = client.post("/bridge-name", data={"name": name})
    assert r.status_code == 303
    assert r.headers["Location"].endswith("/") and not r.headers["Location"].endswith("//")
    assert card.named("bridge_name") == [("bridge_name", name)]


def test_the_empty_name_goes_back_to_the_cards_own(client, card):
    r = client.post("/bridge-name", data={"name": ""})
    assert r.status_code == 303
    assert card.named("bridge_name") == [("bridge_name", "")]


def test_a_missing_field_is_refused_and_no_helper_runs(client, card):
    # Only a field that is there and empty means the card's own name.
    r = client.post("/bridge-name", data={})
    assert r.status_code == 400
    assert html.escape(RULE) in page(r)
    assert card.named("bridge_name") == []


def test_a_foreign_origin_is_refused(client, card):
    r = client.post("/bridge-name", data={"name": "Evil"}, headers={"Origin": "http://evil.example"})
    assert r.status_code == 403
    assert card.named("bridge_name") == []


def test_get_goes_back_to_main(client, card):
    for method in (client.get, lambda p: client.open("HEAD", p)):
        r = method("/bridge-name")
        assert r.status_code == 303
        assert r.headers["Location"].endswith("/")
    assert card.named("bridge_name") == []


def test_the_helpers_failure_is_shown(client, card):
    card.results["bridge_name"] = Result(False, "", "bridge-name: another action is in progress; try again in a moment\n")
    r = client.post("/bridge-name", data={"name": "Shack"})
    text = page(r)
    assert '<p class="notice error">bridge-name: another action is in progress; try again in a moment</p>' in text
    assert card.named("bridge_name") == [("bridge_name", "Shack")]
    # The state is read again: the name may have been saved before a failure.
    assert card.calls[-1] == ("state", True)


def test_the_helpers_time_out_is_shown(client, card):
    card.results["bridge_name"] = TIMED_OUT
    text = page(client.post("/bridge-name", data={"name": "Shack"}))
    assert "The card is still working on it" in text


# Card.bridge_name, with a stand-in helper and no sudo.

def test_card_gives_the_name_on_standard_input_only(tmp_path):
    lib = tmp_path / "lib"
    lib.mkdir()
    h = lib / "bridge-name"
    h.write_text('#!/bin/sh\nfor a in "$@"; do printf "%%s|" "$a"; done > "%s/args"\ncat > "%s/stdin"\necho changed\n'
                 % (tmp_path, tmp_path))
    h.chmod(0o755)
    card = Card(helper_dir=str(lib), sudo=())
    assert card.bridge_name("Shack-2") == Result(True, "changed\n", "")
    assert (tmp_path / "args").read_text() == "set|"
    assert (tmp_path / "stdin").read_text() == "Shack-2\n"
    assert card.bridge_name("").ok
    assert (tmp_path / "stdin").read_text() == "\n"
    # A name of two lines never reaches the helper.
    (tmp_path / "args").unlink()
    assert not card.bridge_name("a\nb").ok
    assert not (tmp_path / "args").exists()


def test_card_bridge_name_is_run_through_sudo_with_set_only(monkeypatch):
    seen = []
    card = Card()
    monkeypatch.setattr(card, "_run", lambda name, *args, **kw: seen.append((name, args, kw)) or Result(True, "", ""))
    card.bridge_name("Shack")
    assert seen == [("bridge-name", ("set",), {"lines": ["Shack"]})]
