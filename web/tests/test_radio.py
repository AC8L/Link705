"""The Radio tab: when it is shown, its status line, its fields as TCIBridge's
own page has them, Save and Detect with their refusals, and the sudoers rules
they need."""
import html
import re
from pathlib import Path

import pytest

from link705web.card import TIMED_OUT, Card, NothingFound, Refused, Result

REPO = Path(__file__).resolve().parents[2]
QMX_PORT = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"
LONG_PORT = ("/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
             "709d3b5fcc29f111ba05a67efa551895-if00-port0")
HAT_A, HAT_B = "/run/link705-tci/ports/Digirig_Zero-Radio_A", "/run/link705-tci/ports/Digirig_Zero-Radio_B"
HAT_SOUND = "DigirigZero (plughw:DigirigZero,0)"
SHOWN = ["[1] Hamlib Dummy", "[2057] QRPLabs QMX", "[2060] Lab599 TX-500MP", "[3073] Icom IC-7300",
         '[3099] Maker <b>"X" & Y']
MODELS = ("1\tHamlib Dummy\n2057\tQRPLabs QMX\n2060\tLab599 TX-500MP\n3073\tIcom IC-7300\n"
          "3099\tMaker <b>\"X\" & Y\n")
SAVED = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1",
         "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}
QMX = {"rig_model": 2057, "rig_name": "QRP Labs QMX+", "serial_port": QMX_PORT,
       "baud_rate": 115200, "ptt_type": "RIG", "audio_device": "Transceiver"}
GOOD = {"model": "[2060] Lab599 TX-500MP", "port": "/dev/ttySC1", "baud": "9600", "ptt": "RIG",
        "audio": "DigirigZero"}
OFF = ("The Radio tab is for the TCI Server, Varanny and Hamlib Streaming: switch one of them on on the "
       "Main page.")
MODEL_TEXT = "Choose a radio model from the list."
PORT_TEXT = "Choose one of the ports listed."
SOUND_TEXT = "Choose one of the sound cards listed."
HAT_TEXT = "The Digirig Zero's sound card goes with Radio A or Radio B."
VALUE_TEXT = "It did not work."


@pytest.fixture
def client(make_client, tmp_path):
    models = tmp_path / "hamlib-models.txt"
    models.write_text(MODELS)
    return make_client(models_file=str(models))


def page(r):
    return r.get_data(as_text=True)


def words(r):
    return html.unescape(page(r))


def notice(r):
    m = re.search(r'<p class="notice ([a-z]+)">(.*?)</p>', words(r), re.S)
    return (m.group(1), m.group(2)) if m else None


def tab_labels(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="[^"]*"[^>]*>([^<]*)</a>', nav)


def on(card, mode="tci", word="active", saved=SAVED, problem=""):
    """The mode on, with this radio saved ({}: none) and the hat, a USB port
    and three sound cards there."""
    card.state_value["modes"][mode] = word
    card.state_value["radio_tab"] = {
        "saved": dict(saved),
        "ports": [{"value": LONG_PORT, "label": LONG_PORT.replace("/dev/serial/by-id", "/run/link705-tci/ports")},
                  {"value": "/dev/ttySC0", "label": HAT_A}, {"value": "/dev/ttySC1", "label": HAT_B}],
        "sounds": [{"value": "Device", "label": "USB Audio Device (plughw:Device,0)"},
                   {"value": "DigirigZero", "label": HAT_SOUND},
                   {"value": "Transceiver", "label": "QMX Transceiver (plughw:Transceiver,0)"}],
        "problem": problem}


def select(text, name):
    """A list's [(value, text, selected)]."""
    m = re.search(r'<select name="%s"[^>]*>(.*?)</select>' % name, text, re.S)
    assert m, name
    return [(html.unescape(v), html.unescape(t), bool(s)) for v, s, t in
            re.findall(r'<option value="([^"]*)"( selected)?>(.*?)</option>', m.group(1), re.S)]


def selected(text, name):
    return [v for v, _, s in select(text, name) if s]


def model_chosen(text):
    """The model list's selected line, as it is shown ("" for the empty one)."""
    return [t for _, t, s in select(text, "model") if s]


