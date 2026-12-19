"""The TCI server on the pages: its row and switch on the Main page, the TCI
tab (what was found, the radio choice, Detect again), the qFT8 tab's rule and
the sudoers rules the pages need."""
import html
import re
from pathlib import Path

from link705web.card import Result

QMX_PORT = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"
CP_PORT = "/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_709d3b5f-if00-port0"
REPO = Path(__file__).resolve().parents[2]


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


def entry(port, place, label, profile, how, detail=""):
    return {"port": port, "place": place, "label": label, "profile": profile, "how": how,
            "detail": detail}


FOUND = [   # the shapes tci/link705tci/detect.py writes
    entry(QMX_PORT, "usb", "QMX_Transceiver", "qmx", "usb-name"),
    entry("/dev/ttySC0", "radio A", "Digirig Zero · radio A", "tx500mp", "answered", "ID019; at 9600"),
    entry("/dev/ttySC1", "radio B", "Digirig Zero · radio B", "", "no answer"),
    entry(CP_PORT, "usb", "CP2102N …709d3b5f", "", "no answer"),
    entry("/dev/serial/by-id/usb-GPS", "usb", "GPS unit", "", "gps", "NMEA at 9600"),
    entry("/dev/serial/by-id/usb-Odd", "usb", "Odd", "", "unknown radio", "ID999; at 9600"),
    entry("/dev/serial/by-id/usb-Bad", "usb", "Bad", "", "could not open", "error at 9600: [Errno 13] denied"),
    entry("/dev/serial/by-id/usb-Busy", "usb", "Busy", "", "busy", ""),
]


def tci_on(card, serving="qmx", pin="", found=True, mode="active"):
    """TCI on, serving the QMX+ on USB (serving=None: no radio found)."""
    card.state_value["modes"]["tci"] = mode
    t = card.state_value["tci"]
    t.update(pin=pin, found=list(FOUND) if found else [], found_at=1766059440 if found else None)
    if serving:
        t.update(model=serving, cat_device=QMX_PORT, cat_baud=115200, chosen=True,
                 how="usb-name", place="usb")


def select_values(text):
    m = re.search(r'<form[^>]*action="/tci/choose".*?</form>', text, re.S)
    assert m
    return re.findall(r'<input[^>]*type="radio"[^>]*>', m.group(0)), m.group(0)


def radios(text):
    inputs, _ = select_values(text)
    return [(re.search(r'value="([^"]*)"', i).group(1), " checked" in i) for i in inputs]


# The Main page's row

def test_the_row_without_a_radio_says_none_was_found_while_tci_is_on(client, card):
    tci_on(card, serving=None)
    tci = row(page(client.get("/")), "tci")
    assert "TCI is On" in tci
    assert 'no radio found · see the <a href="/tci">TCI tab</a>' in tci
    assert "for JTDX, WSJT-X Improved, MSHV and other TCI programs" in tci


def test_the_switch_is_never_disabled_for_want_of_a_radio(client, card):
    tci = row(page(client.get("/")), "tci")
    assert "disabled" not in tci and "TCI is Off" in tci
    assert "Initialize page" not in tci
    tci_on(card, serving=None, mode="failed")
    assert "disabled" not in row(page(client.get("/")), "tci")


def test_the_row_with_a_radio_names_it_its_place_and_where_clients_connect(client, card):
    tci_on(card)
    tci = words(client.get("/"))
    tci = row(tci, "tci")
    assert "QRP Labs QMX+ · USB · in the program, TCI server tx-500mp.local:40001" in tci
    assert '<input type="hidden" name="mode" value="standby">' in tci


def test_the_row_names_the_hat_radio(client, card):
    tci_on(card, serving="tx500mp")
    card.state_value["tci"].update(cat_device="/dev/ttySC1", place="radio B")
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
    tci_on(card, serving=None)
    r = client.post("/mode", data={"mode": "tci"})
    assert "TCI is On. No radio found: see the TCI tab." in words(r)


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
    assert tab_labels(page(client.get("/"))) == ["Main", "Wi-Fi", "Sound", "TCI", "Update"]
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
    assert labels[:5] == ["Main", "Wi-Fi", "Sound", "TCI", "Initialize"]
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
    assert re.search(r"Serving\s*</span>\s*<span>QRP Labs QMX\+ · USB · recognised by its USB name", text)
    assert re.search(r"In the program\s*</span>\s*<span>TCI server tx-500mp.local:40001", text)
    assert 'aria-current="page">TCI<' in text


def test_nothing_serving_says_so(client, card):
    tci_on(card, serving=None)
    text = words(client.get("/tci"))
    assert re.search(r"Serving\s*</span>\s*<span>no radio found", text)


