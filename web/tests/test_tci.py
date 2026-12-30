"""The TCI server on the pages: its row and switch on the Main page, the TCI
tab (what is served, where programs connect) and the qFT8 tab's rule. The
radio is set on the Radio tab (test_radio.py)."""
import html
import re

from link705web.card import Result

QMX_PORT = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"


def page(r):
    return r.get_data(as_text=True)


def words(r):
    """The page's text as read: entities such as &#39; turned back."""
    return html.unescape(page(r))


def row(text, mode_id):
    m = re.search(r'<tr class="mode" id="%s">.*?</tr>' % mode_id, text, re.S)
    assert m, mode_id
    return m.group(0)


def tab_labels(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="[^"]*"[^>]*>([^<]*)</a>', nav)


SAVED = {"rig_model": 2057, "rig_name": "QRP Labs QMX+", "serial_port": QMX_PORT,
         "baud_rate": 115200, "ptt_type": "RIG", "audio_device": "Transceiver"}


def tci_on(card, serving=True, mode="active"):
    """TCI on, serving the QMX+ on USB (serving=False: no radio saved)."""
    card.state_value["modes"]["tci"] = mode
    if serving:
        card.state_value["tci"].update(name="QRP Labs QMX+", cat_device=QMX_PORT, cat_baud=115200,
                                       chosen=True, place="usb")
        card.state_value["radio_tab"]["saved"] = dict(SAVED)


def waiting(card, problem=""):
    """TCI on with the QMX+ saved but not served."""
    tci_on(card, serving=False)
    card.state_value["radio_tab"].update(saved=dict(SAVED), problem=problem)


# The Main page's row

def test_the_row_without_a_radio_says_so_while_tci_is_on(client, card):
    tci_on(card, serving=False)
    tci = row(page(client.get("/")), "tci")
    assert "TCI is On" in tci
    assert 'no radio set · see the <a href="/radio">Radio tab</a>' in tci
    assert "for JTDX, WSJT-X Improved, MSHV and other TCI programs" in tci


def test_the_switch_is_never_disabled_for_want_of_a_radio(client, card):
    tci = row(page(client.get("/")), "tci")
    assert "disabled" not in tci and "TCI is Off" in tci
    assert "Initialize page" not in tci
    tci_on(card, serving=False, mode="failed")
    assert "disabled" not in row(page(client.get("/")), "tci")


def test_the_row_with_a_radio_names_it_its_place_and_where_clients_connect(client, card):
    tci_on(card)
    tci = words(client.get("/"))
    tci = row(tci, "tci")
    assert "QRP Labs QMX+ · USB · in the program, TCI server tx-500mp.local:40001" in tci
    assert '<input type="hidden" name="mode" value="standby">' in tci


def test_the_row_names_the_hat_radio(client, card):
    tci_on(card)
    card.state_value["tci"].update(name="Lab599 TX-500MP", cat_device="/dev/ttySC1", place="radio B")
    assert "Lab599 TX-500MP · Digirig Zero · Radio B · in the program" in row(words(client.get("/")), "tci")


def test_a_failed_tci_shows_its_reason_once(client, card):
    tci_on(card, mode="failed")
    card.state_value["modes"]["tci_error"] = "tci-run: rigctld did not answer"
    text = page(client.get("/"))
    assert "tci-run: rigctld did not answer" in row(text, "tci")
    assert ("state", True) in card.calls


def test_the_note_says_only_one_holds_the_radio(client):
    assert "Only one holds the radio" in page(client.get("/"))


# The switch

def test_switching_tci_on_needs_no_radio_chosen_first(client, card):
    r = client.post("/mode", data={"mode": "tci"})
    assert r.status_code == 200
    assert ("set_mode", "tci") in card.calls


def test_the_notice_after_switching_on_names_the_radio(client, card):
    tci_on(card)
    r = client.post("/mode", data={"mode": "tci"})
    assert "TCI is On. QRP Labs QMX+ · USB." in words(r)


def test_the_notice_after_switching_on_with_no_radio(client, card):
    tci_on(card, serving=False)
    r = client.post("/mode", data={"mode": "tci"})
    assert "TCI is On. No radio set: see the Radio tab." in words(r)


def test_other_modes_keep_their_notices(client, card):
    r = client.post("/mode", data={"mode": "standby"})
    assert "notice" not in page(r)


def test_a_failed_set_mode_is_said(client, card):
    card.results["set_mode"] = Result(False, "", "set-mode: the TCI server cannot be started")
    assert "the TCI server cannot be started" in page(client.post("/mode", data={"mode": "tci"}))


