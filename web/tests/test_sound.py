"""The Sound page: every USB sound device's playback and capture levels and
switches, and the Digirig Zero hat's two radios, saved through the sound
helper, and qFT8's own transmit level."""
import html
import re

import pytest

from link705web.card import TIMED_OUT, Result

from conftest import default_sound

NOTE = ("Playback is the sound going to the radio (the transmit level); capture is the sound "
        "coming from it. Too much playback distorts the signal on the air. The card's default of "
        "100 % may be too much for a radio other than the TX-500MP: lower it with the radio on a "
        "dummy load; where qFT8 can set the device's level itself, qFT8's own transmit level below "
        "is the one to lower. Saved levels are kept across reboots.")
DEFAULTS = ("A USB device whose levels were never saved is set to the card's defaults each time it is "
            "found: transmit (playback) 100 %, receive (capture) 100 %, Auto Gain Control off. "
            "Save makes the levels shown the ones kept from then on.")
MONITOR = ("A device's monitor (the playback level of an input, which feeds the radio's receive "
           "sound back into the transmit sound) is not used here: the card keeps it off.")
PLAYBACK_HEAD = "to the radio (transmit)"
CAPTURE_HEAD = "from the radio (receive)"
TX_NOTE = ("qFT8 sets the playback level of the sound device it uses to this each time it starts "
           "transmitting, where the device lets it. Where it cannot (the LiNK500MP's sound chip is "
           "one), the device's own level above is what counts. The card's default is 100; qFT8's own "
           "usual is 70. Saving restarts the bridge if it is running.")
NO_DEVICE = "No USB sound device is plugged in, and no Digirig Zero hat is fitted."
CHANGED = "The sound devices have changed since the page was drawn. Look again."
BAD_LEVEL = "A level is a whole number from 0 to 100."
BAD_TX = "qFT8's transmit level is a whole number from 1 to 100."
HANDOVER = ("sound: from now on the levels on this page are the ones in force; the bridge no "
            "longer sets its own before a start")


def page(r):
    return r.get_data(as_text=True)


def text_of(r):
    return html.unescape(page(r))


def tabs(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="([^"]*)"([^>]*)>([^<]*)</a>', nav)


def inputs(text):
    """Each <input> as a dict of its attributes (values unescaped)."""
    out = []
    for attrs in re.findall(r'<input([^>]*)>', text):
        d = {k: html.unescape(v) for k, v in re.findall(r'([a-z-]+)="([^"]*)"', attrs)}
        for flag in ("checked", "disabled"):
            if re.search(r'\b%s\b(?!=)' % flag, attrs):
                d[flag] = True
        out.append(d)
    return out


def field(text, name):
    found = [i for i in inputs(text) if i.get("name") == name]
    assert len(found) <= 1, name
    return found[0] if found else None


def notice(text):
    m = re.search(r'<p class="notice (\w+)">(.*?)</p>', text, re.S)
    return (m.group(1), html.unescape(m.group(2))) if m else None


def good_form(**over):
    """The form as the page draws it for the LiNK500MP, with some changes."""
    form = {"card": "Device",
            "c0_name": "Speaker", "c0_index": "0", "c0_playback": "100", "c0_pswitch": "on",
            "c1_name": "Mic", "c1_index": "0", "c1_capture": "100",
            "c1_cswitch": "on",
            "c2_name": "Auto Gain Control", "c2_index": "0", "c2_pswitch": "on"}
    form.update(over)
    return {k: v for k, v in form.items() if v is not None}


# --- the tab ---

def test_the_tab_and_its_place(client, make_client):
    r = client.get("/sound")
    assert r.status_code == 200
    t = tabs(page(r))
    assert [label for _, _, label in t] == ["Main", "Wi-Fi", "Sound", "Initialize", "qFT8", "Update"]
    assert [(href, 'class="on"' in attrs) for href, attrs, _ in t if href == "/sound"] == [("/sound", True)]
    assert 'aria-current="page"' in [a for h, a, _ in t if h == "/sound"][0]
    t = tabs(page(make_client(emulator_ready=True).get("/sound")))
    assert [label for _, _, label in t] == ["Main", "Wi-Fi", "Sound", "Initialize", "qFT8", "Update"]
    assert [label for _, _, label in tabs(page(client.get("/")))] == ["Main", "Wi-Fi", "Sound", "Initialize", "qFT8", "Update"]


