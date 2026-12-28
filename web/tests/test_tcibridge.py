"""TCIBridge (beta) on the pages: the box "Choose TCI server" on the TCI tab
(not installed, installed, chosen, being installed), its three forms and
their refusals, what the tab hides while TCIBridge serves, the Main page's
lines and the sudoers rules."""
import html
import re
from pathlib import Path

import pytest

from link705web.card import Result

REPO = Path(__file__).resolve().parents[2]
PIN = "1.0.6-link705.1"
PAGE = "http://tx-500mp.local:58080"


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


def installed(card, version=PIN):
    card.state_value["tcibridge"].update(installed=True, version=version, present=True)


def chosen(card, rig="Lab599 TX-500MP", port="/dev/ttySC1", place="radio B"):
    installed(card)
    card.state_value["tcibridge"].update(chosen=True, rig=rig, port=port)
    card.state_value["tci"].update(cat_device=port, cat_baud=9600 if port else None, place=place)


def calls(card):
    return [c for c in card.calls if c[0] == "tcibridge"]


def picks(text):
    """{value: (checked, disabled)} of the server choice."""
    out = {}
    for tag in re.findall(r'<input type="radio" name="server"[^>]*>', text):
        out[re.search(r'value="([^"]*)"', tag).group(1)] = (" checked" in tag, " disabled" in tag)
    return out


# --- the box ---

