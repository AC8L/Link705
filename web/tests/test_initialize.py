"""The Initialize page: the radio model, its ports and its baud rate. The GPS
port is the IC-705 emulator's only, and is hidden until the emulator is built.

Most tests here are of the page with the emulator built (the client fixture
below), as it was before the GPS field was hidden; the tests at the end are of
the page without it.
"""
import html
import re

import pytest

from link705web.card import Result

from conftest import CAT, GPS


@pytest.fixture
def client(make_client):
    return make_client(emulator_ready=True)


def page(r):
    return r.get_data(as_text=True)


def select(text, name):
    m = re.search(r'<select[^>]*name="%s".*?</select>' % name, text, re.S)
    assert m, name
    return m.group(0)


def selected(text, name):
    """The value of the selected option of one list."""
    m = re.search(r'<option value="([^"]*)" selected>', select(text, name))
    return m.group(1) if m else None


def test_page(client, card):
    card.state_value["ports"].append(
        {"path": "/dev/serial/by-id/usb-gone-if00", "label": "usb-gone", "present": False})
    card.state_value["models"][0]["bauds"] = [4800, 9600, 19200]
    r = client.get("/initialize")
    assert r.status_code == 200
    text = page(r)
    assert "Lab599 TX-500MP" in select(text, "model")
    for name in ("radio_port", "gps_port"):
        s = select(text, name)
        assert "CP2102N USB to UART Bridge …709d3b5f" in s
        assert "CP2102N USB to UART Bridge …d2bb464d" in s
        assert 'value="%s"' % CAT in s
        assert "usb-gone (not connected)" in s
    assert '<option value="none"' in select(text, "gps_port")
    assert '<option value="none"' not in select(text, "radio_port")
    assert re.findall(r'<option value="(\d+)"', select(text, "baud")) == ["4800", "9600", "19200"]
    assert selected(text, "radio_port") == CAT
    assert selected(text, "gps_port") == GPS
    assert selected(text, "baud") == "9600"
    assert selected(text, "model") == "tx500mp"
    assert 'aria-current="page">Initialize<' in text


def test_saved_baud_and_default_baud(client, card):
    card.state_value["models"][0].update(bauds=[4800, 9600, 19200], default_baud=9600)
    card.state_value["radio"]["cat_baud"] = 19200
    assert selected(page(client.get("/initialize")), "baud") == "19200"
    card.state_value["radio"].update(model="", cat_baud=9600)
    card.state_value["models"][0]["default_baud"] = 4800
    assert selected(page(client.get("/initialize")), "baud") == "4800"


def test_nothing_saved_selects_gps_none(client, card):
    card.state_value["radio"].update(gps_device="", cat_device="")
    text = page(client.get("/initialize"))
    assert selected(text, "gps_port") == "none"


def test_save_answered(client, card):
    card.results["radio_save"] = Result(True, "answered\n", "")
    r = client.post("/initialize/save", data={"model": "tx500mp", "radio_port": CAT,
                                              "baud": "9600", "gps_port": GPS})
    assert r.status_code == 200
    assert card.named("radio_save") == [("radio_save", "tx500mp", CAT, 9600, GPS)]
    assert "the radio answered" in page(r)
    assert card.calls[-1][0] == "state"


def test_save_no_answer(client, card):
    card.results["radio_save"] = Result(True, "no-answer\n", "")
    r = client.post("/initialize/save", data={"model": "tx500mp", "radio_port": CAT,
                                              "baud": "9600", "gps_port": GPS})
    assert "no answer on this port: is the radio on? Saved anyway" in page(r)


def test_gps_none(client, card):
    card.results["radio_save"] = Result(True, "answered\n", "")
    client.post("/initialize/save", data={"model": "tx500mp", "radio_port": CAT,
                                          "baud": "9600", "gps_port": "none"})
    assert card.named("radio_save") == [("radio_save", "tx500mp", CAT, 9600, "none")]


def test_save_refused_is_a_message(client, card):
    card.results["radio_save"] = Result(False, "", "radio-save: no such port: /dev/x\n")
    r = client.post("/initialize/save", data={"model": "tx500mp", "radio_port": "/dev/x",
                                              "baud": "9600", "gps_port": "none"})
    assert r.status_code == 200
    assert "radio-save: no such port: /dev/x" in page(r)


