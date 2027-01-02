"""TCIBridge (beta) on the pages: the box "Choose TCI server" on the TCI tab
(on the card or not, chosen), its form and the refusals, what the tab hides
while TCIBridge serves, the Main page's lines and the sudoers rules."""
import html
import re
from pathlib import Path

import pytest

from link705web.card import Result
from test_editions import READS

REPO = Path(__file__).resolve().parents[2]


def words(r):
    return html.unescape(r.get_data(as_text=True))


def box(text, title):
    """The box (a div or a form) with that heading."""
    m = re.search(r'<(div|form)[^>]*class="box[^"]*"[^>]*>\s*<h2>%s</h2>.*?(?=<(?:div|form)[^>]*class="box|\Z)'
                  % re.escape(title), text, re.S)
    assert m, title
    return m.group(0)


def tci_on(card, mode="active"):
    card.state_value["modes"]["tci"] = mode


def installed(card):
    card.state_value["tcibridge"].update(installed=True)


def chosen(card, rig="Lab599 TX-500MP", port="/dev/ttySC1", place="radio B"):
    installed(card)
    card.state_value["tcibridge"].update(chosen=True, rig=rig, port=port)
    card.state_value["tci"].update(cat_device=port, cat_baud=9600 if port else None, place=place)


def calls(card):
    return [c for c in card.calls if c[0] == "tcibridge"]


def changes(card):
    return [c for c in card.calls if c[0] not in READS]


def picks(text):
    """{value: (checked, disabled)} of the server choice."""
    out = {}
    for tag in re.findall(r'<input type="radio" name="server"[^>]*>', text):
        out[re.search(r'value="([^"]*)"', tag).group(1)] = (" checked" in tag, " disabled" in tag)
    return out


# --- the box ---

def nothing_to_install(text, b):
    for gone in ("Install", "Remove", "Update to", "<progress", "is installed", "not installed",
                 "github.com", "/tci/tcibridge/"):
        assert gone not in b, gone
    assert "http-equiv" not in text


NAMES = ("<span>Link705: the card's own server</span>", "<span>TCIBridge (beta), by Chris Olson AC9KH</span>")
SAVE_NOTE = '<p class="note">Save restarts the TCI server: a program using TCI is cut off for a few seconds.</p>'


