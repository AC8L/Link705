"""The Main page: the two modes (the emulator's only once it is built), what
to enter in qFT8 on the client, whether the bridge is on, the bridge's
password, reboot and shut down."""
import html
import re

import pytest

from link705web.card import TIMED_OUT, CardError, Result

from conftest import Client, FakeCard

REFRESH = b'http-equiv="refresh"'


def page(r):
    return r.get_data(as_text=True)


def head(text):
    return re.search(r'<p class="sub">(.*?)</p>', text, re.S).group(1)


def test_head_line(client, card):
    text = page(client.get("/"))
    assert head(text).startswith('on its own network &#34;Link-705&#34;')
    assert "Lab599 TX-500MP" not in text and "no radio chosen" not in text
    assert head(text).endswith(" · SD card is read-only")
    assert "card writable" not in text
    for tab in ("Main", "Wi-Fi", "Sound"):
        assert ">%s<" % tab in text
    assert ">Initialize<" not in text and ">qFT8<" not in text and ">TCI<" not in text
    card.state_value["card"] = "rw"
    assert head(page(client.get("/"))).endswith(" · SD card is writable")
    card.state_value["radio"]["model"] = ""
    assert head(page(client.get("/"))).startswith("on its own network")


def test_head_line_once_the_emulator_is_built(make_client, card):
    text = page(make_client(emulator_ready=True).get("/"))
    assert head(text).startswith("Lab599 TX-500MP · on its own network")
    for tab in ("Main", "Wi-Fi", "Sound", "Initialize"):
        assert ">%s<" % tab in text
    card.state_value["radio"]["model"] = ""
    assert head(page(make_client(emulator_ready=True).get("/"))).startswith("no radio chosen yet · ")