def rig_status(r):
    return html.unescape(re.search(r'<p class="rig-status" id="rig_status">([^<]*)</p>', page(r)).group(1))


# When it is shown

@pytest.mark.parametrize("word", ["active", "failed"])
@pytest.mark.parametrize("mode", ["tci", "varanny", "hamlib"])
def test_the_radio_tab_is_shown_while_a_service_that_uses_it_is_on_or_failed(client, card, mode, word):
    on(card, mode, word)
    assert "Radio" in tab_labels(page(client.get("/")))
    text = page(client.get("/radio"))
    assert 'aria-current="page">Radio<' in text and 'action="/radio/save"' in text


def test_the_radio_tab_is_hidden_in_standby_and_for_the_qft8_bridge(client, card):
    assert "Radio" not in tab_labels(page(client.get("/")))
    card.state_value["modes"]["bridge"] = "active"
    assert "Radio" not in tab_labels(page(client.get("/")))
    assert "<form" not in page(client.get("/radio"))


def test_the_tab_order(client, card):
    on(card)
    assert tab_labels(page(client.get("/radio"))) == ["Main", "Wi-Fi", "Sound", "Radio", "TCI", "Update"]
    card.state_value["modes"].update(tci="inactive", varanny="active")
    assert tab_labels(page(client.get("/radio"))) == ["Main", "Wi-Fi", "Sound", "Radio", "Varanny", "Update"]
    card.state_value["modes"].update(varanny="inactive", hamlib="active")
    assert tab_labels(page(client.get("/radio"))) == ["Main", "Wi-Fi", "Sound", "Radio", "Hamlib", "Update"]


def test_the_page_when_all_are_off_has_no_form(client):
    r = client.get("/radio")
    assert r.status_code == 200 and OFF in words(r)
    assert "<form" not in page(r) and '<nav class="tabs">' in page(r)


# The fields

def test_the_heading_the_fields_and_the_buttons_are_those_of_tcibridges_page(client, card):
    on(card)
    raw = page(client.get("/radio"))
    text = html.unescape(raw)
    assert "<h2>Radio Configuration</h2>" in raw
    assert re.findall(r'<label class="field">([^<\n]*)', text) == [
        "Filter Radio Models", "Transceiver Model (Hamlib)", "Serial / CAT Port", "CAT Baud Rate", "PTT Method",
        "USB Audio Interface"]
    assert re.findall(r'<button class="btn[^"]*">([^<]*)<', text) == ["Save & Apply Settings", "Detect"]
    # The heading, the status line and the fields, in his page's order.
    order = [raw.index(part) for part in ("<h2>", 'id="rig_status"', 'id="rig_search"', 'id="rig_model"',
                                          'name="port"', 'name="baud"', 'name="ptt"', 'name="audio"')]
    assert order == sorted(order)


def test_the_filter_field_has_his_example_in_it_and_is_not_sent(client, card):
    on(card)
    raw = page(client.get("/radio"))
    field = re.search(r'<input type="text" id="rig_search"[^>]*>', raw).group(0)
    assert 'placeholder="Type brand or model (e.g. IC-7300, FT-991A)..."' in field
    assert " name=" not in field and "required" not in field
    # The filter and the status line's refresh are in a file of the pages' own.
    assert '<script src="/static/radio.js" defer></script>' in raw
    assert "<script>" not in raw and " onchange=" not in raw and " oninput=" not in raw


def test_the_script_is_served_and_asks_the_status_every_two_seconds(client):
    r = client.get("/static/radio.js")
    assert r.status_code == 200
    text = r.get_data(as_text=True)
    assert '"/radio/status"' in text and "2000" in text and '"Rig Status: "' in text


def test_the_model_list_has_every_model_and_the_saved_one_chosen(client, card):
    on(card)
    raw = page(client.get("/radio"))
    assert [(v, t) for v, t, _ in select(raw, "model")] == [
        (line.split("\t")[0], shown) for line, shown in zip(MODELS.splitlines(), SHOWN)]
    assert model_chosen(raw) == ["[2060] Lab599 TX-500MP"]
    assert "<b>" not in raw