def test_the_list_is_read_when_the_page_is_drawn(client, card):
    client.get("/sound")
    assert card.named("sound_list") == [("sound_list",)]


# --- the boxes ---

def rows(text):
    """Each row of the first table: its cells' inner HTML."""
    table = re.search(r'<table class="levels">(.*?)</table>', text, re.S).group(1)
    return [re.findall(r'<t[dh][^>]*>(.*?)</t[dh]>', r, re.S)
            for r in re.findall(r'<tr>(.*?)</tr>', table, re.S)]


def test_the_defaults_and_the_monitor_are_explained(client):
    t = text_of(client.get("/sound"))
    for said in (NOTE, DEFAULTS, MONITOR):
        assert said in t, said
    assert "Keep it" not in t
    assert t.index(NOTE) < t.index(DEFAULTS) < t.index(MONITOR) < t.index("USB PnP Sound Device")
    assert "dummy load" in NOTE and "distorts" in NOTE


def cell_inputs(cell):
    return [i.get("name") for i in inputs(cell) if i.get("type") in ("number", "checkbox")]


def test_one_column_of_levels_and_a_note_beside_each_level(client):
    table = rows(page(client.get("/sound")))
    head, speaker, mic, agc = table
    assert [h.strip() for h in head] == ["Control", "Level %"]
    # The two number fields stand in the same cell of their rows.
    assert 'name="c0_playback"' in speaker[1] and 'name="c1_capture"' in mic[1]
    assert len(speaker) == len(mic) == len(agc) == 2
    assert PLAYBACK_HEAD in speaker[1] and CAPTURE_HEAD not in speaker[1]
    assert CAPTURE_HEAD in mic[1] and PLAYBACK_HEAD not in mic[1]
    assert PLAYBACK_HEAD not in agc[1] and CAPTURE_HEAD not in agc[1]
    assert cell_inputs(agc[1]) == ["c2_pswitch"]
    # The number fields keep the directions in their labels.
    text = page(client.get("/sound"))
    assert field(text, "c0_playback")["aria-label"] == "Speaker: Playback %"
    assert field(text, "c1_capture")["aria-label"] == "Mic: Capture %"
    assert "<th>Playback %" not in text and "<th>Capture %" not in text


def test_a_control_with_both_parts_is_one_row_of_two_lines(client, card):
    card.sound_value[0]["controls"] = [
        {"name": "PCM", "index": 0, "playback": 50, "capture": 20,
         "playback_switch": False, "capture_switch": True, "monitor": False}]
    text = page(client.get("/sound"))
    table = rows(text)
    assert len(table) == 2 and table[1][0].startswith("PCM<input") and table[1][0].count("PCM<") == 1
    lines = re.findall(r'<div class="line">(.*?)</div>', table[1][1], re.S)
    assert len(lines) == 2
    assert cell_inputs(lines[0]) == ["c0_playback", "c0_pswitch"] and PLAYBACK_HEAD in lines[0]
    assert cell_inputs(lines[1]) == ["c0_capture", "c0_cswitch"] and CAPTURE_HEAD in lines[1]
    assert CAPTURE_HEAD not in lines[0] and PLAYBACK_HEAD not in lines[1]


def test_two_switches_and_no_level_each_carry_their_note(client, card):
    card.sound_value[0]["controls"] = [
        {"name": "Mute", "index": 0, "playback": None, "capture": None,
         "playback_switch": True, "capture_switch": False, "monitor": False}]
    table = rows(page(client.get("/sound")))
    lines = re.findall(r'<div class="line">(.*?)</div>', table[1][1], re.S)
    assert len(lines) == 2
    assert cell_inputs(lines[0]) == ["c0_pswitch"] and PLAYBACK_HEAD in lines[0]
    assert cell_inputs(lines[1]) == ["c0_cswitch"] and CAPTURE_HEAD in lines[1]


def test_a_note_does_not_keep_the_global_sub_margin(client):
    css = client.get("/static/style.css").get_data(as_text=True)
    rule = re.search(r'\.levels \.line \.sub\s*\{([^}]*)\}', css).group(1)
    assert re.search(r'margin:\s*0\s*;', rule)


