"""The TCI server on the pages: its row and switch on the Main page, one of
the modes with the bridge (only one holds the radio), and its radio, chosen
on the Initialize page (shown on every card for it)."""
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


def chosen(card, model="qmx"):
    card.state_value["tci"] = {"model": model, "cat_device": QMX_PORT, "cat_baud": 115200,
                               "chosen": True}
    card.state_value["ports"].append({"path": QMX_PORT, "label": "QMX Transceiver", "present": True})


def select(text, name):
    m = re.search(r'<select[^>]*name="%s".*?</select>' % name, text, re.S)
    assert m, name
    return m.group(0)


# The Main page's row

def test_the_tci_row_without_a_radio_sends_you_to_the_initialize_page(client, card):
    tci = row(page(client.get("/")), "tci")
    assert "TCI Server" in tci and "TCI is Off" in tci
    assert "for JTDX, WSJT-X Improved, MSHV and other TCI programs" in tci
    assert 'choose its radio on the <a href="/initialize">Initialize page</a>' in tci
    assert "disabled" in tci


def test_the_tci_row_with_a_radio_names_it_and_where_clients_connect(client, card):
    chosen(card)
    tci = row(page(client.get("/")), "tci")
    assert "QRP Labs QMX+" in tci
    assert "tx-500mp.local:40001" in tci
    assert "disabled" not in tci
    assert '<input type="hidden" name="mode" value="tci">' in tci


def test_tci_on(client, card):
    chosen(card)
    card.state_value["modes"]["tci"] = "active"
    text = page(client.get("/"))
    tci = row(text, "tci")
    assert "TCI is On" in tci
    assert '<input type="hidden" name="mode" value="standby">' in tci
    assert "TCI is On" in text.split('<table class="modes">')[0]      # the line under the title
    assert "Bridge is Off" in row(text, "bridge")


def test_a_failed_tci_shows_its_reason_once(client, card):
    chosen(card)
    card.state_value["modes"].update(tci="failed", tci_error="tci-run: rigctld did not answer")
    text = page(client.get("/"))
    assert "tci-run: rigctld did not answer" in row(text, "tci")
    assert ("state", True) in card.calls


def test_the_note_says_only_one_holds_the_radio(client):
    assert "Only one holds the radio" in page(client.get("/"))


# The switch

def test_switching_tci_on(client, card):
    chosen(card)
    r = client.post("/mode", data={"mode": "tci"})
    assert r.status_code == 200
    assert ("set_mode", "tci") in card.calls


def test_tci_cannot_be_switched_on_without_a_radio(client, card):
    r = client.post("/mode", data={"mode": "tci"})
    assert r.status_code == 400
    assert "Choose the TCI Server's radio on the Initialize page first." in words(r)
    assert not any(c[0] == "set_mode" for c in card.calls)


def test_a_failed_set_mode_is_said(client, card):
    chosen(card)
    card.results["set_mode"] = Result(False, "", "set-mode: the TCI server cannot be started")
    assert "the TCI server cannot be started" in page(client.post("/mode", data={"mode": "tci"}))


# The Initialize page's form

def test_the_tci_form_offers_the_radios_tci_can_serve_and_the_ports(client, card):
    card.state_value["models"].append({"id": "plain", "name": "No TCI", "default_baud": 9600,
                                       "bauds": [9600], "qft8_radio_type": "", "notes": [],
                                       "tci_driver": "", "emulator": True})
    chosen(card)
    text = page(client.get("/initialize"))
    models = select(text, "tci_model")
    assert "QRP Labs QMX+" in models and "Lab599 TX-500MP" in models and "No TCI" not in models
    assert re.search(r'<option value="qmx" selected>', models)
    ports = select(text, "tci_port")
    assert re.search(r'<option value="%s" selected>' % re.escape(QMX_PORT), ports)
    assert 'action="/initialize/tci"' in text


def test_the_tci_form_with_nothing_chosen_asks_for_the_port(client, card):
    text = page(client.get("/initialize"))
    assert '<option value="" selected>choose the radio\'s port</option>' in select(text, "tci_port")


def test_saving_the_tci_radio_uses_the_profiles_baud(client, card):
    r = client.post("/initialize/tci", data={"tci_model": "qmx", "tci_port": QMX_PORT})
    assert r.status_code == 200
    assert ("tci_save", "qmx", QMX_PORT, 115200) in card.calls
    assert "Saved." in page(r)
    assert ("state", False) in card.calls[card.calls.index(("tci_save", "qmx", QMX_PORT, 115200)):]


def test_saving_while_tci_is_on_says_it_was_restarted(client, card):
    card.state_value["modes"]["tci"] = "active"
    r = client.post("/initialize/tci", data={"tci_model": "qmx", "tci_port": QMX_PORT})
    assert "Saved. The TCI Server was restarted with this radio." in page(r)


def test_a_radio_tci_cannot_serve_is_refused(client, card):
    card.state_value["models"][1]["tci_driver"] = ""
    r = client.post("/initialize/tci", data={"tci_model": "qmx", "tci_port": QMX_PORT})
    assert r.status_code == 400
    assert not any(c[0] == "tci_save" for c in card.calls)
    r = client.post("/initialize/tci", data={"tci_model": "nosuch", "tci_port": QMX_PORT})
    assert r.status_code == 400


def test_a_failed_save_is_said(client, card):
    card.results["tci_save"] = Result(False, "", "tci-save: /x is not a listed serial port")
    r = client.post("/initialize/tci", data={"tci_model": "qmx", "tci_port": "/x"})
    assert "is not a listed serial port" in page(r)
