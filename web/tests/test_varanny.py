"""Varanny on the pages: its row and switch on the Main page, the Varanny tab
(what it serves, where RadioMail connects, the callsign form, the found list
and Detect again) and the sudo rule the form needs."""
import html
import re
from pathlib import Path

import pytest

from link705web.card import TIMED_OUT, Refused, Result

QMX_PORT = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"
REPO = Path(__file__).resolve().parents[2]

OFF_LINE = "Varanny is Off · switch it on to use the radio from RadioMail"
NOTE = ("Only one holds the radio: switching the bridge, TCI or Varanny on switches the others off. "
        "All off = standby. The choice is kept across reboots.")
NO_PASSWORD = ("Varanny, the modem and rig control have no password: anyone on the same network can use "
               "the radio through them. The radio is chosen as for the TCI Server; a radio pinned on the "
               "TCI tab stays pinned.")
CALL_HELP = "The modem identifies with this callsign. Varanny starts once a callsign is saved."
DETECT_WARNING = "Opening a port can key a radio for a moment: use a dummy load the first time."


def page(r):
    return r.get_data(as_text=True)


def words(r):
    """The page's text as read: entities turned back."""
    return html.unescape(page(r))


def text_of(fragment):
    """A piece of a page as it reads: tags left out, spaces made single."""
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", fragment))).strip()


def row(text, mode_id):
    m = re.search(r'<tr class="mode" id="%s">.*?</tr>' % mode_id, text, re.S)
    assert m, mode_id
    return m.group(0)


def state_div(text):
    """The line under the row's name, as it reads."""
    m = re.search(r'<div class="state [a-z]+">.*?</div>', row(text, "varanny"), re.S)
    assert m
    return m.group(0)


def tab_labels(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="[^"]*"[^>]*>([^<]*)</a>', nav)


def entry(port, place, label, profile, how, detail=""):
    return {"port": port, "place": place, "label": label, "profile": profile, "how": how,
            "detail": detail}


FOUND = [   # the shapes tci/link705tci/detect.py writes
    entry("/dev/ttySC0", "radio A", "Digirig Zero · radio A", "tx500mp", "answered", "ID019; at 9600"),
    entry("/dev/ttySC1", "radio B", "Digirig Zero · radio B", "", "no answer"),
    entry(QMX_PORT, "usb", "QMX_Transceiver", "qmx", "usb-name"),
]


def varanny_on(card, mode="active", call="AC8L", serving="tx500mp", waiting="", found=True):
    """Varanny on, serving the TX-500MP on Radio A (serving=None: no radio)."""
    card.state_value["modes"]["varanny"] = mode
    v = card.state_value["varanny"]
    v.update(call=call, waiting=waiting)
    r = v["radio"]
    r.update(found=list(FOUND) if found else [], found_at=1766059440 if found else None)
    if serving == "tx500mp":
        r.update(model="tx500mp", cat_device="/dev/ttySC0", cat_baud=9600, chosen=True,
                 how="answered", place="radio A")
    elif serving == "qmx":
        r.update(model="qmx", cat_device=QMX_PORT, cat_baud=115200, chosen=True,
                 how="usb-name", place="usb")


# The Main page's row

def test_the_row_sits_under_the_tci_server(client):
    text = page(client.get("/"))
    assert text.index('id="tci"') < text.index('id="varanny"') < text.index('id="tailscale"')
    assert '<div class="name">Varanny</div>' in row(text, "varanny")


def test_the_row_off(client):
    text = page(client.get("/"))
    v = row(text, "varanny")
    assert text_of(state_div(text)) == OFF_LINE
    assert 'class="state off"' in v and 'class="status off"' in v
    assert '<input type="hidden" name="mode" value="varanny">' in v
    assert "disabled" not in v
    assert ">Varanny<" not in re.search(r'<nav class="tabs">.*?</nav>', text, re.S).group(0)


def test_the_row_running_names_the_radio_its_place_and_the_modem(client, card):
    varanny_on(card)
    text = page(client.get("/"))
    assert text_of(state_div(text)) == ("Varanny is On · Lab599 TX-500MP · Digirig Zero · Radio A · "
                                        "in RadioMail choose the modem TX-500MP HF")
    v = row(text, "varanny")
    assert 'class="state on"' in v and 'class="status running"' in v
    assert '<input type="hidden" name="mode" value="standby">' in v


def test_the_row_running_a_usb_radio(client, card):
    varanny_on(card, serving="qmx")
    assert text_of(state_div(page(client.get("/")))) == (
        "Varanny is On · QRP Labs QMX+ · USB · in RadioMail choose the modem TX-500MP HF")