def test_the_model_is_named_as_the_list_names_it_else_as_it_was_saved(client, card):
    on(card, saved=QMX)
    assert model_chosen(page(client.get("/radio"))) == ["[2057] QRPLabs QMX"]
    # A saved model the list does not have is a line of its own, the first.
    on(card, saved=dict(QMX, rig_model=9999, rig_name="Some Radio"))
    text = page(client.get("/radio"))
    assert select(text, "model")[0] == ("9999", "[9999] Some Radio", True) and len(select(text, "model")) == 6
    unnamed = dict(QMX, rig_model=9999)
    del unnamed["rig_name"]
    on(card, saved=unnamed)
    assert model_chosen(page(client.get("/radio"))) == ["[9999]"]


def test_a_card_without_the_model_list_still_draws_the_tab(make_client, card, tmp_path):
    on(card)
    r = make_client(models_file=str(tmp_path / "none")).get("/radio")
    assert r.status_code == 200 and select(page(r), "model") == [("2060", "[2060] Lab599 TX-500MP", True)]


def test_lines_of_the_model_list_that_are_not_models_are_left_out(make_client, card, tmp_path):
    f = tmp_path / "list"
    f.write_bytes(b"# x\n2057\tQMX\n0\tzero\n12\n7\t\nabc\tNo\n123456\tLong\n5\ta\tb\n9\tM\xffk\n")
    on(card)
    raw = page(make_client(models_file=str(f)).get("/radio"))
    assert [t for _, t, _ in select(raw, "model")][1:] == ["[2057] QMX", "[9] M\ufffdk"]


def test_the_baud_rates_and_ptt_methods_are_his(client, card):
    on(card)
    text = page(client.get("/radio"))
    assert [(v, t) for v, t, _ in select(text, "baud")] == [
        (b, b + " bps") for b in ("4800", "9600", "19200", "38400", "57600", "115200")]
    assert [(v, t) for v, t, _ in select(text, "ptt")] == [
        ("RIG", "CAT Command (RIG)"), ("RTS", "RTS Line"), ("DTR", "DTR Line"), ("NONE", "VOX / None")]


def test_the_saved_port_and_sound_card_are_selected(client, card):
    on(card, saved=dict(SAVED, baud_rate=19200, ptt_type="DTR"))
    text = page(client.get("/radio"))
    # A port and a sound card are shown whole, as TCIBridge's page shows them.
    assert [t for _, t, _ in select(text, "port")] == [
        "/run/link705-tci/ports/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_"
        "709d3b5fcc29f111ba05a67efa551895-if00-port0", HAT_A, HAT_B]
    assert select(text, "audio") == [("Device", "USB Audio Device (plughw:Device,0)", False),
                                     ("DigirigZero", HAT_SOUND, True),
                                     ("Transceiver", "QMX Transceiver (plughw:Transceiver,0)", False)]
    assert (selected(text, "port"), selected(text, "baud"), selected(text, "ptt")) == (
        ["/dev/ttySC1"], ["19200"], ["DTR"])


def test_a_saved_port_that_is_unplugged_is_still_selected(client, card):
    on(card, saved=QMX)
    card.state_value["radio_tab"]["ports"].append({"value": QMX_PORT, "label": QMX_PORT})
    assert selected(page(client.get("/radio")), "port") == [QMX_PORT]


def test_a_saved_port_that_is_not_offered_leaves_the_field_empty(client, card):
    on(card, saved=dict(SAVED, serial_port="/dev/serial/by-id/usb-GPS"))   # the GPS's now
    text = page(client.get("/radio"))
    assert selected(text, "port") == [""] and "usb-GPS" not in text


@pytest.mark.parametrize("missing", [False, True])
def test_with_nothing_saved_the_fields_are_empty(client, card, missing):
    on(card, saved={})
    if missing:         # a card-state without the part
        del card.state_value["radio_tab"]
    r = client.get("/radio")
    text = page(r)
    assert r.status_code == 200
    for name in ("model", "port", "baud", "ptt", "audio"):
        assert select(text, name)[0] == ("", "", True) and selected(text, name) == [""], name
    assert "Not served" not in text


def test_the_problem_line(client, card):
    on(card, saved=dict(SAVED, audio_device=""), problem="no sound card is set")
    assert "Not served: no sound card is set." in words(client.get("/radio"))
    on(card)
    assert "Not served" not in words(client.get("/radio"))