def test_baud_that_is_not_a_number(client, card):
    for baud in ("fast", "", "96 00"):
        r = client.post("/initialize/save", data={"model": "tx500mp", "radio_port": CAT,
                                                  "baud": baud, "gps_port": "none"})
        assert r.status_code == 400
        assert "baud" in page(r).lower()
        assert 'aria-current="page">Initialize<' in page(r)
    assert card.named("radio_save") == []


def test_find_fills_but_does_not_save(client, card):
    a, b = "/dev/serial/by-id/A", "/dev/serial/by-id/B"
    card.state_value["ports"] = [{"path": a, "label": "Port A", "present": True},
                                 {"path": b, "label": "Port B", "present": True}]
    card.results["find_ports"] = Result(True, "cat %s\ngps %s\n" % (a, b), "")
    r = client.post("/initialize/find")
    assert r.status_code == 200
    text = page(r)
    assert selected(text, "radio_port") == a
    assert selected(text, "gps_port") == b
    assert "Port A" in re.search(r'<p class="notice[^"]*">[^<]*', text).group(0)
    assert card.named("find_ports") == [("find_ports",)]
    assert card.named("radio_save") == []


def test_find_with_no_gps(client, card):
    a = "/dev/serial/by-id/A"
    card.state_value["ports"] = [{"path": a, "label": "Port A", "present": True}]
    card.state_value["radio"]["gps_device"] = ""
    card.results["find_ports"] = Result(True, "cat %s\n" % a, "")
    text = page(client.post("/initialize/find"))
    assert selected(text, "radio_port") == a
    assert selected(text, "gps_port") == "none"


def test_find_refused_while_a_mode_runs(client, card):
    card.results["find_ports"] = Result(
        False, "", "find-ports: qft8-bridge is running; switch the mode off first\n")
    r = client.post("/initialize/find")
    assert r.status_code == 200
    assert "switch the mode off first" in page(r)
    text = page(client.get("/initialize"))
    assert "standby" in text
    assert "dummy load" in text


def test_no_ports(client, card):
    card.state_value["ports"] = []
    card.state_value["radio"].update(cat_device="", gps_device="")
    r = client.get("/initialize")
    assert r.status_code == 200
    assert "No USB serial port is plugged in" in page(r)


def test_initialize_changes_are_guarded(client, card):
    for path in ("/initialize/find", "/initialize/save"):
        assert client.post(path, data={"model": "tx500mp", "radio_port": CAT, "baud": "9600",
                                       "gps_port": "none"},
                           headers={"Origin": None}).status_code == 403
        assert client.get(path).status_code == 303  # back to its page, no change
    assert [c for c in card.calls if c[0] != "state"] == []


def test_port_labels_are_escaped(client, card):
    card.state_value["ports"] = [{"path": "/dev/x\"><b>", "label": "<b>x</b>", "present": True}]
    text = page(client.get("/initialize"))
    assert "<b>" not in text
    assert "&lt;b&gt;x&lt;/b&gt;" in text


# A port nobody chose is never preselected.

def option(text, name, value):
    """The <option> tag of one value in one list."""
    m = re.search(r'<option value="%s"[^>]*>' % re.escape(value), select(text, name))
    assert m, (name, value)
    return m.group(0)


def is_selected(text, name, value):
    return " selected" in option(text, name, value)


def selected_options(text, name):
    return re.findall(r'<option value="([^"]*)" selected>', select(text, name))


def test_find_that_reports_only_gps_keeps_the_saved_radio_port(client, card):
    card.results["find_ports"] = Result(True, "gps %s\n" % CAT, "")
    # the saved radio port is CAT's neighbour: make GPS the saved radio port
    card.state_value["radio"].update(cat_device=GPS, gps_device="")
    text = page(client.post("/initialize/find"))
    assert is_selected(text, "radio_port", GPS)
    assert not is_selected(text, "radio_port", CAT)
    assert is_selected(text, "gps_port", CAT)
    assert selected_options(text, "radio_port") == [GPS]
    assert selected_options(text, "gps_port") == [CAT]
    assert card.named("radio_save") == []
    notice = re.search(r'<p class="notice[^"]*">[^<]*', text).group(0)
    assert "radio" in notice and "not found" in notice
    assert "CP2102N USB to UART Bridge …709d3b5f" in notice