def test_the_row_waiting_for_a_callsign_says_so_even_with_a_radio_found(client, card):
    varanny_on(card, call="", waiting="callsign")
    text = page(client.get("/"))
    assert text_of(state_div(text)) == "Varanny is On · enter your callsign on the Varanny tab"
    assert '<a href="/varanny">Varanny tab</a>' in state_div(text)
    assert "Lab599 TX-500MP" not in row(text, "varanny")


def test_the_row_waiting_for_a_radio(client, card):
    varanny_on(card, serving=None, waiting="radio")
    text = page(client.get("/"))
    assert text_of(state_div(text)) == "Varanny is On · no radio found · see the Varanny tab"
    assert '<a href="/varanny">Varanny tab</a>' in state_div(text)


def test_the_row_with_no_callsign_saved_says_the_callsign_line_before_varanny_run_says_so(client, card):
    varanny_on(card, call="", waiting="")
    assert text_of(state_div(page(client.get("/")))) == "Varanny is On · enter your callsign on the Varanny tab"


def test_the_row_failed_shows_its_reason_once(client, card):
    varanny_on(card, mode="failed")
    card.state_value["modes"]["varanny_error"] = "varanny-run: varanny ended"
    text = page(client.get("/"))
    v = row(text, "varanny")
    assert '<div class="state failed">Varanny has failed</div>' in v
    assert 'class="status failed"' in v
    assert '<div class="reason">varanny-run: varanny ended</div>' in v
    assert ">Try again<" in v and ">Switch off<" in v
    assert ("state", True) in card.calls


def test_the_row_on_a_card_without_varanny_is_greyed(client, card):
    card.state_value["varanny"]["installed"] = False
    text = page(client.get("/"))
    v = row(text, "varanny")
    assert text_of(state_div(text)) == "Varanny is not on this card: update the card"
    assert 'class="switch dis" disabled' in re.sub(r"\s+", " ", v)
    r = client.post("/mode", data={"mode": "varanny"})
    assert r.status_code == 400
    assert "Varanny is not on this card: update the card." in words(r)
    assert card.named("set_mode") == []


VARANNY_HINT = '<div class="hint">for RadioMail and other Winlink programs</div>'


@pytest.mark.parametrize("state", ["off", "on", "callsign", "radio", "failed", "not installed"])
def test_the_row_says_what_it_is_for_in_every_state(client, card, state):
    """Two rows are for RadioMail: the hint says which programs Varanny serves."""
    if state == "on":
        varanny_on(card)
    elif state == "callsign":
        varanny_on(card, call="", waiting="callsign")
    elif state == "radio":
        varanny_on(card, serving=None, waiting="radio")
    elif state == "failed":
        varanny_on(card, mode="failed")
    elif state == "not installed":
        card.state_value["varanny"]["installed"] = False
    v = row(page(client.get("/")), "varanny")
    assert v.count(VARANNY_HINT) == 1
    assert v.index(state_div(page(client.get("/")))) < v.index(VARANNY_HINT)


def test_the_emulators_row_keeps_its_hint(make_client):
    e = row(page(make_client(emulator_ready=True).get("/")), "emulator")
    assert '<div class="hint">for RadioMail</div>' in e
    assert VARANNY_HINT not in e


def test_the_note_under_the_switches(client):
    assert NOTE in words(client.get("/"))


def test_the_tci_and_bridge_rows_are_unchanged_by_varanny(client, card):
    before = page(client.get("/"))
    varanny_on(card)
    after = page(client.get("/"))
    for mode_id in ("bridge", "tci"):
        assert row(before, mode_id) == row(after, mode_id), mode_id


def test_the_head_line_says_varanny_is_on(client, card):
    varanny_on(card)
    head = html.unescape(re.search(r'<p class="sub">(.*?)</p>', page(client.get("/")), re.S).group(1))
    assert " · Varanny is On · " in head


# The switch

def test_switching_varanny_on_runs_set_mode_varanny(client, card):
    r = client.post("/mode", data={"mode": "varanny"})
    assert r.status_code == 200
    assert card.named("set_mode") == [("set_mode", "varanny")]


def test_switching_on_names_the_radio(client, card):
    varanny_on(card)
    r = client.post("/mode", data={"mode": "varanny"})
    assert ("Varanny is On. Lab599 TX-500MP · Digirig Zero · Radio A. "
            "In RadioMail choose the modem TX-500MP HF.") in words(r)