def test_a_lines_field_and_switch_columns_grow_with_what_they_hold(client):
    """The level field's width is in em, so a browser's smallest font size
    (Safari: "Never use font sizes smaller than") widens it. A column of a
    fixed width then left the switch drawn on top of the field. So the two
    columns take their width from what is in them, and the widths that line
    the rows up are the least widths of the field and the switch."""
    css = client.get("/static/style.css").get_data(as_text=True)

    def rule(selector):
        return re.search(r'(?<![\w.-])%s\s*\{([^}]*)\}' % re.escape(selector), css).group(1)

    tracks = re.search(r'grid-template-columns:\s*([^;]*);', rule(".levels .line")).group(1)
    assert tracks.split() == ["max-content", "max-content", "1fr"]
    assert re.search(r'min-width:\s*64px', rule(".levels .line input[type=number]"))
    assert re.search(r'min-width:\s*46px', rule(".levels .line .check"))
    # A switch with no field before it takes both columns, so its note
    # starts where the notes of the other lines do (64 + 4 + 46).
    alone = rule(".levels .line .check:first-child")
    assert re.search(r'grid-column:\s*1\s*/\s*3', alone) and re.search(r'min-width:\s*114px', alone)


def test_a_monitor_has_no_playback_fields(client):
    text = page(client.get("/sound"))
    speaker, mic, agc = rows(text)[1:]
    # Mic's playback side is the monitor: an empty cell, nothing to set.
    assert 'name="c1_playback"' not in mic[1] and "monitor" not in mic[1]
    assert field(text, "c1_playback") is None and field(text, "c1_pswitch") is None
    assert field(text, "c1_capture")["value"] == "100" and field(text, "c1_cswitch").get("checked")
    assert 'name="c0_playback"' in speaker[1] and 'name="c2_pswitch"' in agc[1]
    assert 'class="monitor"' not in text


def test_a_control_with_both_sides_and_no_monitor_shows_both(client, card):
    """PCM alone on a card (its playback the card's only way out)."""
    card.sound_value[0]["controls"] = [
        {"name": "PCM", "index": 0, "playback": 50, "capture": 20,
         "playback_switch": False, "capture_switch": True, "monitor": False}]
    text = page(client.get("/sound"))
    assert field(text, "c0_playback")["value"] == "50" and field(text, "c0_capture")["value"] == "20"
    assert field(text, "c0_pswitch") is not None and field(text, "c0_cswitch").get("checked")


def test_a_monitor_is_never_sent_to_the_helper(client, card):
    r = client.post("/sound/save", data=good_form(c1_playback="100", c1_pswitch="on"))
    assert r.status_code == 200
    sent = card.named("sound_set")[0][2]
    assert not [line for line in sent if line.startswith("Mic\t0\tplayback")]


@pytest.mark.parametrize("value", ["yes", 1, None])
def test_a_list_with_a_bad_monitor_field_is_not_read(client, card, value):
    card.sound_value[0]["controls"][1]["monitor"] = value
    assert notice(page(client.get("/sound"))) == ("error", "The sound devices could not be read.")


def test_a_box_per_device_with_its_rows(client, card):
    second = {"card": "Headset", "name": "USB Headset", "usbid": "1234:5678", "port": "1-1.3",
              "controls": [{"name": "Capture", "index": 1, "playback": None, "capture": 42,
                            "playback_switch": None, "capture_switch": False, "monitor": False}]}
    card.sound_value = default_sound() + [second]
    text = page(client.get("/sound"))
    t = html.unescape(text)
    assert NOTE in t
    assert t.index(NOTE) < t.index("USB PnP Sound Device") < t.index("USB Headset")
    assert "Device · USB port 1-1.2" in t and "Headset · USB port 1-1.3" in t
    boxes = re.findall(r'<form method="post" action="/sound/save">(.*?)</form>', text, re.S)
    assert len(boxes) == 2
    first, other = boxes
    assert field(first, "card")["value"] == "Device" and field(first, "card")["type"] == "hidden"
    assert field(other, "card")["value"] == "Headset"
    # Speaker: a playback level and its switch, ticked.
    assert (field(first, "c0_name")["value"], field(first, "c0_index")["value"]) == ("Speaker", "0")
    assert field(first, "c0_name")["type"] == "hidden" and field(first, "c0_index")["type"] == "hidden"
    p = field(first, "c0_playback")
    assert (p["type"], p["value"], p["min"], p["max"]) == ("number", "100", "0", "100")
    assert field(first, "c0_capture") is None and field(first, "c0_cswitch") is None
    assert field(first, "c0_pswitch")["type"] == "checkbox" and field(first, "c0_pswitch").get("checked")
    # Mic: its capture level and switch; its playback side is the monitor, not shown.
    assert field(first, "c1_playback") is None and field(first, "c1_capture")["value"] == "100"
    assert field(first, "c1_pswitch") is None and field(first, "c1_cswitch").get("checked")
    # Auto Gain Control: a switch only.
    assert field(first, "c2_name")["value"] == "Auto Gain Control"
    assert field(first, "c2_playback") is None and field(first, "c2_capture") is None
    assert field(first, "c2_pswitch").get("checked") and field(first, "c2_cswitch") is None
    for label in (">on<", "Speaker", "Mic", "Auto Gain Control"):
        assert label in first, label
    assert re.search(r'<button class="btn[^"]*">Save</button>', first)
    # The second device: its own positions, from 0.
    assert field(other, "c0_name")["value"] == "Capture" and field(other, "c0_index")["value"] == "1"
    assert field(other, "c0_capture")["value"] == "42" and not field(other, "c0_cswitch").get("checked")