def test_without_the_program_tcibridge_cannot_be_picked_and_there_is_no_save(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    b = box(text, "Choose TCI server")
    assert picks(b) == {"link705": (True, False), "tcibridge": (False, True)}
    # Each choice is named, with no comment on which radios it is for (Sardar, 2026-12-27).
    assert all(n in b for n in NAMES)
    assert "radios the card knows" not in b and "Hamlib knows" not in b
    assert SAVE_NOTE not in b and "Save" not in b and "<button" not in b
    nothing_to_install(text, b)
    box(text, "TCI Server")


def test_with_the_program_both_can_be_picked_and_saved(client, card):
    tci_on(card)
    installed(card)
    text = words(client.get("/tci"))
    b = box(text, "Choose TCI server")
    assert picks(b) == {"link705": (True, False), "tcibridge": (False, False)}
    assert all(n in b for n in NAMES) and SAVE_NOTE in b
    assert 'action="/tci/server"' in b and ">Save</button>" in b
    assert b.count("<form") == 1 and b.count("<button") == 1
    assert b.count("<p") == 1                       # the note, and no other line
    nothing_to_install(text, b)


def test_chosen_the_tab_says_what_tcibridge_serves(client, card):
    tci_on(card)
    chosen(card)
    text = words(client.get("/tci"))
    assert picks(box(text, "Choose TCI server")) == {"link705": (False, False), "tcibridge": (True, False)}
    b = box(text, "TCI Server")
    assert "TCIBridge" in b
    assert "Lab599 TX-500MP · Digirig Zero · Radio B" in b
    assert "TCI server tx-500mp.local:40001" in b
    assert '<p class="note">' not in b        # a radio is set: no note, as with the card's own server
    assert "radio detection" not in text and "no radio set" not in text


def test_chosen_with_no_radio_set_yet_says_so(client, card):
    tci_on(card)
    chosen(card, rig="", port="", place="usb")
    b = box(words(client.get("/tci")), "TCI Server")
    assert "no radio set yet" in b
    assert '<p class="note">Set the radio on the Radio tab.</p>' in b


def test_before_tcibridge_has_its_settings_the_row_names_the_saved_radio(client, card):
    # config.json is absent: the unit failed, or has only just been started.
    tci_on(card, "failed")
    chosen(card, rig="", port="", place="usb")
    card.state_value["radio_tab"]["saved"] = {"rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1"}
    b = box(words(client.get("/tci")), "TCI Server")
    assert "<span>Radio</span><span>Lab599 TX-500MP · Digirig Zero · Radio B</span>" in b
    assert "Set the radio on the Radio tab." not in b and "no radio set yet" not in b


def test_chosen_with_a_usb_radio_names_usb(client, card):
    tci_on(card)
    chosen(card, rig="Icom IC-7300", port="/dev/serial/by-id/usb-Icom-if00", place="usb")
    assert "Icom IC-7300 · USB" in box(words(client.get("/tci")), "TCI Server")


def test_chosen_but_not_on_the_card_says_so_and_offers_link705(client, card):
    tci_on(card, "failed")
    card.state_value["tcibridge"].update(chosen=True)
    text = words(client.get("/tci"))
    b = box(text, "Choose TCI server")
    assert picks(b) == {"link705": (False, False), "tcibridge": (True, True)}
    assert '<p class="notice error">TCIBridge is chosen but is not on the card: choose Link705 and save.</p>' \
        in box(text, "TCI Server")
    assert SAVE_NOTE in b and 'action="/tci/server"' in b and ">Save</button>" in b
    nothing_to_install(text, b)


def test_a_state_without_the_part_draws_the_tab_as_without_the_program(client, card):
    tci_on(card)
    del card.state_value["tcibridge"]
    r = client.get("/tci")
    assert r.status_code == 200
    assert picks(words(r)) == {"link705": (True, False), "tcibridge": (False, True)}


# --- the choice ---

def test_save_tcibridge_runs_use_tcibridge(client, card):
    tci_on(card)
    installed(card)

    def use(action):
        card.calls.append(("tcibridge", action))
        card.state_value["tcibridge"]["chosen"] = True      # as the helper leaves the card
        return Result(True, "", "")
    card.tcibridge = use
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert calls(card) == [("tcibridge", "use-tcibridge")]
    assert "Saved. TCI now runs TCIBridge.</p>" in words(r)


def test_save_link705_runs_use_link705(client, card):
    tci_on(card)
    chosen(card)
    r = client.post("/tci/server", data={"server": "link705"})
    assert calls(card) == [("tcibridge", "use-link705")]
    assert "Saved. TCI now runs the card's own server." in words(r)


def test_save_reads_the_state_again(client, card):
    tci_on(card)
    installed(card)
    client.post("/tci/server", data={"server": "tcibridge"}, raw=True)
    names = [c[0] for c in card.calls]
    assert names.index("tcibridge") < len(names) - 1 and names[-1] == "state"


def test_save_of_the_server_in_force_runs_nothing(client, card):
    tci_on(card)
    installed(card)
    r = client.post("/tci/server", data={"server": "link705"})
    assert calls(card) == [] and "Link705 is the TCI server already." in words(r)
    chosen(card)
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert calls(card) == [] and "TCIBridge is the TCI server already." in words(r)


def test_save_tcibridge_is_refused_when_it_is_not_on_the_card(client, card):
    tci_on(card)
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert r.status_code == 400 and calls(card) == []
    assert "TCIBridge is not on the card." in words(r)


@pytest.mark.parametrize("value", ["", "both", "TCIBridge", "use-tcibridge", "remove"])
def test_save_refuses_anything_else(client, card, value):
    tci_on(card)
    installed(card)
    r = client.post("/tci/server", data={"server": value})
    assert r.status_code == 400 and calls(card) == []
    assert "Choose Link705 or TCIBridge." in words(r)


def test_save_shows_what_the_helper_said_when_it_failed(client, card):
    tci_on(card)
    installed(card)
    card.results["tcibridge"] = Result(False, "", "tcibridge: the radio is in use; try again in a moment\n")
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert "the radio is in use; try again in a moment" in words(r)
    assert "Saved." not in words(r)


# --- nothing to install or remove ---

@pytest.mark.parametrize("path", ["/tci/tcibridge/install", "/tci/tcibridge/remove"])
def test_a_page_left_open_from_before_can_neither_install_nor_remove(client, card, path):
    tci_on(card)
    chosen(card)
    r = client.post(path, data={"confirm": "yes"})
    assert r.status_code in (404, 405)
    assert changes(card) == []


def test_with_tci_off_the_choice_does_nothing_and_says_tci_is_off(client, card):
    installed(card)
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert calls(card) == []
    assert "TCI is off: switch it on on the Main page." in words(r)


# --- the Main page ---

def switch_on(client, card):
    def on(mode):
        card.calls.append(("set_mode", mode))
        card.state_value["modes"]["tci"] = "active"
        return Result(True, "", "")
    card.set_mode = on
    return words(client.post("/mode", data={"mode": "tci"}))


def test_switching_tci_on_with_tcibridge_names_the_saved_radio(client, card):
    # TCIBridge's config.json may not be written yet: the radio is the saved one.
    chosen(card, rig="", port="", place="usb")
    card.state_value["radio_tab"]["saved"] = {"rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1"}
    assert '<p class="notice ok">TCI is On. Lab599 TX-500MP · Digirig Zero · Radio B.</p>' in switch_on(client, card)


def test_switching_tci_on_with_tcibridge_and_no_saved_radio_says_so(client, card):
    chosen(card, rig="", port="", place="usb")
    assert '<p class="notice wait">TCI is On. No radio set: see the Radio tab.</p>' in switch_on(client, card)


def test_the_main_page_row_names_tcibridge_and_where_tci_connects(client, card):
    tci_on(card)
    chosen(card)
    text = words(client.get("/"))
    row = re.search(r'<tr class="mode" id="tci">.*?</tr>', text, re.S).group(0)
    assert "TCIBridge (beta) · in the program, TCI server tx-500mp.local:40001" in row
    assert "no radio set" not in row


# --- TCIBridge's own page is not named ---

@pytest.mark.parametrize("path", ["/", "/tci", "/radio"])
def test_no_page_names_tcibridges_own_page(client, card, path):
    tci_on(card)
    chosen(card)
    text = words(client.get(path))
    for gone in ("5808", "its page", "own page", "Set the radio up", "set the radio up"):
        assert gone not in text, gone


# --- the rules ---

def test_the_sudo_rules_name_the_two_verbs_and_no_bare_helper():
    text = (REPO / "deploy/link705-web.sudoers").read_text()
    rules = [l.strip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    prefix = "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/tcibridge"
    assert [r for r in rules if "/tcibridge" in r] == [
        prefix + " " + verb for verb in ("use-link705", "use-tcibridge")]