def test_switching_on_without_a_callsign(client, card):
    varanny_on(card, call="", waiting="callsign")
    assert "Varanny is On. Enter your callsign on the Varanny tab." in words(
        client.post("/mode", data={"mode": "varanny"}))


def test_switching_on_with_no_radio(client, card):
    varanny_on(card, serving=None, waiting="radio")
    assert "Varanny is On. No radio found: see the Varanny tab." in words(
        client.post("/mode", data={"mode": "varanny"}))


def test_a_failed_set_mode_varanny_is_said(client, card):
    card.results["set_mode"] = Result(False, "", "set-mode: Varanny cannot be started")
    assert "Varanny cannot be started" in page(client.post("/mode", data={"mode": "varanny"}))


def test_set_mode_varanny_may_take_as_long_as_detection(monkeypatch):
    from link705web.card import Card
    seen = []
    monkeypatch.setattr(Card, "_run", lambda self, name, *a, **kw: seen.append((name, a, kw.get("timeout"))))
    Card().set_mode("varanny")
    assert seen == [("set-mode", ("varanny",), Card.DETECT_TIMEOUT)]


# The tab

def test_the_tab_is_shown_only_while_varanny_is_on_or_failed(client, card):
    assert "Varanny" not in tab_labels(page(client.get("/")))
    varanny_on(card)
    assert tab_labels(page(client.get("/"))) == ["Main", "Wi-Fi", "Sound", "Varanny", "Update"]
    varanny_on(card, mode="failed")
    assert "Varanny" in tab_labels(page(client.get("/")))
    card.state_value["modes"]["varanny"] = "inactive"
    assert "Varanny" not in tab_labels(page(client.get("/")))


def test_the_tab_while_varanny_is_off_says_so_and_has_no_form(client):
    r = client.get("/varanny")
    assert r.status_code == 200
    text = words(r)
    assert "Varanny is off: switch it on on the Main page." in text
    assert "<form" not in text
    assert '<nav class="tabs">' in text


def test_the_tab_serving_and_where_radiomail_connects(client, card):
    varanny_on(card)
    text = page(client.get("/varanny"))
    assert 'aria-current="page">Varanny<' in text
    kv = {text_of(k): text_of(v) for k, v in
          re.findall(r'<div class="kv"><span>(.*?)</span><span>(.*?)</span></div>', text, re.S)}
    assert kv["Serving"] == "Lab599 TX-500MP · Digirig Zero · Radio A · answered"
    assert kv["Modem in RadioMail"] == "TX-500MP HF · tx-500mp.local, ports 8300 and 8301"
    assert kv["Varanny"] == "tx-500mp.local:8273"
    assert kv["Rig control"] == "tx-500mp.local:4532 · Hamlib"
    assert kv["XARA's page"] == "http://tx-500mp.local:8085/"
    assert '<a href="http://tx-500mp.local:8085/" target="_blank" rel="noopener">' in text
    assert "XARA's page opens only while RadioMail is connected to the modem" in words(client.get("/varanny"))


def test_the_tab_without_a_card_address_shows_the_ports_only(client, card, monkeypatch):
    """With no name for the card, the rows have no address part, not a
    dangling ", ports" or ":8273"."""
    import link705web.app as app_module
    monkeypatch.setattr(app_module, "card_host", lambda state: "")
    varanny_on(card)
    text = page(client.get("/varanny"))
    kv = {text_of(k): text_of(v) for k, v in
          re.findall(r'<div class="kv"><span>(.*?)</span><span>(.*?)</span></div>', text, re.S)}
    assert kv["Modem in RadioMail"] == "TX-500MP HF · ports 8300 and 8301"
    assert kv["Varanny"] == "port 8273"
    assert kv["Rig control"] == "port 4532 · Hamlib"
    assert kv["XARA's page"] == "port 8085"


def test_the_tab_takes_the_ports_from_the_settings(client, card):
    varanny_on(card)
    card.state_value["varanny"].update(port=9001, vara_port=9100, rig_port=9003, ui_port=9004)
    text = words(client.get("/varanny"))
    assert "tx-500mp.local, ports 9100 and 9101" in text
    assert "tx-500mp.local:9001" in text and "tx-500mp.local:9003" in text
    assert "http://tx-500mp.local:9004/" in text


def test_the_tab_with_no_radio(client, card):
    varanny_on(card, serving=None, waiting="radio")
    text = words(client.get("/varanny"))
    assert re.search(r"Serving\s*</span>\s*<span>no radio found", text)