def test_tcibridge_serving_the_radio_is_not_called_not_served(client, card):
    on(card, saved=dict(SAVED, audio_device=""), problem="no sound card is set")
    card.state_value["tcibridge"].update(installed=True, chosen=True, present=True)
    assert "Not served" not in words(client.get("/radio"))
    card.state_value["modes"].update(tci="inactive", varanny="active")     # Varanny cannot serve it
    assert "Not served: no sound card is set." in words(client.get("/radio"))


# Save

@pytest.mark.parametrize("typed, sent", [
    ("[2057] QRP Labs QMX/QMX+", "2057"), ("2057", "2057"), (" [2057] ", "2057"), ("[2060] Icom IC-7300", "2060")])
def test_save_calls_the_helper_with_the_five_values(client, card, typed, sent):
    on(card)
    r = client.post("/radio/save", data=dict(GOOD, model=typed, port="/dev/ttySC0", baud="19200", ptt="NONE"))
    assert r.status_code == 200
    call = ("radio_set", sent, "/dev/ttySC0", "19200", "NONE", "DigirigZero")
    assert card.named("radio_set") == [call]
    assert ("state", False) in card.calls[card.calls.index(call):]


@pytest.mark.parametrize("mode, who", [("tci", "The TCI Server"), ("varanny", "Varanny"),
                                       ("hamlib", "Hamlib Streaming")])
def test_save_says_what_was_restarted(client, card, mode, who):
    on(card, mode)
    assert notice(client.post("/radio/save", data=GOOD)) == ("ok", "Saved. %s was restarted with this radio." % who)


@pytest.mark.parametrize("mode", ["tci", "varanny", "hamlib"])
@pytest.mark.parametrize("before, after", [("failed", "failed"), ("active", "failed"), ("active", "inactive")])
def test_save_says_restarted_only_of_a_service_that_runs_afterwards(client, card, mode, before, after):
    on(card, mode, before)

    def save(*values):
        card.calls.append(("radio_set", *values))
        card.state_value["modes"][mode] = after
        return Result(True, "", "")
    card.radio_set = save
    r = client.post("/radio/save", data=GOOD)
    assert len(card.named("radio_set")) == 1 and "restarted" not in words(r)
    if after == "failed":
        assert notice(r) == ("ok", "Saved.")


@pytest.mark.parametrize("field, bad, text", [
    ("model", "", MODEL_TEXT), ("model", "Icom IC-7300", MODEL_TEXT), ("model", "[9999] No", MODEL_TEXT),
    ("model", "2057x", MODEL_TEXT), ("model", "--saved", MODEL_TEXT), ("model", "[2057] a\nb", MODEL_TEXT),
    ("model", "[02057]", MODEL_TEXT), ("model", None, MODEL_TEXT),
    ("port", "", PORT_TEXT), ("port", "/dev/ttyUSB9", PORT_TEXT), ("port", None, PORT_TEXT),
    ("audio", "", SOUND_TEXT), ("audio", "Loopback", SOUND_TEXT), ("audio", None, SOUND_TEXT),
    ("port", LONG_PORT, HAT_TEXT),
    ("baud", "", VALUE_TEXT), ("baud", "1200", VALUE_TEXT), ("baud", "9600 ", VALUE_TEXT), ("baud", None, VALUE_TEXT),
    ("ptt", "", VALUE_TEXT), ("ptt", "CW", VALUE_TEXT), ("ptt", "rig", VALUE_TEXT), ("ptt", None, VALUE_TEXT)])
def test_save_refuses_what_is_not_on_its_lists(client, card, field, bad, text):
    on(card)
    data = dict(GOOD)
    if bad is None:
        del data[field]
    else:
        data[field] = bad
    r = client.post("/radio/save", data=data)
    assert r.status_code == 400 and notice(r) == ("error", text)
    assert card.named("radio_set") == []