def test_not_installed_the_choice_is_link705_and_tcibridge_cannot_be_picked(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    b = box(text, "Choose TCI server")
    assert picks(b) == {"link705": (True, False), "tcibridge": (False, True)}
    # Each choice is named, with no comment on which radios it is for (Sardar, 2026-12-27).
    assert "<span>Link705: the card's own server</span>" in b
    assert "radios the card knows" not in b
    assert "<span>TCIBridge (beta), by Chris Olson AC9KH</span>" in b
    assert "Hamlib knows" not in b
    assert "not installed" in b
    assert 'action="/tci/tcibridge/install"' in b and ">Install</button>" in b
    assert "github.com/AC8L/TCIBridge" in b
    assert 'action="/tci/tcibridge/remove"' not in b
    # The card's own server and its boxes are all there.
    for title in ("TCI Server", "Detected radios", "Choose radio for TCI server"):
        box(text, title)
    assert 'action="/tci/detect"' in text
    assert "http-equiv" not in text


def test_installed_both_can_be_picked_and_remove_is_offered(client, card):
    tci_on(card)
    installed(card)
    b = box(words(client.get("/tci")), "Choose TCI server")
    assert picks(b) == {"link705": (True, False), "tcibridge": (False, False)}
    assert "%s is installed" % PIN in b
    assert 'action="/tci/tcibridge/remove"' in b and ">Remove</button>" in b
    assert 'action="/tci/tcibridge/install"' not in b
    assert 'action="/tci/server"' in b and ">Save</button>" in b


def test_a_newer_pin_offers_the_update(client, card):
    tci_on(card)
    installed(card, "1.0.6-link705.1")
    card.state_value["tcibridge"]["pinned"] = "1.0.7-link705.1"
    b = box(words(client.get("/tci")), "Choose TCI server")
    assert "1.0.6-link705.1 is installed" in b
    assert 'action="/tci/tcibridge/install"' in b and ">Update to 1.0.7-link705.1</button>" in b


def test_chosen_the_tab_names_its_page_and_hides_the_cards_own_boxes(client, card):
    tci_on(card)
    chosen(card)
    text = words(client.get("/tci"))
    assert picks(box(text, "Choose TCI server")) == {"link705": (False, False), "tcibridge": (True, False)}
    b = box(text, "TCI Server")
    assert "TCIBridge" in b and '<a href="%s" target="_blank" rel="noopener">%s</a>' % (PAGE, PAGE) in b   # opens in a new browser tab
    assert "Lab599 TX-500MP · Digirig Zero · Radio B" in b
    assert "TCI server tx-500mp.local:40001" in b
    assert "its own page" in b
    for gone in ("Detected radios", "Choose radio for TCI server", 'action="/tci/detect"',
                 'action="/tci/choose"', "no radio found"):
        assert gone not in text, gone


def test_chosen_with_no_radio_set_yet_says_so(client, card):
    tci_on(card)
    chosen(card, rig="", port="", place="usb")
    b = box(words(client.get("/tci")), "TCI Server")
    assert "no radio set yet" in b and PAGE in b


def test_chosen_with_a_usb_radio_names_usb(client, card):
    tci_on(card)
    chosen(card, rig="Icom IC-7300", port="/dev/serial/by-id/usb-Icom-if00", place="usb")
    assert "Icom IC-7300 · USB" in box(words(client.get("/tci")), "TCI Server")


def test_chosen_but_not_installed_says_so_and_offers_link705(client, card):
    tci_on(card, "failed")
    card.state_value["tcibridge"].update(chosen=True, present=True)
    text = words(client.get("/tci"))
    b = box(text, "Choose TCI server")
    assert picks(b) == {"link705": (False, False), "tcibridge": (True, True)}
    assert "TCIBridge is chosen but is not installed: install it, or choose Link705 and save." in text
    assert 'action="/tci/tcibridge/install"' in b and 'action="/tci/server"' in b
    assert PAGE not in text


@pytest.mark.parametrize("word,line", [
    ("downloading", "TCIBridge is being downloaded."),
    ("checking", "The download is being checked."),
    ("installing", "TCIBridge is being installed."),
])
def test_busy_the_page_refreshes_shows_the_bar_and_offers_nothing(client, card, word, line):
    tci_on(card)
    card.state_value["tcibridge"].update(fetch=word, fetch_bytes=3 * 1024 * 1024,
                                         fetch_total=9 * 1024 * 1024)
    text = words(client.get("/tci"))
    assert '<meta http-equiv="refresh" content="3; url=/tci">' in text
    b = box(text, "Choose TCI server")
    assert line in b and "<progress" in b
    if word == "downloading":
        assert '<progress max="9437184" value="3145728">' in b and "3 of 9 MB" in b
    for gone in ('action="/tci/tcibridge/install"', 'action="/tci/tcibridge/remove"', ">Save</button>"):
        assert gone not in b
    assert picks(b)["link705"][1] and picks(b)["tcibridge"][1]


def test_a_failed_install_gives_its_reason_and_offers_install_again(client, card):
    tci_on(card)
    card.state_value["tcibridge"].update(fetch="failed", fetch_reason="the download does not match its checksum")
    b = box(words(client.get("/tci")), "Choose TCI server")
    assert "The last install failed: the download does not match its checksum" in b
    assert 'action="/tci/tcibridge/install"' in b
    assert "http-equiv" not in b


def test_an_interrupted_install_is_named(client, card):
    tci_on(card)
    card.state_value["tcibridge"].update(fetch="failed", fetch_reason="interrupted")
    assert "The last install was cut short before it was done." in words(client.get("/tci"))


def test_a_state_without_the_part_draws_the_tab_as_not_installed(client, card):
    tci_on(card)
    del card.state_value["tcibridge"]
    r = client.get("/tci")
    assert r.status_code == 200
    assert picks(words(r)) == {"link705": (True, False), "tcibridge": (False, True)}


# --- the choice ---

def test_save_tcibridge_runs_use_tcibridge_and_names_its_page(client, card):
    tci_on(card)
    installed(card)

    def use(action):
        card.calls.append(("tcibridge", action))
        card.state_value["tcibridge"]["chosen"] = True      # as the helper leaves the card
        return Result(True, "", "")
    card.tcibridge = use
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert calls(card) == [("tcibridge", "use-tcibridge")]
    assert "Saved. TCI now runs TCIBridge. Set the radio up on its page: %s" % PAGE in words(r)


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


def test_save_tcibridge_is_refused_when_it_is_not_installed(client, card):
    tci_on(card)
    r = client.post("/tci/server", data={"server": "tcibridge"})
    assert r.status_code == 400 and calls(card) == []
    assert "TCIBridge is not installed: install it first." in words(r)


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


# --- install, update, remove ---

def test_install_starts_the_install(client, card):
    tci_on(card)
    client.post("/tci/tcibridge/install")
    assert calls(card) == [("tcibridge", "start-install")]


def test_install_is_refused_when_the_pinned_version_is_installed(client, card):
    tci_on(card)
    installed(card)
    r = client.post("/tci/tcibridge/install")
    assert r.status_code == 400 and calls(card) == []
    assert "TCIBridge %s is installed already." % PIN in words(r)


def test_update_asks_first_and_then_starts_the_install(client, card):
    tci_on(card)
    chosen(card)
    card.state_value["tcibridge"]["pinned"] = "1.0.7-link705.1"
    r = client.post("/tci/tcibridge/install")
    text = words(r)
    assert calls(card) == []
    assert "Update TCIBridge to 1.0.7-link705.1?" in text and 'name="confirm" value="yes"' in text
    assert "The TCI server stops for a moment" in text
    client.post("/tci/tcibridge/install", data={"confirm": "yes"})
    assert calls(card) == [("tcibridge", "start-install")]


def test_remove_asks_first(client, card):
    tci_on(card)
    chosen(card)
    r = client.post("/tci/tcibridge/remove")
    text = words(r)
    assert calls(card) == []
    assert "Remove TCIBridge from the card?" in text and 'name="confirm" value="yes"' in text
    assert "TCI goes back to the card's own server" in text
    assert 'href="/tci"' in text


def test_remove_confirmed_runs_remove(client, card):
    tci_on(card)
    installed(card)
    r = client.post("/tci/tcibridge/remove", data={"confirm": "yes"})
    assert calls(card) == [("tcibridge", "remove")]
    assert "TCIBridge was removed." in words(r)


def test_remove_is_refused_when_nothing_of_it_is_on_the_card(client, card):
    tci_on(card)
    r = client.post("/tci/tcibridge/remove", data={"confirm": "yes"})
    assert r.status_code == 400 and calls(card) == []
    assert "TCIBridge is not on the card." in words(r)


@pytest.mark.parametrize("path,data", [
    ("/tci/server", {"server": "link705"}),
    ("/tci/tcibridge/install", {}),
    ("/tci/tcibridge/remove", {"confirm": "yes"}),
])
def test_every_form_is_refused_while_an_install_runs(client, card, path, data):
    tci_on(card)
    chosen(card)
    card.state_value["tcibridge"]["fetch"] = "installing"
    r = client.post(path, data=data)
    assert r.status_code == 400 and calls(card) == []
    assert "TCIBridge is being installed: try again when it is done." in words(r)


@pytest.mark.parametrize("path,data", [
    ("/tci/server", {"server": "tcibridge"}),
    ("/tci/tcibridge/install", {}),
    ("/tci/tcibridge/remove", {"confirm": "yes"}),
])
def test_with_tci_off_the_forms_do_nothing_and_say_tci_is_off(client, card, path, data):
    installed(card)
    r = client.post(path, data=data)
    assert calls(card) == []
    assert "TCI is off: switch it on on the Main page." in words(r)


# --- the card's own forms while TCIBridge serves ---

def test_choose_radio_and_detect_are_refused_while_tcibridge_is_chosen(client, card):
    tci_on(card)
    chosen(card)
    for path, data in (("/tci/choose", {"choice": "auto"}), ("/tci/detect", {})):
        r = client.post(path, data=data)
        assert r.status_code == 400
        assert "TCIBridge is the TCI server: the radio is set on its own page." in words(r)
    assert [c[0] for c in card.calls if c[0] in ("tci_save", "tci_detect")] == []


# --- the Main page ---

def test_switching_tci_on_with_tcibridge_names_its_page(client, card):
    chosen(card)

    def on(mode):
        card.calls.append(("set_mode", mode))
        card.state_value["modes"]["tci"] = "active"
        return Result(True, "", "")
    card.set_mode = on
    r = client.post("/mode", data={"mode": "tci"})
    assert "TCI is On: TCIBridge. Set the radio up on its page, port 58080." in words(r)


def test_the_main_page_row_names_tcibridge_and_its_page(client, card):
    tci_on(card)
    chosen(card)
    text = words(client.get("/"))
    row = re.search(r'<tr class="mode" id="tci">.*?</tr>', text, re.S).group(0)
    assert "TCIBridge" in row and '<a href="%s" target="_blank" rel="noopener">' % PAGE in row   # opens in a new browser tab
    assert "TCI server tx-500mp.local:40001" in row
    assert "no radio found" not in row


# --- the rules ---

def test_the_sudo_rules_name_the_four_verbs_and_no_bare_helper():
    text = (REPO / "deploy/link705-web.sudoers").read_text()
    rules = [l.strip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    prefix = "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/tcibridge"
    assert [r for r in rules if "/tcibridge" in r] == [
        prefix + " " + verb for verb in ("start-install", "remove", "use-link705", "use-tcibridge")]


def test_save_tcibridge_names_the_port_when_tci_did_not_come_up(client, card):
    tci_on(card)
    installed(card)

    def use(action):
        card.calls.append(("tcibridge", action))
        card.state_value["tcibridge"]["chosen"] = True
        card.state_value["modes"]["tci"] = "failed"
        return Result(True, "", "")
    card.tcibridge = use
    text = words(client.post("/tci/server", data={"server": "tcibridge"}))
    assert "Set the radio up on its page, port 58080." in text and PAGE not in text


def test_the_page_address_uses_the_name_the_browser_asked(client, card):
    tci_on(card)
    chosen(card)
    text = words(client.get("/tci", headers={"Host": "10.42.0.1"}))
    assert '<a href="http://10.42.0.1:58080" target="_blank" rel="noopener">' in text
    card.state_value["hosts"].append("fd7a:115c:a1e0::1")
    text = words(client.get("/tci", headers={"Host": "[fd7a:115c:a1e0::1]"}))
    assert '<a href="http://[fd7a:115c:a1e0::1]:58080" target="_blank" rel="noopener">' in text