def test_the_found_list_lines_under_detected_radios(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    assert "<h2>Detected radios</h2>" in text and "Found when TCI" not in text
    assert "<h2>Choose radio for TCI server</h2>" in text and "<h2>Radio</h2>" not in text
    assert re.search(r"QRP Labs QMX\+\s*</td>\s*<td>USB\s*·?\s*QMX_Transceiver\s*</td>\s*<td>recognised by its USB name", text)
    assert re.search(r"Lab599 TX-500MP\s*</td>\s*<td>Digirig Zero · Radio A\s*</td>\s*<td>answered · ID019; at 9600", text)
    assert re.search(r"—\s*</td>\s*<td>Digirig Zero · Radio B\s*</td>\s*<td>no answer\s*</td>", text)
    assert "Radio A · Radio A" not in text and "Digirig Zero · Radio A · " not in text
    assert re.search(r"—\s*</td>\s*<td>USB\s*·?\s*CP2102N …709d3b5f\s*</td>\s*<td>no answer", text)


def test_the_found_list_empty(client, card):
    tci_on(card, found=False)
    assert "Nothing was found yet" in words(client.get("/tci"))


def test_the_choice_lists_only_confirmed_radios(client, card):
    tci_on(card)
    text = page(client.get("/tci"))
    assert radios(text) == [("auto", True), ("qmx@%s" % QMX_PORT, False), ("tx500mp@/dev/ttySC0", False)]
    t = words(client.get("/tci"))
    assert "Automatic: first USB radio, then Radio A, then Radio B" in t
    assert "QRP Labs QMX+ (USB)" in t and "Lab599 TX-500MP (Digirig Zero · Radio A)" in t
    assert "GPS unit" not in select_values(page(client.get("/tci")))[1]


def test_the_current_pin_is_checked(client, card):
    tci_on(card, pin="tx500mp@/dev/ttySC0")
    assert radios(page(client.get("/tci"))) == [
        ("auto", False), ("qmx@%s" % QMX_PORT, False), ("tx500mp@/dev/ttySC0", True)]


def test_a_pin_that_is_not_in_the_list_is_shown_checked_as_not_found(client, card):
    tci_on(card, pin="qmx@/dev/serial/by-id/gone")
    text = page(client.get("/tci"))
    assert radios(text)[0] == ("auto", False)
    assert ("qmx@/dev/serial/by-id/gone", True) in radios(text)
    assert [v for v, c in radios(text) if c] == ["qmx@/dev/serial/by-id/gone"]
    assert "QRP Labs QMX+ (USB) · not found" in words(client.get("/tci"))


def test_a_pinned_radio_not_found_while_waiting_shows_no_radio_and_the_pin(client, card):
    tci_on(card, serving=None, pin="tx500mp@/dev/ttySC0", found=False)
    text = words(client.get("/tci"))
    assert re.search(r"Serving\s*</span>\s*<span>no radio found", text)
    assert "Lab599 TX-500MP (Digirig Zero · Radio A) · not found" in text
    assert [v for v, c in radios(page(client.get("/tci"))) if c] == ["tx500mp@/dev/ttySC0"]
    assert 'no radio found · see the <a href="/tci">TCI tab</a>' in row(page(client.get("/")), "tci")


def test_a_pin_not_found_cannot_be_saved_as_a_choice(client, card):
    tci_on(card, pin="qmx@/dev/serial/by-id/gone")
    r = client.post("/tci/choose", data={"choice": "qmx@/dev/serial/by-id/gone"})
    assert r.status_code == 400


def test_a_usb_radio_with_no_sound_card_is_told_so_not_as_the_hat(client, card):
    tci_on(card)
    card.state_value["tci"]["found"].append(
        entry("/dev/serial/by-id/usb-NoCard", "usb", "NoCard", "qmx", "no sound card",
              "no sound card found next to it"))
    text = words(client.get("/tci"))
    assert re.search(r"USB · NoCard\s*</td>\s*<td>no sound card found next to it\s*</td>", text)
    assert "Digirig Zero sound card missing" not in text


def test_save_auto(client, card):
    tci_on(card)
    r = client.post("/tci/choose", data={"choice": "auto"})
    assert r.status_code == 200
    assert ("tci_save", "auto") in card.calls
    assert "Saved. The TCI Server was restarted with this radio." in page(r)
    assert ("state", False) in card.calls[card.calls.index(("tci_save", "auto")):]


def test_save_a_radio(client, card):
    tci_on(card)
    client.post("/tci/choose", data={"choice": "tx500mp@/dev/ttySC0"})
    assert ("tci_save", "tx500mp@/dev/ttySC0") in card.calls


def test_save_while_failed_says_just_saved(client, card):
    tci_on(card, mode="failed")
    assert "Saved." in page(client.post("/tci/choose", data={"choice": "auto"}))
    assert "restarted" not in page(client.post("/tci/choose", data={"choice": "auto"}))


def test_a_bad_choice_is_refused_with_400(client, card):
    tci_on(card)
    for bad in ("", "nosuch", "qmx@/dev/ttyUSB9", "tx500mp@/dev/ttySC1", "qmx", "auto ", "AUTO",
                "unknown@/dev/serial/by-id/usb-Odd", "tx500mp@/dev/serial/by-id/usb-Odd",
                "--help", "auto\nauto"):
        r = client.post("/tci/choose", data={"choice": bad})
        assert r.status_code == 400, bad
        assert 'class="notice error"' in page(r)
    assert client.post("/tci/choose", data={}).status_code == 400
    assert card.named("tci_save") == []


def test_a_failed_save_is_said(client, card):
    tci_on(card)
    card.results["tci_save"] = Result(False, "", "tci-save: press Detect again first")
    assert "press Detect again first" in page(client.post("/tci/choose", data={"choice": "auto"}))


def test_choosing_while_tci_is_off_does_nothing(client, card):
    r = client.post("/tci/choose", data={"choice": "auto"})
    assert "TCI is off" in words(r)
    assert card.named("tci_save") == []


def test_detect_again_warns_and_posts(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    assert 'action="/tci/detect"' in text
    assert ("Asks every radio port which radio is on it. A program using TCI is cut off for a few "
            "seconds. Opening a port can key a radio for a moment: use a dummy load the first time.") in text


def test_detect_again_names_the_radio_found(client, card):
    tci_on(card)
    r = client.post("/tci/detect")
    assert r.status_code == 200
    assert card.named("tci_detect") == [("tci_detect",)]
    assert "Found QRP Labs QMX+ · USB." in words(r)


def test_detect_again_with_no_radio(client, card):
    tci_on(card, serving=None)
    assert "No radio found." in words(client.post("/tci/detect"))


def test_detect_again_failing_is_said(client, card):
    tci_on(card)
    card.results["tci_detect"] = Result(False, "", "tci-detect: another detection is running")
    assert "another detection is running" in page(client.post("/tci/detect"))


def test_detect_again_while_tci_is_off_runs_nothing(client, card):
    r = client.post("/tci/detect")
    assert "TCI is off" in words(r)
    assert card.named("tci_detect") == []


def test_posts_need_the_cards_own_origin(client, card):
    tci_on(card)
    for path, data in (("/tci/detect", {}), ("/tci/choose", {"choice": "auto"})):
        assert client.post(path, data=data, headers={"Origin": "http://evil.example"}).status_code == 403
        assert client.post(path, data=data, headers={"Origin": None}).status_code == 403
    assert card.named("tci_detect") == [] and card.named("tci_save") == []


def test_a_button_address_loaded_again_leads_back_to_the_tab(client, card):
    tci_on(card)
    for path in ("/tci/detect", "/tci/choose"):
        r = client.get(path)
        assert r.status_code == 303 and r.headers["Location"] == "/tci"


# The sudoers rules the pages need

def test_the_sudoers_rules_for_the_tci_helpers():
    rules = [l for l in (REPO / "deploy/link705-web.sudoers").read_text().splitlines()
             if l.startswith("link705web")]
    pre = "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/"
    assert pre + "tci-detect --again" in rules
    assert pre + "tci-save" in rules
    assert not [r for r in rules if r.endswith("tci-detect")]


def test_the_how_column_tells_each_outcome_apart(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    for port, how in (("USB · Odd", "answered, but not a radio it knows · ID999; at 9600"),
                      ("USB · Bad", "could not be opened · error at 9600: [Errno 13] denied"),
                      ("USB · Busy", "in use by another program")):
        assert re.search(re.escape(port) + r"\s*</td>\s*<td>" + re.escape(how) + r"\s*</td>", text), port


def test_a_gps_is_not_listed_among_the_radios_ports(client, card):
    tci_on(card)
    text = words(client.get("/tci"))
    assert "GPS unit" not in text and "a GPS, left alone" not in text
    assert "USB · Odd" in text


def test_the_radio_choices_are_one_per_row_like_the_wifi_list(client, card):
    tci_on(card)
    html = client.get("/tci").get_data(as_text=True)
    form = html[html.index('action="/tci/choose"'):]
    form = form[:form.index("</form>")]
    assert '<fieldset class="picks">' in form
    radios = re.findall(r'<label class="pick"><input type="radio" name="choice"', form)
    assert len(radios) == form.count('type="radio"') >= 2
    assert 'class="check"' not in form


def test_the_detectors_notes_are_shown(client, card):
    tci_on(card, serving=None, found=False)
    card.state_value["tci"].update(found_at=1766059440, notes=["Digirig Zero sound card missing"])
    text = words(client.get("/tci"))
    assert "Nothing was found." in text and "Nothing was found yet" not in text
    assert "Digirig Zero sound card missing" in text
    tci_on(card)
    card.state_value["tci"]["notes"] = ["Digirig Zero sound card missing"]
    assert "Digirig Zero sound card missing" in words(client.get("/tci"))