def test_a_refused_save_keeps_what_was_chosen_in_the_fields(client, card):
    on(card, saved={})
    text = page(client.post("/radio/save", data=dict(GOOD, model="IC-7300", ptt="RTS")))
    assert model_chosen(text) == [""]                   # no model of the list: none is chosen
    text = page(client.post("/radio/save", data=dict(GOOD, model="3073", port="/dev/nowhere", ptt="RTS")))
    assert model_chosen(text) == ["[3073] Icom IC-7300"]
    text = page(client.post("/radio/save", data=dict(GOOD, model="[9999] No", ptt="RTS")))
    assert (selected(text, "port"), selected(text, "baud"), selected(text, "ptt"), selected(text, "audio")) == (
        ["/dev/ttySC1"], ["9600"], ["RTS"], ["DigirigZero"])


@pytest.mark.parametrize("result", [Result(False, "", "radio: could not write\n"), TIMED_OUT])
def test_a_failed_save_keeps_what_was_chosen_in_the_fields(client, card, result):
    on(card, saved=QMX)
    card.results["radio_set"] = result
    r = client.post("/radio/save", data=dict(GOOD, model="3073", baud="19200", ptt="DTR"))
    text = page(r)
    assert r.status_code == 200 and model_chosen(text) == ["[3073] Icom IC-7300"]
    assert (selected(text, "port"), selected(text, "baud"), selected(text, "ptt"), selected(text, "audio")) == (
        ["/dev/ttySC1"], ["19200"], ["DTR"], ["DigirigZero"])


@pytest.mark.parametrize("word, text", [("model", MODEL_TEXT), ("port", PORT_TEXT), ("sound", SOUND_TEXT),
                                        ("hat", HAT_TEXT), ("value", VALUE_TEXT), ("other", VALUE_TEXT)])
def test_a_refusal_by_the_helper_is_shown_in_the_tabs_words(client, card, word, text):
    on(card)
    card.results["radio_set"] = Refused(False, "", "radio: %s\n" % word)
    r = client.post("/radio/save", data=GOOD)
    assert r.status_code == 400 and notice(r) == ("error", text)


def test_a_failed_save_is_said(client, card):
    on(card)
    card.results["radio_set"] = Result(False, "", "radio: another action is in progress; try again in a moment\n")
    assert notice(client.post("/radio/save", data=GOOD)) == (
        "error", "radio: another action is in progress; try again in a moment")
    card.results["radio_set"] = TIMED_OUT
    assert notice(client.post("/radio/save", data=GOOD))[0] == "wait"


# Detect

@pytest.mark.parametrize("found, text", [
    (SAVED, "Found Lab599 TX-500MP on Digirig Zero · Radio B. Saved."),
    (QMX, "Found QRP Labs QMX+ on USB. Saved.")])
def test_detect_found(client, card, found, text):
    on(card, saved={})

    def detect():
        card.calls.append(("radio_detect",))
        card.state_value["radio_tab"]["saved"] = dict(found)
        return Result(True, "", "")
    card.radio_detect = detect
    r = client.post("/radio/detect")
    assert r.status_code == 200 and notice(r) == ("ok", text)
    assert card.named("radio_detect") == [("radio_detect",)]


def test_detect_not_found(client, card):
    on(card)            # another radio is saved: it is not the one found
    card.results["radio_detect"] = NothingFound(True, "", "")
    r = client.post("/radio/detect")
    assert r.status_code == 200 and notice(r) == ("wait", "No radio was recognised. Nothing was changed.")


def test_detect_failing_is_said(client, card):
    on(card)
    card.results["radio_detect"] = Result(False, "", "radio: the detector failed (exit 1); nothing was written")
    assert notice(client.post("/radio/detect")) == (
        "error", "radio: the detector failed (exit 1); nothing was written")


def test_the_warning_under_detect(client, card):
    on(card)
    text = words(client.get("/radio"))
    form = re.search(r'<form method="post" action="/radio/detect".*?</form>', text, re.S).group(0)
    assert ("Asks every radio port which radio is on it. A program using the radio is cut off for a few "
            "seconds. Opening a port can key a radio for a moment: use a dummy load the first time.") in form


# Both forms

POSTS = (("/radio/save", GOOD), ("/radio/detect", {}))


def test_posts_need_the_cards_own_origin(client, card):
    on(card)
    for path, data in POSTS:
        for origin in ("http://evil.example", None):
            assert client.post(path, data=data, headers={"Origin": origin}).status_code == 403
    assert card.named("radio_set") == [] and card.named("radio_detect") == []