def test_head_line_on_a_saved_network(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi")
    assert "HomeWiFi" in page(client.get("/"))


def test_bridge_running_is_green_and_on(make_client, card):
    card.state_value["modes"]["bridge"] = "active"
    text = page(make_client(emulator_ready=True).get("/"))
    row = re.search(r'<tr class="mode" id="bridge">.*?</tr>', text, re.S).group(0)
    assert 'class="status running"' in row
    assert 'class="switch on"' in row
    assert 'value="standby"' in row
    row = re.search(r'<tr class="mode" id="emulator">.*?</tr>', text, re.S).group(0)
    assert 'class="status off"' in row


def test_failed_shows_reason_once(client, card):
    card.state_value["modes"].update(bridge="failed", bridge_error="bridge-precheck: QFT8_CAT_DEVICE is empty")
    text = page(client.get("/"))
    row = re.search(r'<tr class="mode" id="bridge">.*?</tr>', text, re.S).group(0)
    assert 'class="status failed"' in row
    assert "bridge-precheck: QFT8_CAT_DEVICE is empty" in text
    assert ("state", True) in card.calls


def row_of(text, mode):
    return re.search(r'<tr class="mode" id="%s">.*?</tr>' % mode, text, re.S).group(0)


def forms_in(row):
    """(posted mode, button text, disabled) for each form in a row."""
    out = []
    for f in re.findall(r'<form method="post" action="/mode">.*?</form>', row, re.S):
        value = re.search(r'name="mode" value="([^"]*)"', f).group(1)
        button = re.search(r'<button([^>]*)>(.*?)</button>', f, re.S)
        out.append((value, button.group(2).strip(), "disabled" in button.group(1)))
    return out


# A missing radio port holds nothing back (2026-12-01): only a missing qFT8 does.
@pytest.mark.parametrize("missing, blocked", [(None, False), ("no-qft8", True), ("no-port", False)])
def test_a_failed_bridge_can_be_switched_off_or_tried_again(client, card, missing, blocked):
    card.state_value["modes"].update(bridge="failed", bridge_error="it broke")
    if missing == "no-qft8":
        card.state_value["qft8"].update(installed=False, fetch="")
    elif missing == "no-port":
        card.state_value["radio"]["cat_device"] = ""
    row = row_of(page(client.get("/")), "bridge")
    # The edge says what the words say: without qFT8 the bridge is shown off.
    assert ('class="status %s"' % ("off" if missing == "no-qft8" else "failed")) in row and "it broke" in row
    assert forms_in(row) == [("standby", "Switch off", False), ("bridge", "Try again", blocked)]
    r = client.post("/mode", data={"mode": "standby"})
    assert r.status_code == 200
    assert card.named("set_mode") == [("set_mode", "standby")]
    r = client.post("/mode", data={"mode": "bridge"})
    if blocked:
        assert r.status_code == 400
        assert card.named("set_mode") == [("set_mode", "standby")]
    else:
        assert card.named("set_mode")[-1] == ("set_mode", "bridge")


def test_a_failed_emulator_can_be_switched_off(card, make_client):
    card.state_value["modes"].update(emulator="failed", emulator_error="link705d: no port")
    client = make_client(emulator_ready=True)
    row = row_of(page(client.get("/")), "emulator")
    assert 'class="status failed"' in row and "link705d: no port" in row
    assert forms_in(row) == [("standby", "Switch off", False), ("emulator", "Try again", False)]
    assert client.post("/mode", data={"mode": "standby"}).status_code == 200
    assert card.named("set_mode") == [("set_mode", "standby")]


def test_standby_is_never_refused(client, card):
    card.state_value["qft8"].update(installed=False, fetch="")
    card.state_value["radio"]["cat_device"] = ""
    for bridge, emulator in [("inactive", "inactive"), ("failed", "failed"), ("active", "failed"),
                             ("failed", "active")]:
        card.state_value["modes"].update(bridge=bridge, emulator=emulator)
        assert client.post("/mode", data={"mode": "standby"}).status_code == 200, (bridge, emulator)
    assert card.named("set_mode") == [("set_mode", "standby")] * 4


def test_switch_calls_helper(client, card):
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 200
    assert card.named("set_mode") == [("set_mode", "bridge")]
    client.post("/mode", data={"mode": "standby"})
    assert card.named("set_mode")[-1] == ("set_mode", "standby")


def test_state_is_read_again_after_a_change(client, card):
    def switched(mode):
        card.calls.append(("set_mode", mode))
        card.state_value["modes"]["bridge"] = "active"
        return Result(True, "", "")
    card.set_mode = switched
    text = page(client.post("/mode", data={"mode": "bridge"}))
    assert 'class="status running"' in text
    assert len(card.named("state")) == 2


def test_unknown_mode_is_refused(client, card):
    assert client.post("/mode", data={"mode": "cw"}).status_code == 400
    assert client.post("/mode").status_code == 400
    assert card.named("set_mode") == []


OLD_NOTE = ("Only one holds the radio: switching one on switches the others off. All off = standby. "
            "The choice is kept across reboots.")
NEW_NOTE = ("Only one holds the radio: switching the bridge, TCI, Varanny or Hamlib Streaming on "
            "switches the others off. "
            "All off = standby. The choice is kept across reboots.")


def test_the_emulator_is_hidden_until_it_is_built(card, make_client):
    client = make_client()
    text = page(client.get("/"))
    assert 'id="emulator"' not in text
    # The emulator's hint; Varanny's row has its own ("for RadioMail and other
    # Winlink programs").
    assert "IC-705 Emulator" not in text and '<div class="hint">for RadioMail</div>' not in text
    assert NEW_NOTE in text and OLD_NOTE not in text
    r = client.post("/mode", data={"mode": "emulator"})
    assert r.status_code == 400
    assert "not built yet" in page(r)
    assert card.named("set_mode") == []


def test_the_emulator_is_shown_once_it_is_built(card, make_client):
    client = make_client(emulator_ready=True)
    text = page(client.get("/"))
    row = row_of(text, "emulator")
    assert "IC-705 Emulator" in row and "for RadioMail" in row
    assert "not built yet" not in text
    assert OLD_NOTE in text and NEW_NOTE not in text
    assert client.post("/mode", data={"mode": "emulator"}).status_code == 200
    assert card.named("set_mode") == [("set_mode", "emulator")]


def test_bridge_greyed_without_qft8(client, card):
    card.state_value["qft8"].update(installed=False, version="", fetch="")
    text = page(client.get("/"))
    row = row_of(text, "bridge")
    assert ('qFT8 is not installed yet: install it on the <a href="/qft8">qFT8 page</a>.'
            in " ".join(row.split()))
    assert "Download now" not in text and 'action="/qft8/fetch"' not in text
    assert "disabled" in row
    assert REFRESH not in client.get("/").data
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 400
    assert "qFT8 is not installed yet: install it on the qFT8 page." in page(r)
    assert "Download" not in page(r)
    assert card.named("set_mode") == []


@pytest.mark.parametrize("emulator_ready", [False, True])
def test_no_radio_port_never_holds_the_bridge_back(make_client, card, emulator_ready):
    card.state_value["radio"].update(model="", cat_device="", check="")
    client = make_client(emulator_ready=emulator_ready)
    text = page(client.get("/"))
    row = row_of(text, "bridge")
    assert "disabled" not in row and 'class="switch dis"' not in row
    assert 'href="/initialize"' not in row
    assert "No radio port" not in text and "no radio port" not in text.lower()
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 200
    assert "No radio port" not in page(r)
    assert card.named("set_mode") == [("set_mode", "bridge")]


def test_a_running_bridge_can_always_be_switched_off(client, card):
    card.state_value["modes"]["bridge"] = "active"
    card.state_value["radio"]["cat_device"] = ""
    assert client.post("/mode", data={"mode": "standby"}).status_code == 200
    assert card.named("set_mode") == [("set_mode", "standby")]


BEING_INSTALLED = 'qFT8 is being installed: see the <a href="/qft8">qFT8 page</a>.'


@pytest.mark.parametrize("word", ["downloading", "checking", "installing"])
@pytest.mark.parametrize("installed", [False, True])
def test_an_install_in_progress_points_at_the_qft8_page(client, card, word, installed):
    card.state_value["qft8"].update(installed=installed, fetch=word)
    r = client.get("/")
    text = page(r)
    assert BEING_INSTALLED in " ".join(row_of(text, "bridge").split())
    assert "Download now" not in text and 'action="/qft8/fetch"' not in text
    assert b'content="5; url=/"' in r.data


@pytest.mark.parametrize("word", ["downloading", "checking", "installing"])
def test_the_bridge_cannot_be_switched_on_during_an_install(client, card, word):
    card.state_value["qft8"]["fetch"] = word
    row = row_of(page(client.get("/")), "bridge")
    assert 'class="switch dis"' in row and "disabled" in row
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 400
    assert "qFT8 is being installed. Wait until it is done." in page(r)
    card.state_value["modes"]["bridge"] = "active"
    assert client.post("/mode", data={"mode": "bridge"}).status_code == 400
    assert card.named("set_mode") == []
    assert client.post("/mode", data={"mode": "standby"}).status_code == 200
    assert card.named("set_mode") == [("set_mode", "standby")]


BEING_REMOVED = 'qFT8 is being removed: see the <a href="/qft8">qFT8 page</a>.'


@pytest.mark.parametrize("installed", [False, True])
def test_a_removal_in_progress_points_at_the_qft8_page_and_greys_the_switch(client, card, installed):
    card.state_value["qft8"].update(installed=installed, fetch="removing")
    r = client.get("/")
    row = " ".join(row_of(page(r), "bridge").split())
    assert BEING_REMOVED in row
    assert "being installed" not in row
    assert 'class="switch dis"' in row and "disabled" in row
    assert b'content="5; url=/"' in r.data
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 400
    assert "qFT8 is being removed. Wait until it is done." in page(r)
    assert card.named("set_mode") == []
    assert client.post("/mode", data={"mode": "standby"}).status_code == 200


@pytest.mark.parametrize("word", ["failed", "done", ""])
def test_no_install_in_progress_says_nothing_of_it(client, card, word):
    card.state_value["qft8"].update(fetch=word, fetch_reason="it broke")
    r = client.get("/")
    assert "being installed" not in page(r)
    assert REFRESH not in r.data


def test_no_refresh_when_idle(client):
    assert REFRESH not in client.get("/").data


def test_no_radio_warning(make_client, card):
    client = make_client(emulator_ready=True)
    assert "no radio" not in page(client.get("/")).lower()
    card.state_value["radio"]["check"] = "no-answer"
    text = page(client.get("/"))
    assert re.search(r'<p class="warning">[^<]*no radio', text)


def test_radio_settings_mismatch_warning(make_client, card):
    client = make_client(emulator_ready=True)
    warning = ("The radio port saved on the Initialize page and the bridge's own settings "
               "disagree. Save the Initialize page again.")
    assert "disagree" not in page(client.get("/"))
    card.state_value["radio"]["check"] = "mismatch"
    text = page(client.get("/"))
    assert re.search(r'<p class="warning">%s</p>' % re.escape(warning), text)
    assert "no radio on the saved port" not in text


@pytest.mark.parametrize("check", ["no-answer", "mismatch"])
def test_no_radio_check_warnings_until_the_emulator_is_built(client, card, check):
    card.state_value["radio"]["check"] = check
    text = page(client.get("/"))
    assert 'class="warning"' not in text
    assert "no radio on the saved port" not in text and "disagree" not in text


PASS_THROUGH = ("qFT8 finds the bridge by its name on the same network. If it does not, type the "
                "address by hand. Then the password. "
                "In qFT8, choose your radio's type, its port and its sound device. "
                "The card passes every radio that is plugged in through to the client. "
                'Sound levels are on the <a href="/sound">Sound page</a>.')


def box(text):
    return re.search(r'<div class="box">\s*<h2>Enter in qFT8 on the client</h2>.*?</div>\s*<hr>',
                     text, re.S).group(0)


def test_phone_settings_box(client, card):
    card.results["bridge_password"] = Result(True, "kept-secret-1\n", "")
    text = page(client.get("/"))
    b = box(text)
    assert re.search(r'<div class="kv"><span>Bridge name</span><span>TX-500MP</span></div>', b)
    assert '<div class="kv"><span>Password</span>' in b
    assert '<div class="kv"><span>Address</span><span>tx-500mp.local or 10.42.0.1</span></div>' in b
    assert b.index("<span>Address</span>") < b.index("<span>Password</span>") < b.index("<span>Bridge name</span>")
    assert 'value="show"' in b and ">New password<" in b and ">Set password<" in b
    assert '<p class="note">%s</p>' % PASS_THROUGH in html.unescape(b)
    for gone in ("Radio type", "Radio port", "Baud", "TX-500<", "CP2102N", "9600",
                 "selects DIG on the radio itself", "Never select a CW mode"):
        assert gone not in b, gone
    assert "kept-secret-1" not in text
    assert card.named("bridge_password") == []
    assert NEW_NOTE in text


def test_phone_settings_box_once_the_emulator_is_built(make_client, card):
    card.results["bridge_password"] = Result(True, "kept-secret-1\n", "")
    text = page(make_client(emulator_ready=True).get("/"))
    assert "Enter in qFT8 on the client" in text
    assert "TX-500MP" in text
    assert "TX-500" in text
    assert "CP2102N USB to UART Bridge …709d3b5f" in text
    assert "9600" in text
    assert "it selects DIG on the radio itself" in text
    assert "Never select a CW mode in qFT8" in text
    assert PASS_THROUGH not in html.unescape(text)
    assert "kept-secret-1" not in text
    assert card.named("bridge_password") == []


def test_show_password(client, card):
    card.results["bridge_password"] = Result(True, "kept-secret-1\n", "")
    r = client.post("/bridge-password", data={"action": "show"})
    assert r.status_code == 200
    assert "kept-secret-1" in page(r)
    assert card.named("bridge_password") == [("bridge_password", "show")]
    # the next page does not carry it
    assert "kept-secret-1" not in page(client.get("/"))


def once_from(r):
    """The one-time token of the bridge password's New (its confirmation)
    or Set (the Main page) form, as a browser sends it back."""
    return re.search(r'name="once" value="([A-Za-z0-9_-]+)"', page(r)).group(1)


def test_new_password_asks_first(client, card):
    card.results["bridge_password"] = Result(True, "fresh-pass-9\n", "")
    r = client.post("/bridge-password", data={"action": "new"})
    assert r.status_code == 200
    assert "every client" in page(r).lower() and "phone" not in page(r).lower()
    assert 'name="confirm" value="yes"' in page(r)
    assert card.named("bridge_password") == []
    r = client.post("/bridge-password", data={"action": "new", "confirm": "yes", "once": once_from(r)})
    assert card.named("bridge_password") == [("bridge_password", "new")]
    assert "fresh-pass-9" in page(r)


def test_set_password(client, card):
    card.results["bridge_password"] = Result(True, "my-own-pass-1\n", "")
    r = client.post("/bridge-password", data={"action": "set", "password": "my-own-pass-1",
                                              "once": once_from(client.get("/"))})
    assert card.named("bridge_password") == [("bridge_password", "set", "my-own-pass-1")]
    assert "my-own-pass-1" in page(r)
    card.results["bridge_password"] = Result(
        False, "", "bridge-password: the password must be 8 to 64 characters long\n")
    r = client.post("/bridge-password", data={"action": "set", "password": "short",
                                              "once": once_from(client.get("/"))})
    assert r.status_code == 200
    assert "the password must be 8 to 64 characters long" in page(r)
    assert "short" not in re.sub(r"<[^>]*>", "", page(r)).replace(
        "the password must be 8 to 64 characters long", "")


def test_set_password_form_says_what_a_password_may_contain(client):
    text = page(client.get("/"))
    form = re.search(r'<form method="post" action="/bridge-password" class="row">.*?</form>\s*<p class="note">(.*?)</p>',
                     text, re.S)
    assert form, "no note after the Set password form"
    assert form.group(1) == "8 to 64 characters: letters, digits and - _ . + = @ % : , / ! ? * ^ ~"
    assert "no spaces" not in text


def test_password_forms_greyed_without_qft8(client, card):
    card.state_value["qft8"].update(installed=False, fetch="")
    card.state_value["bridge"]["has_password"] = False
    r = client.post("/bridge-password", data={"action": "new", "confirm": "yes"})
    assert r.status_code == 400
    r = client.post("/bridge-password", data={"action": "set", "password": "my-own-pass-1"})
    assert r.status_code == 400
    assert card.named("bridge_password") == []


def test_unknown_password_action_is_refused(client, card):
    assert client.post("/bridge-password", data={"action": "print"}).status_code == 400
    assert card.named("bridge_password") == []


@pytest.mark.parametrize("action, words", [("reboot", "Reboot"), ("poweroff", "Shut down")])
def test_reboot_and_shutdown_ask_first(client, card, action, words):
    r = client.post("/power", data={"action": action})
    assert r.status_code == 200
    assert words in page(r)
    assert 'name="confirm" value="yes"' in page(r)
    assert card.named("power") == []
    r = client.post("/power", data={"action": action, "confirm": "yes"})
    assert r.status_code == 200
    assert card.named("power") == [("power", action)]


@pytest.mark.parametrize("ready, words", [
    (False, "The bridge stops and starts again when the card is back."),
    (True, "The bridge or emulator stops and starts again when the card is back.")])
def test_reboot_names_the_emulator_only_once_it_is_built(make_client, ready, words):
    r = make_client(emulator_ready=ready).post("/power", data={"action": "reboot"})
    assert r.status_code == 200
    assert words in page(r)
    if not ready:
        assert "emulator" not in page(r)


def test_the_factory_reset_button_is_in_the_row_with_reboot_and_shut_down(client, card):
    text = page(client.get("/"))
    foot = re.search(r'<div class="foot">(.*?)</div>', text, re.S).group(1)
    buttons = re.findall(r'<form method="post" action="([^"]*)">.*?<button class="([^"]*)">([^<]*)</button></form>',
                         foot, re.S)
    assert buttons == [("/power", "btn plain", "Reboot"), ("/power", "btn plain", "Shut down"),
                       ("/factory-reset", "btn danger", "Factory reset")]
    assert card.named("factory_reset") == []


def test_unknown_power_action_is_refused(client, card):
    assert client.post("/power", data={"action": "halt", "confirm": "yes"}).status_code == 400
    assert card.named("power") == []


def test_helper_failure_is_a_message(client, card):
    card.results["set_mode"] = Result(False, "", "bridge-precheck: QFT8_CAT_DEVICE is empty")
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 200
    assert "bridge-precheck: QFT8_CAT_DEVICE is empty" in page(r)


def test_timed_out_helper_says_the_card_is_still_working(client, card):
    card.results["set_mode"] = TIMED_OUT
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 200
    assert "still working" in page(r)
    assert "look again in a minute" in page(r).lower()


def test_a_helper_that_says_timed_out_is_an_ordinary_failure(client, card):
    card.results["set_mode"] = Result(False, "", "timed out")
    text = page(client.post("/mode", data={"mode": "bridge"}))
    assert "still working" not in text
    assert "timed out" in text


def test_state_failure_is_a_message():
    card = FakeCard(state_value=CardError("card-state gave no answer in 15 seconds"))
    from link705web.app import create_app
    r = Client(create_app(card)).get("/")
    assert r.status_code == 503
    assert "state could not be read" in page(r)
    assert "Traceback" not in page(r)


def test_text_from_the_card_is_escaped(client, card):
    card.state_value["network"].update(on="client", name="<script>alert(1)</script>",
                                       nearby=["<script>alert(1)</script>"])
    card.state_value["modes"].update(bridge="failed", bridge_error="<b>x</b>")
    text = page(client.get("/"))
    assert "<script>" not in text and "<b>x</b>" not in text
    assert "&lt;script&gt;alert(1)&lt;/script&gt;" in text
    assert "&lt;b&gt;x&lt;/b&gt;" in text


def test_no_scripts_and_no_outside_resources(make_client):
    text = page(make_client(emulator_ready=True).get("/"))
    assert "<script" not in text
    assert "style=" not in text
    assert not re.search(r'(src|href)="(https?:)?//', text)


# A failed mode's reason is cleared only when the Main page shows it.

def clears(card):
    return ("state", True) in card.calls


def test_main_page_clears_a_failed_mode(client, card):
    card.state_value["modes"].update(bridge="failed", bridge_error="it broke")
    assert "it broke" in page(client.get("/"))
    assert clears(card)


@pytest.mark.parametrize("path, data", [
    ("/power", {"action": "reboot"}),
    ("/power", {"action": "poweroff"}),
    ("/bridge-password", {"action": "new"}),
])
def test_confirm_pages_do_not_clear(client, card, path, data):
    card.state_value["modes"].update(bridge="failed", bridge_error="it broke")
    r = client.post(path, data=data)
    assert 'name="confirm" value="yes"' in page(r)
    assert not clears(card)


def test_power_done_does_not_clear(client, card):
    card.state_value["modes"].update(bridge="failed", bridge_error="it broke")
    client.post("/power", data={"action": "reboot", "confirm": "yes"})
    assert not clears(card)


def test_foreign_host_does_not_clear(client, card):
    card.state_value["modes"].update(bridge="failed", bridge_error="it broke")
    r = client.get("/", headers={"Host": "evil.example", "Origin": None})
    assert r.status_code == 403
    assert not clears(card)


def test_unreadable_state_does_not_clear():
    card = FakeCard(state_value=CardError("no"))
    from link705web.app import create_app
    assert Client(create_app(card)).get("/").status_code == 503
    assert not clears(card)


def test_new_password_is_shown_when_the_reread_fails(client, card):
    card.results["bridge_password"] = Result(True, "fresh-pass-9\n", "")
    real_state = card.state

    def state(clear_failed=False):
        # only the read that follows the action fails
        if card.calls and card.calls[-1][0] == "bridge_password":
            card.calls.append(("state", clear_failed))
            raise CardError("card-state gave no answer in 15 seconds")
        return real_state(clear_failed)
    card.state = state
    ask = client.post("/bridge-password", data={"action": "new"})
    r = client.post("/bridge-password", data={"action": "new", "confirm": "yes", "once": once_from(ask)})
    assert r.status_code == 200
    assert "fresh-pass-9" in page(r)
    r = client.post("/bridge-password", data={"action": "set", "password": "fresh-pass-9",
                                              "once": once_from(client.get("/"))})
    assert r.status_code == 200
    assert "fresh-pass-9" in page(r)


# --- What a client enters: the address ---

def address_row(text):
    m = re.search(r'<div class="kv"><span>Address</span><span>(.*?)</span></div>', text)
    assert m, "no Address row"
    return m.group(1)


@pytest.mark.parametrize("mdns, hosts, want", [
    ("tx-500mp.local", ["tx-500mp.local", "link705.local", "192.168.1.5", "fe80::1"], "tx-500mp.local or 192.168.1.5"),
    ("tx-500mp.local", ["tx-500mp.local", "127.0.0.1", "fe80::1", "10.42.0.1"], "tx-500mp.local or 10.42.0.1"),
    (None, ["link705.local", "192.168.1.5"], "192.168.1.5"),
    ("tx-500mp.local", ["tx-500mp.local", "link705.local"], "tx-500mp.local"),
    (None, ["link705.local", "fe80::1"], "[fe80::1]"),
    (None, ["link705.local"], "not on a network"),
    (None, ["link705.local", "169.254.3.4", "fd00::5"], "[fd00::5]"),
    ("tx-500mp.local", ["tx-500mp.local", "169.254.3.4", "192.168.1.5"], "tx-500mp.local or 192.168.1.5"),
    ("tx-500mp.local", ["tx-500mp.local", "169.254.3.4"], "tx-500mp.local"),
])
def test_the_address_row(client, card, mdns, hosts, want):
    card.state_value["network"]["mdns"] = mdns
    card.state_value["hosts"] = hosts
    host = hosts[0] if hosts[0] != "127.0.0.1" else "tx-500mp.local"
    r = client.get("/", headers={"Host": host, "Origin": "http://" + host})
    assert address_row(page(r)) == want


def test_the_mode_row_says_who_runs_qft8(client):
    row = re.search(r'<tr class="mode" id="bridge">.*?</tr>', page(client.get("/")), re.S).group(0)
    assert '<div class="hint">for qFT8 on a phone, tablet or computer</div>' in row


def test_no_page_says_phone_for_the_device_that_runs_qft8(client, card):
    for path in ("/", "/wifi", "/sound", "/qft8"):
        text = page(client.get(path)).lower()
        assert "on the phone" not in text and "phones" not in text, path
        # Every "phone" left is in one of these whole phrases.
        for phrase in ("on your phone or computer", "your phone or computer will lose",
                       "for qft8 on a phone, tablet or computer"):
            text = text.replace(phrase, "")
        assert "phone" not in text, (path, text[text.find("phone") - 40:text.find("phone") + 40])


# --- Whether the bridge is on ---

def bridge_row(text):
    return re.search(r'<tr class="mode" id="bridge">.*?</tr>', text, re.S).group(0)


def test_the_bridge_is_off(client, card):
    row = bridge_row(page(client.get("/")))
    assert 'class="status off"' in row
    assert ('<div class="state off">Bridge is Off<span class="more"> · switch it on to use the radio '
            'from qFT8</span></div>') in html.unescape(row)


def test_the_bridge_is_off_and_cannot_be_switched_on(client, card):
    card.state_value["qft8"].update(installed=False, present=False, version="")
    row = bridge_row(page(client.get("/")))
    assert '<div class="state off">Bridge is Off</div>' in row
    assert "switch it on" not in row
    assert "qFT8 is not installed yet" in row


def test_the_bridge_is_on(client, card):
    card.state_value["modes"]["bridge"] = "active"
    row = bridge_row(page(client.get("/")))
    assert 'class="status running"' in row
    assert '<div class="state on">Bridge is On</div>' in row
    assert 'aria-label="Switch off"' in row


def test_the_bridge_has_failed(client, card):
    card.state_value["modes"].update(bridge="failed", bridge_error="qft8-bridge-run: no qFT8")
    text = page(client.get("/"))
    row = bridge_row(text)
    assert 'class="status failed"' in row
    assert '<div class="state failed">Bridge has failed</div>' in row
    assert row.index('class="state failed"') < row.index('class="reason"')


@pytest.mark.parametrize("bridge, word", [("inactive", "Bridge is Off"), ("active", "Bridge is On"),
                                          ("failed", "Bridge has failed")])
@pytest.mark.parametrize("path", ["/", "/wifi"])
def test_the_head_line_says_the_bridges_state(client, card, bridge, word, path):
    card.state_value["modes"]["bridge"] = bridge
    card.state_value["network"].update(on="client", name="HomeWiFi")
    text = html.unescape(head(page(client.get(path))))
    assert text == 'on "HomeWiFi" · %s · SD card is read-only' % word


def test_the_head_line_without_qft8_says_off(client, card):
    card.state_value["qft8"].update(installed=False, present=False, version="")
    card.state_value["modes"]["bridge"] = "failed"
    assert " · Bridge is Off · " in html.unescape(head(page(client.get("/sound"))))


@pytest.mark.parametrize("emulator, line, word", [
    ("active", '<div class="state on">Emulator is On</div>', "Emulator is On"),
    ("inactive", '<div class="state off">Emulator is Off', "Bridge is Off"),
    ("failed", '<div class="state failed">Emulator has failed</div>', "Emulator has failed"),
])
def test_the_emulators_row_and_head_line(make_client, card, emulator, line, word):
    card.state_value["modes"]["emulator"] = emulator
    text = page(make_client(emulator_ready=True).get("/"))
    row = re.search(r'<tr class="mode" id="emulator">.*?</tr>', text, re.S).group(0)
    assert line in row
    assert " · %s · " % word in html.unescape(head(text))



@pytest.mark.parametrize("unit", ["failed", "active"])
def test_without_qft8_the_row_and_the_head_line_both_say_off(client, card, unit):
    card.state_value["qft8"].update(installed=False, present=False, version="")
    card.state_value["modes"]["bridge"] = unit
    text = page(client.get("/"))
    row = bridge_row(text)
    assert '<div class="state off">Bridge is Off</div>' in row
    assert "Bridge has failed" not in row and "Bridge is On" not in row
    assert " · Bridge is Off · " in html.unescape(head(text))


@pytest.mark.parametrize("unit", ["failed", "active"])
def test_without_qft8_the_status_edge_is_off_like_the_words(client, card, unit):
    card.state_value["qft8"].update(installed=False, fetch="")
    card.state_value["modes"]["bridge"] = unit
    row = row_of(page(client.get("/")), "bridge")
    assert 'class="status off"' in row
    assert "Bridge is Off" in row


def test_the_row_of_power_buttons_wraps_when_it_does_not_fit(client):
    """With a large smallest font size on a narrow phone the three buttons
    are wider than the page: the last one goes under, not off the edge."""
    css = client.get("/static/style.css").get_data(as_text=True)
    rule = re.search(r'(?<![\w.-])\.foot\s*\{([^}]*)\}', css).group(1)
    assert re.search(r'flex-wrap:\s*wrap', rule)



# --- The Tailscale row ---

def ts_row(text):
    return re.search(r'<tr class="mode" id="tailscale">.*?</tr>', text, re.S).group(0)


def ts_state(card, **kw):
    card.state_value["network"]["on"] = "client"
    card.state_value["tailscale"].update(**kw)


def row_text(text):
    return " ".join(re.sub(r"<[^>]+>", " ", ts_row(text)).split())


def test_the_row_comes_after_the_bridges_with_the_same_markup(client, card):
    text = page(client.get("/"))
    assert text.index('id="bridge"') < text.index('id="tailscale"')
    b = re.search(r'<tr class="mode" id="bridge">.*?</tr>', text, re.S).group(0)
    t = ts_row(text)
    cells = lambda row: re.findall(r'<td class="([^"]*)"', row)
    assert cells(t) == cells(b)
    assert '<td class="sw"><form method="post" action="/tailscale/switch">' in t
    assert '<td class="sw"><form method="post" action="/mode">' in b
    assert '<button class="switch"' in t and '<button class="switch"' in b
    assert t.count("<td") == b.count("<td") == 3


def test_row_off(client, card):
    t = ts_row(page(client.get("/")))
    assert "Tailscale is Off" in t and "operate your radio from internet" in t
    assert 'name="to" value="on"' in t and 'class="switch"' in t and 'aria-label="Switch on"' in t
    assert 'class="status off"' in t


@pytest.mark.parametrize("fields, line", [
    (dict(switch=True, state="not-installed"), "Tailscale is On · not installed"),
    (dict(switch=True, installed=True, state="needs-login"), "Tailscale is On · not joined"),
    (dict(switch=True, installed=True, joined=True, state="starting", network="example.ts.net"),
     "Tailscale is On · joined, waiting for its address"),
    (dict(switch=True, installed=True, joined=True, state="connected", in_force=True,
          bridge_bind="100.101.102.103", address="100.101.102.103", network="example.ts.net"),
     "Tailscale is On · bridge listens on Tailscale only"),
    (dict(switch=True, installed=True, joined=True, state="connected", in_force=True, bridge_bind="all"),
     "Tailscale is On · connected"),
    (dict(switch=True, installed=True, joined=True, state="invalid"),
     "Tailscale is On · sign-in no longer valid"),
    (dict(switch=True, installed=True, joined=True, state="ap"),
     "Tailscale is On · stopped: the card is its own network"),
    (dict(switch=True, state="not-installed", fetch="installing"), "Tailscale is On · being installed"),
    # a "removing" left by an earlier build is no status
    (dict(switch=True, installed=True, state="starting", fetch="removing"), "Tailscale is On · not joined"),
])
def test_main_row_off_on_states(client, card, fields, line):
    ts_state(card, **fields)
    text = page(client.get("/"))
    assert line in row_text(text)
    t = ts_row(text)
    assert 'name="to" value="off"' in t and 'class="switch on"' in t and 'aria-label="Switch off"' in t


def test_the_dot_is_green_only_while_in_force(client, card):
    ts_state(card, switch=True, installed=True, joined=True, state="connected", in_force=True,
             bridge_bind="100.101.102.103")
    assert 'class="status running"' in ts_row(page(client.get("/")))
    ts_state(card, in_force=False, bridge_bind="")
    assert 'class="status off"' in ts_row(page(client.get("/")))


def test_the_row_points_at_the_tab(client, card):
    ts_state(card, switch=True, state="not-installed")
    assert 'install it on the <a href="/tailscale">Tailscale page</a>' in ts_row(page(client.get("/")))
    ts_state(card, installed=True, state="needs-login")
    assert '<a href="/tailscale">Tailscale page</a>' in ts_row(page(client.get("/")))
    ts_state(card, switch=False)
    assert 'href="/tailscale"' not in page(client.get("/"))


@pytest.mark.parametrize("switch", [True, False])
def test_main_names_the_network_of_a_joined_card_when_off(client, card, switch):
    ts_state(card, switch=switch, installed=True, joined=True, network="example.ts.net", state="starting")
    assert "in the Tailscale network example.ts.net" in row_text(page(client.get("/")))
    ts_state(card, network="")
    assert "in a Tailscale network" in row_text(page(client.get("/")))
    ts_state(card, joined=False, network="example.ts.net")
    line = row_text(page(client.get("/")))
    assert not re.search(r"\bin (a|the) Tailscale network", line)


def test_main_does_not_repeat_the_way_in_under_the_switch(client, card):
    # Sardar, 2026-12-13: the row under the switch does not say how to connect;
    # the box "Enter in qFT8 on the client" does, and it alone.
    card.state_value["modes"]["bridge"] = "active"
    ts_state(card, switch=True, installed=True, joined=True, state="connected", in_force=True, network="example.ts.net",
             address="100.101.102.103", dns_name="link705.example.ts.net", bridge_bind="100.101.102.103")
    text = page(client.get("/"))
    row = row_text(text)
    assert "example.ts.net" not in row and "in Tailscale as" not in row and "Tailscale network" not in row
    assert "operate your radio from internet" in row
    assert '<div class="kv"><span>Address</span><span>link705.example.ts.net or 100.101.102.103</span></div>' in text


@pytest.mark.parametrize("switch", [True, False])
def test_main_names_the_network_while_the_address_row_does_not_name_the_card(client, card, switch):
    # A join that is not the owner's is still seen: while the Address row is
    # the local one, the row names the network, never the way in.
    ts_state(card, switch=switch, installed=True, joined=True, state="starting", network="example.ts.net",
             dns_name="link705.example.ts.net")
    text = page(client.get("/"))
    assert "link705.example.ts.net" not in text
    row = row_text(text)
    assert "in the Tailscale network example.ts.net" in row and "in Tailscale as" not in row
    ts_state(card, dns_name="")
    row = row_text(page(client.get("/")))
    assert "in the Tailscale network example.ts.net" in row and "in Tailscale as" not in row
    ts_state(card, network="", dns_name="link705.example.ts.net")
    row = row_text(page(client.get("/")))
    assert "in a Tailscale network" in row and "in Tailscale as" not in row
    ts_state(card, joined=False)
    assert not re.search(r"\bin (a|the) Tailscale network", row_text(page(client.get("/"))))


@pytest.mark.parametrize("value", [5, None, ["link705.example.ts.net"]])
def test_main_draws_a_full_name_that_is_not_a_string_as_empty(client, card, value):
    ts_state(card, switch=True, installed=True, joined=True, state="connected", network="example.ts.net",
             dns_name=value)
    row = row_text(page(client.get("/")))
    assert "in the Tailscale network example.ts.net" in row and "in Tailscale as" not in row


@pytest.mark.parametrize("value", ["<script>x</script>", "link 705.example.ts.net", "<b>.example.ts.net", "l\u00efnk705.example.ts.net",
                                 "link705", "-x.example.ts.net", "a" * 64 + ".example.ts.net", "x..example.ts.net"])
def test_a_full_name_that_is_not_a_dns_name_does_not_arrive(client, card, value):
    ts_state(card, switch=True, installed=True, joined=True, network="example.ts.net", dns_name=value)
    text = page(client.get("/"))
    assert "script" not in text and "705.example" not in text
    row = row_text(text)
    assert "in the Tailscale network example.ts.net" in row and "in Tailscale as" not in row


OLD_PARAGRAPH = ("qFT8 finds the bridge by its name on the same network. If it does not, type the address by "
                 "hand. Then the password.")


def ts_in_force(card, bridge, bind):
    card.state_value["modes"]["bridge"] = bridge
    ts_state(card, switch=True, installed=True, joined=True, state="connected", in_force=True,
             address="100.101.102.103", dns_name="link705.example.ts.net", bridge_bind=bind)


def test_in_force_with_the_bridge_off_says_enter_the_password(client, card):
    ts_in_force(card, "inactive", "")
    text = html.unescape(page(client.get("/")))
    assert "finds the bridge by its name" not in text
    assert "Enter the password. In qFT8, choose your radio's type" in text


def test_in_force_and_bound_says_enter_the_password(client, card):
    ts_in_force(card, "active", "100.101.102.103")
    text = html.unescape(page(client.get("/")))
    assert "finds the bridge by its name" not in text and "Enter the password." in text


def test_in_force_with_the_bridge_running_unbound_keeps_the_sentence(client, card):
    ts_in_force(card, "active", "all")
    text = html.unescape(page(client.get("/")))
    assert OLD_PARAGRAPH in text and "Enter the password." not in text


def test_not_in_force_keeps_the_sentence(client, card):
    ts_in_force(card, "active", "all")
    card.state_value["tailscale"]["in_force"] = False
    text = html.unescape(page(client.get("/")))
    assert OLD_PARAGRAPH in text and "Enter the password." not in text


def test_main_says_key_expiry_on_a_connected_card_without_a_name_line(client, card):
    ts_state(card, switch=True, installed=True, joined=True, state="connected", in_force=True, network="example.ts.net",
             address="100.101.102.103", dns_name="link705.example.ts.net", key_expiry="2027-06-11")
    row = ts_row(page(client.get("/")))
    assert '<div class="hint">key expiry is on: see the <a href="/tailscale">Tailscale page</a></div>' in row
    assert "example.ts.net" not in row


def test_main_says_key_expiry_is_on_with_a_link_to_the_tab(client, card):
    ts_state(card, switch=True, installed=True, joined=True, state="connected", network="example.ts.net",
             key_expiry="2027-06-11")
    row = ts_row(page(client.get("/")))
    assert '<div class="hint">key expiry is on: see the <a href="/tailscale">Tailscale page</a></div>' in row
    assert row.index("in the Tailscale network example.ts.net") < row.index("key expiry is on")


def test_main_says_key_expiry_is_on_without_a_link_while_switched_off(client, card):
    ts_state(card, switch=False, installed=True, joined=True, state="off", network="example.ts.net",
             key_expiry="2027-06-11")
    text = page(client.get("/"))
    assert '<div class="hint">key expiry is on</div>' in ts_row(text)
    assert 'href="/tailscale"' not in text


@pytest.mark.parametrize("value", ["off", ""])
def test_main_says_nothing_of_key_expiry_when_off_or_unknown(client, card, value):
    ts_state(card, switch=True, installed=True, joined=True, state="connected", key_expiry=value)
    assert "key expiry" not in ts_row(page(client.get("/"))).lower()


def test_main_says_nothing_of_key_expiry_for_a_card_that_has_not_joined(client, card):
    ts_state(card, switch=True, installed=True, joined=False, state="connected", key_expiry="2027-06-11")
    assert "key expiry" not in ts_row(page(client.get("/"))).lower()


def test_the_network_name_is_drawn_as_text(client, card):
    ts_state(card, switch=True, installed=True, joined=True, network="<script>x</script>")
    text = page(client.get("/"))
    assert "<script>x</script>" not in text and "&lt;script&gt;x&lt;/script&gt;" in text


def test_a_state_without_the_tailscale_part_still_draws(client, card):
    card.state_value.pop("tailscale")
    assert "Tailscale is Off" in page(client.get("/"))


def test_no_refresh_for_the_tailscale_row(client, card):
    ts_state(card, switch=True, state="not-installed", fetch="installing")
    assert REFRESH not in client.get("/").data


@pytest.mark.parametrize("fields", [
    {}, dict(switch=True, state="not-installed"), dict(switch=True, installed=True, state="needs-login"),
    dict(switch=True, installed=True, joined=True, state="connected", in_force=True),
    dict(switch=True, state="not-installed", fetch="installing")])
def test_the_row_always_says_what_it_is_for(client, card, fields):
    ts_state(card, **fields)
    assert '<div class="hint">operate your radio from internet</div>' in ts_row(page(client.get("/")))


OLD_NAME_SENTENCES = ("qFT8 finds the bridge by its name on the same network", "type the address by hand",
                      "found under its new name", ".local.")


def test_the_old_paragraphs_about_finding_the_bridge_by_name_stay_unless_it_is_bound(client, card):
    text = page(client.get("/"))
    for words in ("qFT8 finds the bridge by its name on the same network. If it does not, type the address by hand. Then the password.",
                  "in qFT8 the bridge is then found under its new name. The card's address changes with it: &lt;name&gt;.local."):
        assert words in text
    card.state_value["tailscale"].update(switch=True, bridge_bind="all")
    text = page(client.get("/"))                     # not bound ("all"): the paragraphs are as they were
    assert all(words in text for words in (
        "qFT8 finds the bridge by its name on the same network. If it does not, type the address by hand. Then the password.",
        "in qFT8 the bridge is then found under its new name. The card's address changes with it: &lt;name&gt;.local."))


def test_when_the_bridge_is_bound_no_sentence_says_qft8_finds_it_by_name(client, card):
    card.state_value["tailscale"].update(switch=True, bridge_bind="100.101.102.103", in_force=True)
    text = html.unescape(page(client.get("/")))
    for words in OLD_NAME_SENTENCES:
        assert words not in text, words
    assert "qFT8 does not find the bridge by itself through Tailscale: type this address." in text
    assert "In qFT8, choose your radio's type, its port and its sound device." in text
    assert "Leave it empty for the card's own name (link705). The bridge restarts." in text


NOTE_START = "1 to 32 letters, digits or -. Leave it empty for the card's own name (link705)."


def name_note(text):
    m = re.search(r'<p class="note">(1 to 32 letters.*?)</p>', html.unescape(text), re.S)
    return m.group(1)


def test_the_bridge_name_note_without_tailscale_is_the_note_of_before(client, card):
    assert name_note(page(client.get("/"))) == (
        NOTE_START + " The bridge restarts, and in qFT8 the bridge is then found under its new name. "
        "The card's address changes with it: <name>.local.")
    ts_in_force(card, "active", "all")
    card.state_value["tailscale"]["in_force"] = False
    assert name_note(page(client.get("/"))).endswith("The card's address changes with it: <name>.local.")


@pytest.mark.parametrize("bridge, bind", [("inactive", ""), ("active", "100.101.102.103")])
def test_the_bridge_name_note_through_tailscale_alone(client, card, bridge, bind):
    ts_in_force(card, bridge, bind)
    assert name_note(page(client.get("/"))) == (
        NOTE_START + " The bridge restarts. The card's name in Tailscale changes with it.")


def test_the_bridge_name_note_through_tailscale_and_the_wifi(client, card):
    ts_in_force(card, "active", "all")
    assert name_note(page(client.get("/"))) == (
        NOTE_START + " The bridge restarts, and in qFT8 on the Wi-Fi the bridge is then found under its new "
        "name. The card's name changes with it, in Tailscale and on the Wi-Fi (<name>.local).")


# --- SSH: its own page; one line stays here ---

SSH_FRESH = {"offered": True, "user": "pi", "on": False, "generated": False}
SSH_ON = {"offered": True, "user": "pi", "on": True, "generated": True}
SSH_OFF = {"offered": True, "user": "pi", "on": False, "generated": True}
SSH_OLDER = {"offered": True, "user": "pi", "on": True, "generated": False}
SSH_LINE = ('<p class="notice error">The login pi still has the public password of the image this card '
            'was made from (raspberry). Make one of this card\'s own on the <a href="/ssh">SSH page</a>.</p>')


@pytest.mark.parametrize("ssh", [SSH_FRESH, SSH_ON, SSH_OFF, SSH_OLDER])
@pytest.mark.parametrize("lock", ["", "100.101.102.103"])
def test_the_main_page_holds_no_ssh_box_and_no_ssh_button(client, card, ssh, lock):
    card.state_value["ssh"] = dict(ssh)
    card.state_value["tailscale"]["ssh_only"] = lock
    text = page(client.get("/"))
    assert "SSH login" not in text and 'id="ssh"' not in text
    assert 'action="/ssh"' not in text
    assert "SSH password" not in text and "Generate" not in text
    assert "SSH answers only at its Tailscale address" not in text


def test_the_main_page_never_holds_the_ssh_password(client, card):
    card.state_value["ssh"] = dict(SSH_FRESH)
    card.results["ssh_login"] = Result(True, "Abcd-Efgh-jkmn-2345\n", "")
    client.post("/ssh", data={"action": "generate"})
    card.state_value["ssh"] = dict(SSH_ON)
    assert "Abcd-Efgh-jkmn-2345" not in page(client.get("/"))


def test_the_line_for_a_login_with_the_images_public_password(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    card.state_value["ssh"] = dict(SSH_OLDER)
    text = page(client.get("/"))
    assert text.count(SSH_LINE) == 1
    # Where the box was: after the bridge's box, before the reboot row.
    assert text.index("Bridge name") < text.index(SSH_LINE) < text.index('<div class="foot">')


@pytest.mark.parametrize("login, ssh", [
    ({"default_login": True, "default_login_user": "pi"}, SSH_ON),        # a password of its own
    ({"default_login": True, "default_login_user": "pi"}, SSH_OFF),
    ({"default_login": True, "default_login_user": "pi"}, SSH_FRESH),     # SSH off
    ({"default_login": True, "default_login_user": "op"}, SSH_OLDER),     # another login
    ({"default_login": False, "default_login_user": "pi"}, SSH_OLDER),    # a name alone is not believed
    ({}, SSH_OLDER),
    ({"default_login": True, "default_login_user": "pi"},
     {"offered": False, "user": "pi", "on": True, "generated": False}),   # the owner's login
])
def test_the_line_only_in_its_case(client, card, login, ssh):
    card.state_value.update(login)
    card.state_value["ssh"] = dict(ssh)
    text = page(client.get("/"))
    assert "raspberry" not in text and 'href="/ssh">SSH page' not in text