def hat(tx_a=28, rx_a=0, tx_b=28, rx_b=0, **over):
    """What `sound list` prints for the Digirig Zero hat."""
    d = {"card": "DigirigZero", "name": "Digirig Zero (hat)", "usbid": "", "port": "", "hat": True,
         "controls": [
             {"name": "Radio A", "index": 0, "playback": tx_a, "capture": rx_a,
              "playback_switch": None, "capture_switch": None, "monitor": False},
             {"name": "Radio B", "index": 0, "playback": tx_b, "capture": rx_b,
              "playback_switch": None, "capture_switch": None, "monitor": False}]}
    d.update(over)
    return d


HAT_HINT = "DigirigZero · on the Pi's 40-pin header · radio A on the left channel, radio B on the right"
HAT_NOTE = ("The card's defaults are for the TX-500MP, with the hat's DIP 8 OFF (its −20 dB input switch "
            "on): transmit 75 % (−3 dB), receive 13 % (+3 dB).")


def test_the_hat_is_a_box_with_radio_a_and_b(client, card):
    card.sound_value = default_sound() + [hat(tx_b=83, rx_b=100)]
    text = page(client.get("/sound"))
    t = html.unescape(text)
    assert t.index("USB PnP Sound Device") < t.index("Digirig Zero (hat)")
    assert HAT_HINT in t and HAT_NOTE in t
    assert "DigirigZero · USB port" not in t
    assert t.count(HAT_NOTE) == 1
    boxes = re.findall(r'<form method="post" action="/sound/save">(.*?)</form>', text, re.S)
    assert len(boxes) == 2
    h = boxes[1]
    assert field(h, "card")["value"] == "DigirigZero"
    assert (field(h, "c0_name")["value"], field(h, "c1_name")["value"]) == ("Radio A", "Radio B")
    assert (field(h, "c0_playback")["value"], field(h, "c0_capture")["value"]) == ("28", "0")
    assert (field(h, "c1_playback")["value"], field(h, "c1_capture")["value"]) == ("83", "100")
    for sw in ("c0_pswitch", "c0_cswitch", "c1_pswitch", "c1_cswitch"):
        assert field(h, sw) is None
    assert h.count(PLAYBACK_HEAD) == 2 and h.count(CAPTURE_HEAD) == 2


def test_a_usb_device_never_gets_the_hats_words(client, card):
    card.sound_value = default_sound()
    card.sound_value[0]["hat"] = "yes"
    t = text_of(client.get("/sound"))
    assert HAT_NOTE not in t and "Device · USB port 1-1.2" in t


def test_a_save_of_the_hat_sends_its_two_radios(client, card):
    card.sound_value = [hat()]
    form = {"card": "DigirigZero", "c0_name": "Radio A", "c0_index": "0", "c0_playback": "50", "c0_capture": "25",
            "c1_name": "Radio B", "c1_index": "0", "c1_playback": "28", "c1_capture": "0"}
    r = client.post("/sound/save", data=form)
    assert r.status_code == 200
    assert card.named("sound_set") == [("sound_set", "DigirigZero", [
        "Radio A\t0\tplayback\t50", "Radio A\t0\tcapture\t25",
        "Radio B\t0\tplayback\t28", "Radio B\t0\tcapture\t0"])]
    assert notice(page(r)) == ("ok", "Saved.")