def test_the_posts_are_refused_while_both_are_off(client, card):
    card.state_value["modes"]["bridge"] = "active"
    for path, data in POSTS:
        assert OFF in words(client.post(path, data=data))
    assert card.named("radio_set") == [] and card.named("radio_detect") == []


def test_a_button_address_loaded_again_leads_back_to_the_tab(client, card):
    on(card)
    for path, data in POSTS:
        r = client.get(path)
        assert r.status_code == 303 and r.headers["Location"] == "/radio"
        r = client.post(path, data=data, raw=True)
        assert r.status_code == 303 and r.headers["Location"].startswith("/shown/")


def test_the_page_has_no_script_of_its_own_in_it(client, card):
    """The one script is a file of the pages' own, which the pages' rule for
    what a browser may load allows; nothing is written into the page."""
    on(card)
    r = client.get("/radio")
    text = page(r)
    assert re.findall(r"<script[^>]*>[^<]*</script>", text) == ['<script src="/static/radio.js" defer></script>']
    assert not re.search(r"\s(on[a-z]+|style)=", text)
    assert r.headers["Content-Security-Policy"] == "default-src 'self'"


# The status line

def serving(card, word="", name="Lab599 TX-500MP", service="tci", text=""):
    card.state_value["rig_status"] = {"text": text, "word": word, "name": name, "service": service}


@pytest.mark.parametrize("part, said", [
    (dict(word="connected"), "Rig Status: Connected (Lab599 TX-500MP)"),
    (dict(word="connected", service="varanny"), "Rig Status: Connected (Lab599 TX-500MP)"),
    (dict(word="connected", name=""), "Rig Status: Connected"),
    (dict(word="disconnected"), "Rig Status: Disconnected from rig"),
    # Served, and the server has not said yet whether the radio answers.
    (dict(word=""), "Rig Status: Starting..."),
    # Varanny holds the radio only while a client's session runs.
    (dict(word="", service="varanny"), "Rig Status: Idle (Lab599 TX-500MP)"),
    # Hamlib Streaming: its launcher asks rigctld, and has no answer yet at first.
    (dict(word="", service="hamlib"), "Rig Status: Starting..."),
    (dict(word="connected", service="hamlib"), "Rig Status: Connected (Lab599 TX-500MP)"),
    (dict(word="disconnected", service="hamlib"), "Rig Status: Disconnected from rig"),
    # Nothing serves a radio.
    (dict(word="", name="", service=""), "Rig Status: Disconnected from rig"),
    # TCIBridge's own words, whatever else is there.
    (dict(text="Connected (Icom IC-7300)", word="disconnected"), "Rig Status: Connected (Icom IC-7300)"),
    (dict(text="rigctld exited: check serial port"), "Rig Status: rigctld exited: check serial port"),
    (dict(text="<b>&"), "Rig Status: <b>&"),
])
def test_the_status_line(client, card, part, said):
    on(card)
    serving(card, **part)
    assert rig_status(client.get("/radio")) == said
    assert "<b>&" not in page(client.get("/radio"))


@pytest.mark.parametrize("part", [None, "x", [], {"word": 7, "name": None}, {"word": "other"}])
def test_a_state_without_the_part_or_with_another_says_no_radio(client, card, part):
    on(card)
    if part is None:
        del card.state_value["rig_status"]
    else:
        card.state_value["rig_status"] = part
    assert rig_status(client.get("/radio")) == "Rig Status: Disconnected from rig"


def test_the_status_address_gives_the_words_alone(client, card):
    on(card)
    serving(card, "connected")
    r = client.get("/radio/status")
    assert r.status_code == 200 and r.mimetype == "application/json"
    assert r.get_json() == {"status": "Connected (Lab599 TX-500MP)"}
    assert r.headers["Cache-Control"] == "no-store"