# The tabs

def test_the_tci_tab_is_shown_only_while_tci_is_on_or_failed(client, card):
    assert "TCI" not in tab_labels(page(client.get("/")))
    tci_on(card)
    assert tab_labels(page(client.get("/"))) == ["Main", "Wi-Fi", "Sound", "Radio", "TCI", "Update"]
    tci_on(card, mode="failed")
    assert "TCI" in tab_labels(page(client.get("/")))
    card.state_value["modes"]["tci"] = "inactive"
    assert "TCI" not in tab_labels(page(client.get("/")))


def test_the_tab_order(make_client, card):
    tci_on(card)
    card.state_value["modes"]["bridge"] = "failed"
    card.state_value["tailscale"].update(switch=True)
    card.state_value["ssh"].update(offered=True, user="pi", on=True)
    labels = tab_labels(page(make_client(emulator_ready=True).get("/")))
    assert labels[:6] == ["Main", "Wi-Fi", "Sound", "Radio", "TCI", "Initialize"]
    assert labels.index("Tailscale") < labels.index("qFT8")
    assert labels[-1] == "qFT8" or labels[-1] == "SSH"
    assert labels.index("qFT8") < labels.index("SSH") if "SSH" in labels else True


# The qFT8 tab's rule

def test_the_qft8_tab_is_hidden_with_the_bridge_off_and_qft8_installed(client):
    assert "qFT8" not in tab_labels(page(client.get("/")))


def test_the_qft8_tab_is_shown_while_the_bridge_is_on_or_failed(client, card):
    for state in ("active", "failed"):
        card.state_value["modes"]["bridge"] = state
        assert "qFT8" in tab_labels(page(client.get("/"))), state


def test_the_qft8_tab_is_shown_when_qft8_is_not_installed(client, card):
    card.state_value["qft8"].update(installed=False, version="")
    assert "qFT8" in tab_labels(page(client.get("/")))


def test_the_qft8_tab_is_shown_while_a_fetch_is_busy(client, card):
    for fetch in ("downloading", "checking", "installing", "removing"):
        card.state_value["qft8"]["fetch"] = fetch
        assert "qFT8" in tab_labels(page(client.get("/"))), fetch


def test_the_qft8_page_keeps_its_tab_when_opened_by_address(client):
    text = page(client.get("/qft8"))
    assert 'aria-current="page">qFT8<' in text


# The TCI tab

def test_the_tab_when_tci_is_off_has_no_form(client, card):
    r = client.get("/tci")
    assert r.status_code == 200
    text = words(r)
    assert "TCI is off: switch it on on the Main page." in text
    assert "<form" not in text
    assert '<nav class="tabs">' in text


def test_serving_and_the_address(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    assert re.search(r"Serving\s*</span>\s*<span>QRP Labs QMX\+ · USB</span>", text)
    assert re.search(r"In the program\s*</span>\s*<span>TCI server tx-500mp.local:40001", text)
    assert 'aria-current="page">TCI<' in text


def test_no_radio_set_says_so_and_where_to_set_it(client, card):
    tci_on(card, serving=False)
    text = words(client.get("/tci"))
    assert re.search(r"Serving\s*</span>\s*<span>no radio set</span>", text)
    assert "Set the radio on the Radio tab." in text


def test_a_saved_radio_that_is_not_served_is_not_called_unset(client, card):
    waiting(card, "no sound card is set")
    text = words(client.get("/tci"))
    assert "<span>not served: no sound card is set</span>" in text and "Set the radio on the Radio tab." in text
    assert "not served: no sound card is set · see the" in row(words(client.get("/")), "tci")
    waiting(card)       # its cable is unplugged
    text = words(client.get("/tci"))
    assert "<span>waiting for QRP Labs QMX+ · USB</span>" in text
    assert "no radio set" not in text and "Set the radio on the Radio tab." not in text
    assert "TCI is On. Waiting for QRP Labs QMX+ · USB: see the Radio tab." in words(
        client.post("/mode", data={"mode": "tci"}))


def test_the_radio_boxes_and_their_routes_are_gone(client, card):
    for serving in (True, False):
        tci_on(card, serving=serving)
        text = words(client.get("/tci"))
        for gone in ("Detected radios", "Choose radio", "Detect again", "radio detection", "recognised"):
            assert gone not in text, gone
    for path in ("/tci/choose", "/tci/detect"):
        assert client.post(path, data={"choice": "auto"}).status_code == 404, path
        assert client.get(path).status_code == 404, path