def test_a_control_with_nothing_settable_is_not_shown(client, card):
    card.sound_value[0]["controls"].insert(1, {
        "name": "Master", "index": 0, "playback": None, "capture": None,
        "playback_switch": None, "capture_switch": None, "monitor": False})
    text = page(client.get("/sound"))
    assert "Master" not in text
    assert field(text, "c1_name") is None
    assert field(text, "c2_name")["value"] == "Mic" and field(text, "c3_name")["value"] == "Auto Gain Control"


def test_no_device(client, card):
    card.sound_value = []
    r = client.get("/sound")
    assert r.status_code == 200
    t = text_of(r)
    assert NO_DEVICE in t
    assert 'action="/sound/save"' not in t
    assert 'action="/sound/tx-level"' in t


def test_names_from_the_device_are_escaped(client, card):
    card.sound_value[0]["name"] = '"><script>alert(1)</script>'
    card.sound_value[0]["controls"][1]["name"] = "Mic 'Boost' <b>"
    text = page(client.get("/sound"))
    assert "<script>" not in text and "<b>" not in text
    assert "&#34;&gt;&lt;script&gt;alert(1)&lt;/script&gt;" in text
    assert "Mic &#39;Boost&#39; &lt;b&gt;" in text
    assert 'value="Mic &#39;Boost&#39; &lt;b&gt;"' in text
    assert field(text, "c1_name")["value"] == "Mic 'Boost' <b>"


@pytest.mark.parametrize("result, said", [
    (Result(False, "", "sound: amixer is missing\n"), "sound: amixer is missing"),
    (TIMED_OUT, "The card is still working on it. Look again in a minute."),
    (Result(True, "not json\n", ""), "The sound devices could not be read."),
    (Result(True, '{"card": "x"}\n', ""), "The sound devices could not be read."),
])
def test_a_helper_failure_is_a_notice(client, card, result, said):
    card.results["sound_list"] = result
    r = client.get("/sound")
    assert r.status_code == 200
    kind, text = notice(page(r))
    assert kind in ("error", "wait") and text == said
    assert 'action="/sound/save"' not in page(r) and NO_DEVICE not in text_of(r)
    assert 'action="/sound/tx-level"' in page(r)


def test_no_scripts_and_no_outside_resources(client):
    text = page(client.get("/sound"))
    assert "<script" not in text and "style=" not in text
    assert not re.search(r'(src|href)="(https?:)?//', text)


# --- Save ---

def test_a_good_save_sends_exactly_these_lines(client, card):
    form = good_form(c0_playback="80", c0_pswitch=None, c1_capture="60", c1_cswitch=None)
    r = client.post("/sound/save", data=form)
    assert r.status_code == 200
    assert card.named("sound_set") == [("sound_set", "Device", [
        "Speaker\t0\tplayback\t80",
        "Speaker\t0\tplayback-switch\toff",
        "Mic\t0\tcapture\t60",
        "Mic\t0\tcapture-switch\toff",
        "Auto Gain Control\t0\tplayback-switch\ton",
    ])]
    # Read before the save, to check the form, and again for the page.
    assert card.named("sound_list") == [("sound_list",), ("sound_list",)]
    assert notice(page(r)) == ("ok", "Saved.")


def test_the_helpers_handover_line_is_shown(client, card):
    card.results["sound_set"] = Result(True, HANDOVER + "\n", "")
    r = client.post("/sound/save", data=good_form())
    assert r.status_code == 200
    kind, text = notice(page(r))
    assert kind == "ok" and text.startswith("Saved.") and HANDOVER in text


def test_a_partly_failed_save_shows_both_what_failed_and_the_handover(client, card):
    card.results["sound_set"] = Result(False, HANDOVER + "\n", "sound: could not set: Speaker,0 playback\n")
    r = client.post("/sound/save", data=good_form())
    assert notice(page(r)) == ("error", "sound: could not set: Speaker,0 playback\n" + HANDOVER)


def test_a_failed_save_shows_the_helpers_message(client, card):
    card.results["sound_set"] = Result(False, "", "sound: the levels are set, but could not be kept for the next start\n")
    r = client.post("/sound/save", data=good_form())
    assert r.status_code == 200
    assert notice(page(r)) == ("error", "sound: the levels are set, but could not be kept for the next start")
    assert len(card.named("sound_list")) == 2