def test_the_status_address_reads_its_own_part_alone_once_the_names_are_known(client, card):
    """Asked for every two seconds: the whole state is read for the first
    one, for the names the pages answer under; after that the part alone."""
    on(card)
    serving(card, "connected")
    client.get("/radio/status")
    assert card.named("state") == [("state", False)] and card.named("rig_status") == []
    card.calls.clear()
    serving(card, "disconnected")
    for _ in range(3):
        assert client.get("/radio/status").get_json() == {"status": "Disconnected from rig"}
    assert card.named("state") == [] and len(card.named("rig_status")) == 3


def test_the_status_address_under_another_name_is_refused_as_every_page(client, card):
    on(card)
    client.get("/radio/status")
    card.calls.clear()
    r = client.get("/radio/status", headers={"Host": "evil.example"})
    assert r.status_code == 403 and card.named("rig_status") == []
    assert "Connected" not in page(r) and "Disconnected" not in page(r)


def test_the_names_are_read_again_after_a_minute(client, card, monkeypatch):
    import link705web.app as program
    t = [1000.0]
    monkeypatch.setattr(program, "now", lambda: t[0])
    on(card)
    client.get("/radio/status")
    card.calls.clear()
    t[0] += 60
    client.get("/radio/status")
    assert card.named("state") == [] and len(card.named("rig_status")) == 1
    t[0] += 1
    client.get("/radio/status")
    assert card.named("state") == [("state", False)]


def test_a_status_that_cannot_be_read_says_no_radio(client, card):
    on(card)
    client.get("/radio/status")
    card.rig_status = lambda: {}
    assert client.get("/radio/status").get_json() == {"status": "Disconnected from rig"}


# How the card runs the helper, and the sudo rules

def helper(directory, body):
    p = directory / "radio"
    p.write_text("#!/bin/sh\n" + body)
    p.chmod(0o755)
    return Card(helper_dir=str(directory), sudo=())


def test_the_two_methods_run_the_helpers_two_verbs(tmp_path):
    out = tmp_path / "args"
    c = helper(tmp_path, 'for a in "$@"; do printf "%%s|" "$a"; done > "%s"\n' % out)
    assert c.radio_set("2057", "/dev/x y; reboot", "9600", "RIG", "Device").ok
    assert out.read_text() == "save|2057|/dev/x y; reboot|9600|RIG|Device|"
    r = c.radio_detect()
    assert r.ok and not isinstance(r, NothingFound) and out.read_text() == "detect|"


def test_the_exit_codes_of_the_helper(tmp_path):
    five = ("1", "2", "3", "4", "5")
    r = helper(tmp_path, "exit 3\n").radio_detect()
    assert isinstance(r, NothingFound) and r.ok is True
    r = helper(tmp_path, "exit 3\n").radio_set(*five)
    assert r.ok is False and not isinstance(r, NothingFound)
    assert isinstance(helper(tmp_path, "echo radio: hat >&2; exit 2\n").radio_set(*five), Refused)
    assert helper(tmp_path, "echo broke >&2; exit 1\n").radio_detect() == Result(False, "", "broke\n")


def test_both_verbs_have_time_for_a_stop_and_a_start(monkeypatch):
    """Each stops the running service and starts it again: up to
    TimeoutStopSec for the program and again for its return to receive, and as
    long for the detector or the write with the start."""
    seen = {}
    monkeypatch.setattr(Card, "_run", lambda self, name, verb, *a, **kw: seen.update({verb: kw}))
    Card().radio_set("1", "2", "3", "4", "5")
    Card().radio_detect()
    assert seen["save"] == {"timeout": 120}
    assert seen["detect"] == {"timeout": 120, "ok_codes": (0, 3)}
    for unit in ("tci", "varanny", "hamlib"):
        text = (REPO / ("deploy/link705-%s.service" % unit)).read_text()
        stop = int(re.search(r"^TimeoutStopSec=(\d+)$", text, re.M).group(1))
        assert min(k["timeout"] for k in seen.values()) >= 3 * stop, unit


def test_the_sudoers_rules_for_the_radio_helper():
    text = (REPO / "deploy/link705-web.sudoers").read_text()
    rules = [l for l in text.splitlines() if l.startswith("link705web")]
    pre = "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/radio"
    assert [r for r in rules if re.search(r"/radio( |$)", r)] == [pre + " save *", pre + " detect"]
    assert "tci-save" not in text and "tci-detect" not in text