def test_the_tab_while_waiting_for_a_callsign_names_the_radio_found(client, card):
    varanny_on(card, call="", waiting="callsign")
    text = words(client.get("/varanny"))
    assert re.search(r"Serving\s*</span>\s*<span>Lab599 TX-500MP · Digirig Zero · Radio A", text)


def test_the_callsign_field_holds_the_saved_callsign(client, card):
    varanny_on(card, call="AC8L-7")
    text = page(client.get("/varanny"))
    form = re.search(r'<form method="post" action="/varanny/call".*?</form>', text, re.S).group(0)
    assert re.search(r'<input type="text" name="call"[^>]*value="AC8L-7"', form)
    assert ">Save<" in form and "Callsign" in form
    assert CALL_HELP in words(client.get("/varanny"))


def test_the_found_list_as_the_tci_tab_draws_it(client, card):
    varanny_on(card)
    text = words(client.get("/varanny"))
    assert "<h2>Detected radios</h2>" in text
    assert re.search(r"Lab599 TX-500MP\s*</td>\s*<td>Digirig Zero · Radio A\s*</td>\s*<td>answered · ID019; at 9600", text)
    assert re.search(r"—\s*</td>\s*<td>Digirig Zero · Radio B\s*</td>\s*<td>no answer\s*</td>", text)
    assert re.search(r"QRP Labs QMX\+\s*</td>\s*<td>USB\s*·?\s*QMX_Transceiver\s*</td>\s*<td>recognised by its USB name", text)
    assert 'action="/varanny/detect"' in text and ">Detect again<" in text
    assert DETECT_WARNING in text
    assert 'action="/tci/choose"' not in text


def test_the_found_list_empty(client, card):
    varanny_on(card, serving=None, waiting="radio", found=False)
    assert "Nothing was found yet" in words(client.get("/varanny"))


def test_the_tab_says_there_is_no_password(client, card):
    varanny_on(card)
    text = page(client.get("/varanny"))
    assert NO_PASSWORD in text_of(text)
    assert text_of(text).index(DETECT_WARNING) < text_of(text).index(NO_PASSWORD)


# The callsign form

def test_a_callsign_typed_in_lower_case_is_handed_on_as_typed(client, card):
    varanny_on(card, call="", waiting="callsign")
    r = client.post("/varanny/call", data={"call": "ac8l"})
    assert r.status_code == 200
    assert card.named("varanny_save_call") == [("varanny_save_call", "ac8l")]
    assert '<p class="notice ok">Saved.</p>' in page(r)
    assert ("state", False) in card.calls[card.calls.index(("varanny_save_call", "ac8l")):]


@pytest.mark.parametrize("typed, handed", [
    (" AC8L-7 ", "AC8L-7"), ("AC8L-15", "AC8L-15"), ("w1aw", "w1aw"), ("K1ABC", "K1ABC"),
    ("A1B", "A1B"), ("ABCDEF1", "ABCDEF1"), ("", ""), ("   ", "")])
def test_a_callsign_is_trimmed_and_handed_on(client, card, typed, handed):
    varanny_on(card)
    assert client.post("/varanny/call", data={"call": typed}).status_code == 200
    assert card.named("varanny_save_call") == [("varanny_save_call", handed)]


@pytest.mark.parametrize("typed", [
    "AC8L;reboot", '"', 'AC8L"', "AC8L\nAC8L", "AC8L-0", "AC8L-16", "AC8L-", "ABCDEFG1", "AB",
    "ABCD", "1234", "N0CALL", "n0call", "N0CALL-3", "AC 8L", "$(reboot)", "AC8L\0", "--help",
    "aß8l", "\u0131c8l", "AC8L-07", "AC8L/P"])
def test_what_is_not_a_callsign_is_refused_and_no_helper_runs(client, card, typed):
    varanny_on(card)
    r = client.post("/varanny/call", data={"call": typed})
    assert r.status_code == 400
    assert '<p class="notice error">That is not a callsign.</p>' in page(r)
    assert card.named("varanny_save_call") == []


def test_no_call_field_at_all_clears_nothing_and_is_refused(client, card):
    varanny_on(card)
    r = client.post("/varanny/call", data={})
    assert r.status_code == 400
    assert card.named("varanny_save_call") == []


def test_the_helpers_refusal_is_shown_with_400(client, card):
    varanny_on(card)
    card.results["varanny_save_call"] = Refused(False, "", "varanny-save: not a callsign: AC8L-9X\n")
    r = client.post("/varanny/call", data={"call": "AC8L"})
    assert r.status_code == 400
    assert '<p class="notice error">varanny-save: not a callsign: AC8L-9X</p>' in page(r)