def test_find_that_reports_nothing_keeps_both_saved_ports(client, card):
    card.results["find_ports"] = Result(True, "", "")
    text = page(client.post("/initialize/find"))
    assert selected_options(text, "radio_port") == [CAT]
    assert selected_options(text, "gps_port") == [GPS]
    notice = re.search(r'<p class="notice[^"]*">[^<]*', text).group(0)
    assert "radio" in notice and "GPS" in notice and "not found" in notice
    assert card.named("radio_save") == []


def test_nothing_saved_and_nothing_found_preselects_no_port(client, card):
    card.state_value["radio"].update(cat_device="", gps_device="")
    card.results["find_ports"] = Result(True, "", "")
    text = page(client.post("/initialize/find"))
    assert is_selected(text, "radio_port", "")
    assert "choose the radio's port" in html.unescape(select(text, "radio_port"))
    assert not is_selected(text, "radio_port", CAT)
    assert not is_selected(text, "radio_port", GPS)
    assert selected_options(text, "radio_port") == [""]
    assert "radio port must be chosen" in text


def test_get_with_no_saved_radio_port_preselects_no_port(client, card):
    card.state_value["radio"]["cat_device"] = ""
    text = page(client.get("/initialize"))
    assert selected_options(text, "radio_port") == [""]
    assert not is_selected(text, "radio_port", CAT)
    assert "radio port must be chosen" in text


def test_saved_radio_port_has_no_empty_choice(client, card):
    text = page(client.get("/initialize"))
    assert '<option value=""' not in select(text, "radio_port")
    assert "radio port must be chosen" not in text


def test_port_hint_only_when_a_port_is_present(client, card):
    hint = "The USB serial ports plugged in now"
    assert hint + ": CP2102N" in page(client.get("/initialize"))
    for p in card.state_value["ports"]:
        p["present"] = False
    assert hint not in page(client.get("/initialize"))
    card.state_value["ports"] = []
    assert hint not in page(client.get("/initialize"))


# While the emulator is not built, its part of the page is hidden with it:
# the page shows only the TCI server's radio, and the emulator's two routes
# answer 404 without calling a helper. The bridge needs no radio settings
# (2026-12-01).

HIDDEN = "This page comes back with the IC-705 emulator."


@pytest.mark.parametrize("path", ["/", "/wifi", "/qft8"])
def test_the_initialize_tab_is_there_for_the_tci_server(make_client, path):
    text = page(make_client().get(path))
    assert 'href="/initialize"' in text and ">Initialize<" in text


def test_without_the_emulator_the_page_has_only_the_tci_radio(make_client):
    r = make_client().get("/initialize")
    assert r.status_code == 200
    text = page(r)
    assert "Radio for the TCI Server" in text
    assert 'action="/initialize/save"' not in text and 'name="gps_port"' not in text
    assert "IC-705 Emulator" not in text


@pytest.mark.parametrize("method, path", [("POST", "/initialize/find"), ("POST", "/initialize/save")])
def test_the_emulators_routes_answer_404_until_it_is_built(make_client, card, method, path):
    card.results["find_ports"] = Result(True, "cat %s\n" % CAT, "")
    card.results["radio_save"] = Result(True, "answered\n", "")
    r = make_client().open(method, path, data={"model": "tx500mp", "radio_port": CAT,
                                                 "baud": "9600", "gps_port": "none"})
    assert r.status_code == 404
    text = page(r)
    assert HIDDEN in text
    assert '<nav class="tabs">' in text and 'href="/"' in text
    assert 'name="radio_port"' not in text
    assert [c for c in card.calls if c[0] != "state"] == []


def test_a_post_from_elsewhere_is_still_refused_first(make_client, card):
    for path in ("/initialize/find", "/initialize/save"):
        assert make_client().post(path, headers={"Origin": None}).status_code == 403
    assert card.calls == []


def test_the_gps_field_is_there_once_the_emulator_is_built(make_client):
    text = page(make_client(emulator_ready=True).get("/initialize"))
    assert selected(text, "gps_port") == GPS
    assert "which sends GPS" in text
    assert "both modes off on the Main page" in text


def test_the_page_is_there_once_the_emulator_is_built(make_client):
    r = make_client(emulator_ready=True).get("/initialize")
    assert r.status_code == 200
    assert HIDDEN not in page(r)
    assert 'aria-current="page">Initialize<' in page(r)