@pytest.mark.parametrize("value", ["101", "-1", "", "1e2", "5.5", "abc", "٣", "0x10"])
def test_a_level_that_is_not_0_to_100_is_refused(client, card, value):
    for key in ("c0_playback", "c1_capture"):
        r = client.post("/sound/save", data=good_form(**{key: value}))
        assert r.status_code == 400
        assert notice(page(r)) == ("error", BAD_LEVEL)
    assert card.named("sound_set") == []


@pytest.mark.parametrize("over", [
    {"card": "Gone"},
    {"card": None},
    {"c0_name": "Mic"},
    {"c1_name": "Speaker"},
    {"c0_index": "1"},
    {"c0_index": None},
    {"c2_name": None, "c2_index": None, "c2_pswitch": None},
    {"c3_name": "Extra", "c3_index": "0"},
    {"c0_playback": None},
    {"c1_capture": None},
])
def test_a_changed_device_list_is_refused(client, card, over):
    r = client.post("/sound/save", data=good_form(**over))
    assert r.status_code == 400
    assert notice(page(r)) == ("error", CHANGED)
    assert card.named("sound_set") == []


def test_a_device_that_changed_after_the_page_was_drawn_is_refused(client, card):
    card.sound_value[0]["controls"].pop(0)
    r = client.post("/sound/save", data=good_form())
    assert r.status_code == 400
    assert notice(page(r)) == ("error", CHANGED)
    assert card.named("sound_set") == []


def test_a_save_when_the_list_cannot_be_read(client, card):
    card.results["sound_list"] = Result(False, "", "sound: amixer is missing\n")
    r = client.post("/sound/save", data=good_form())
    assert notice(page(r)) == ("error", "sound: amixer is missing")
    assert card.named("sound_set") == []


# --- qFT8's own transmit level ---

def test_the_tx_level_box(client, card):
    text = page(client.get("/sound"))
    t = html.unescape(text)
    assert "qFT8's own transmit level" in t
    assert TX_NOTE in t
    box = re.search(r'<form method="post" action="/sound/tx-level"[^>]*>(.*?)</form>', text, re.S).group(1)
    f = field(box, "level")
    assert (f["type"], f["value"], f["min"], f["max"]) == ("number", "70", "1", "100")
    assert re.search(r'<button class="btn[^"]*">Save</button>', box)
    assert t.index("USB PnP Sound Device") < t.index("<h2>qFT8's own transmit level")


def test_the_tx_level_box_without_a_saved_level(client, card):
    card.state_value["bridge"]["tx_volume"] = None
    assert field(page(client.get("/sound")), "level")["value"] == ""


def test_tx_level_saves_and_reads_the_state_again(client, card):
    r = client.post("/sound/tx-level", data={"level": "85"})
    assert r.status_code == 200
    assert card.named("sound_tx_level") == [("sound_tx_level", 85)]
    assert notice(page(r)) == ("ok", "Saved.")
    assert len(card.named("state")) == 2


@pytest.mark.parametrize("value", ["0", "101", "70%", "", "abc", "1.5", "-5", "٣"])
def test_tx_level_refusals(client, card, value):
    r = client.post("/sound/tx-level", data={"level": value})
    assert r.status_code == 400
    assert notice(page(r)) == ("error", BAD_TX)
    assert card.named("sound_tx_level") == []


def test_tx_level_failure_shows_the_helpers_message(client, card):
    card.results["sound_tx_level"] = Result(False, "", "sound: another action is in progress; try again in a moment\n")
    r = client.post("/sound/tx-level", data={"level": "50"})
    assert r.status_code == 200
    assert notice(page(r)) == ("error", "sound: another action is in progress; try again in a moment")


# --- the guard ---

@pytest.mark.parametrize("path, data", [("/sound/save", good_form()), ("/sound/tx-level", {"level": "50"})])
@pytest.mark.parametrize("headers", [{"Origin": "http://evil.example"}, {"Origin": None},
                                     {"Origin": None, "Referer": "http://evil.example/sound"}])
def test_the_guard_stands_in_front_of_both(client, card, path, data, headers):
    r = client.post(path, data=data, headers=headers)
    assert r.status_code == 403
    assert card.named("sound_set") == [] and card.named("sound_tx_level") == []
    assert card.named("sound_list") == []


def test_a_foreign_host_gets_nothing(client, card):
    r = client.get("/sound", headers={"Host": "evil.example"})
    assert r.status_code == 403
    assert card.named("sound_list") == []