def test_the_helper_failing_is_said(client, card):
    varanny_on(card)
    card.results["varanny_save_call"] = Result(False, "", "varanny-save: could not write the settings")
    r = client.post("/varanny/call", data={"call": "AC8L"})
    assert "could not write the settings" in page(r)
    card.results["varanny_save_call"] = TIMED_OUT
    assert "The card is still working on it." in page(client.post("/varanny/call", data={"call": "AC8L"}))


def test_the_callsign_while_varanny_is_off_changes_nothing(client, card):
    r = client.post("/varanny/call", data={"call": "AC8L"})
    assert "Varanny is off: switch it on on the Main page." in words(r)
    assert card.named("varanny_save_call") == []


def test_the_forms_are_answered_with_303_and_never_stay_in_history(client, card):
    varanny_on(card)
    for path, data in (("/varanny/call", {"call": "AC8L"}), ("/varanny/call", {"call": "AC8L;reboot"}),
                       ("/varanny/detect", {})):
        r = client.post(path, data=data, raw=True)
        assert r.status_code == 303 and r.headers["Location"].startswith("/shown/"), path


def test_a_button_address_loaded_again_leads_back_to_the_tab(client, card):
    varanny_on(card)
    for path in ("/varanny/call", "/varanny/detect"):
        r = client.get(path)
        assert r.status_code == 303 and r.headers["Location"] == "/varanny"


def test_posts_need_the_cards_own_origin(client, card):
    varanny_on(card)
    for path, data in (("/varanny/detect", {}), ("/varanny/call", {"call": "AC8L"})):
        assert client.post(path, data=data, headers={"Origin": "http://evil.example"}).status_code == 403
        assert client.post(path, data=data, headers={"Origin": None}).status_code == 403
    assert card.named("tci_detect") == [] and card.named("varanny_save_call") == []


# Detect again

def test_detect_again_runs_tci_detect_and_names_the_radio_found(client, card):
    varanny_on(card)
    r = client.post("/varanny/detect")
    assert r.status_code == 200
    assert card.named("tci_detect") == [("tci_detect",)]
    assert "Found Lab599 TX-500MP · Digirig Zero · Radio A." in words(r)


def test_detect_again_with_no_radio(client, card):
    varanny_on(card, serving=None, waiting="radio")
    assert "No radio found." in words(client.post("/varanny/detect"))


def test_detect_again_failing_is_said(client, card):
    varanny_on(card)
    card.results["tci_detect"] = Result(False, "", "tci-detect: another detection is running")
    assert "another detection is running" in page(client.post("/varanny/detect"))


def test_detect_again_while_varanny_is_off_runs_nothing(client, card):
    r = client.post("/varanny/detect")
    assert "Varanny is off" in words(r)
    assert card.named("tci_detect") == []


# How the card runs the helper, and the sudo rule

def helper(directory, name, body):
    p = directory / name
    p.write_text("#!/bin/sh\n" + body)
    p.chmod(0o755)
    return p


def test_varanny_save_call_passes_the_callsign_as_one_argument(tmp_path):
    from link705web.card import Card
    out = tmp_path / "args"
    helper(tmp_path, "varanny-save", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s"\n' % out)
    card = Card(helper_dir=str(tmp_path), sudo=())
    assert card.varanny_save_call("ac8l; reboot") == Result(True, "", "")
    assert out.read_text() == "call|ac8l; reboot|"
    assert card.varanny_save_call("").ok
    assert out.read_text() == "call||"


def test_a_helpers_exit_2_is_a_refusal_and_exit_1_a_failure(tmp_path):
    from link705web.card import Card
    card = Card(helper_dir=str(tmp_path), sudo=())
    helper(tmp_path, "varanny-save", 'echo "varanny-save: not a callsign" >&2\nexit 2\n')
    r = card.varanny_save_call("x")
    assert isinstance(r, Refused) and r == Result(False, "", "varanny-save: not a callsign\n")
    helper(tmp_path, "varanny-save", 'echo "varanny-save: broke" >&2\nexit 1\n')
    r = card.varanny_save_call("AC8L")
    assert not isinstance(r, Refused) and r.ok is False


def test_the_sudo_rule_for_varanny_save():
    rules = [l for l in (REPO / "deploy/link705-web.sudoers").read_text().splitlines()
             if l.startswith("link705web")]
    assert "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/varanny-save" in rules
    assert len([r for r in rules if "varanny" in r]) == 1
