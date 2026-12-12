"""The Main page's "SSH login" box (card-state's ssh) and POST /ssh: on a
card made from the image SSH is off until a password is generated. The
password is drawn once and generated once: these pages ask nobody who they
are, so there is no second Generate; a forgotten password is replaced only
after a factory reset."""
import re

import pytest

from conftest import Client, FakeCard
from link705web.card import TIMED_OUT, CardError, Result

PASSWORD = "Abcd-Efgh-jkmn-2345"  # made up, in the helper's form
# A card as the image ships it; one with a password generated; that one with
# SSH switched off; a card of an older image, SSH on with the public password.
FRESH = {"offered": True, "user": "pi", "on": False, "generated": False}
ON = {"offered": True, "user": "pi", "on": True, "generated": True}
OFF = {"offered": True, "user": "pi", "on": False, "generated": True}
OLDER = {"offered": True, "user": "pi", "on": True, "generated": False}


def page(r):
    return r.get_data(as_text=True)


def box(text):
    """The SSH login box, or None without it."""
    m = re.search(r'<div class="box" id="ssh">.*?\n</div>', text, re.S)
    return m.group(0) if m else None


def buttons(text):
    return re.findall(r'<button class="btn small plain">([^<]*)</button>', box(text))


def actions(text):
    return re.findall(r'<form method="post" action="/ssh"><input type="hidden" name="action" value="([^"]*)">',
                      box(text))


def test_a_card_set_up_with_the_installer_has_no_box(client, card):
    text = page(client.get("/"))
    assert box(text) is None and "SSH login" not in text
    card.state_value.pop("ssh")  # a state from before the box
    assert box(page(client.get("/"))) is None


def test_a_fresh_card_shows_generate_only(client, card):
    card.state_value["ssh"] = dict(FRESH)
    b = box(page(client.get("/")))
    assert "<h2>SSH login</h2>" in b
    assert '<div class="kv"><span>SSH</span><span>off</span></div>' in b
    assert (buttons(b), actions(b)) == (["Generate"], ["generate"])
    assert "the login pi" in b
    assert "It is shown once and can be generated only once: after that, only a factory reset allows a new one." in b


def test_with_a_password_generated_there_is_no_generate(client, card):
    card.state_value["ssh"] = dict(ON)
    b = box(page(client.get("/")))
    assert '<div class="kv"><span>SSH</span><span>on, for the login pi</span></div>' in b
    assert (buttons(b), actions(b)) == (["Switch SSH off"], ["off"])
    assert "Generate" not in b and "Regenerate" not in b
    assert "It cannot be shown or generated again: if it is forgotten, do a factory reset (below)" in b


def test_switched_off_with_a_password_offers_on_and_no_generate(client, card):
    card.state_value["ssh"] = dict(OFF)
    b = box(page(client.get("/")))
    assert '<div class="kv"><span>SSH</span><span>off</span></div>' in b
    assert (buttons(b), actions(b)) == (["Switch SSH on"], ["on"])
    assert "Generate" not in b
    assert '"Switch SSH on" keeps the password.' in b


def test_a_card_of_an_older_image_can_generate_once_or_switch_off(client, card):
    card.state_value["ssh"] = dict(OLDER)
    b = box(page(client.get("/")))
    assert (buttons(b), actions(b)) == (["Generate", "Switch SSH off"], ["generate", "off"])


def test_the_box_is_above_the_reboot_row_and_never_shows_a_password_by_itself(client, card):
    card.state_value["ssh"] = dict(ON)
    text = page(client.get("/"))
    assert text.index('id="ssh"') < text.index('<div class="foot">')
    assert "SSH password" not in text


def test_generate_switches_ssh_on_and_shows_the_password_once(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")
    r = client.post("/ssh", data={"action": "generate"})
    assert r.status_code == 200
    assert card.named("ssh_login") == [("ssh_login", "generate")]
    b = box(page(r))
    assert '<div class="kv"><span>SSH password</span><span>%s</span></div>' % PASSWORD in b
    assert "ssh pi@tx-500mp.local" in b
    assert "It is shown only this once, and it cannot be generated again: write it down now." in b
    # The state was read again after the helper.
    assert card.calls[-1][0] == "state" and card.calls[-2] == ("ssh_login", "generate")
    # Nowhere else, and not on the next page.
    assert page(r).count(PASSWORD) == 1
    assert PASSWORD not in page(client.get("/"))
    assert r.headers["Cache-Control"] == "no-store"


def test_after_generate_the_button_is_gone(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")

    def now_generated(original=card.ssh_login):
        def call(action):
            result = original(action)
            card.state_value["ssh"] = dict(ON)  # what the card says once the helper is through
            return result
        return call
    card.ssh_login = now_generated()
    b = box(page(client.post("/ssh", data={"action": "generate"})))
    assert buttons(b) == ["Switch SSH off"]
    assert "on, for the login pi" in b


@pytest.mark.parametrize("state", [ON, OFF])
def test_a_second_generate_is_refused_without_asking_the_card_and_without_a_notice(client, card, state):
    card.state_value["ssh"] = dict(state)
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")
    r = client.post("/ssh", data={"action": "generate"})
    assert r.status_code == 400
    assert card.named("ssh_login") == []
    assert PASSWORD not in page(r) and "<span>SSH password</span>" not in page(r)
    # No notice at the top: the box says that it is generated once, and the way out.
    assert '<p class="notice' not in page(r)
    assert "It cannot be shown or generated again: if it is forgotten, do a factory reset (below)" in box(page(r))


def test_the_helpers_own_refusal_of_a_second_generate_is_no_notice_either(client, card):
    # The page was drawn before another browser generated the password: the
    # state here still says none, and the helper is the one that refuses.
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(False, "", "ssh-login: a password was already generated for pi, and "
                                       "it is generated only once. If it is forgotten, do a factory reset")

    def now_generated(original=card.ssh_login):
        def call(action):
            result = original(action)
            card.state_value["ssh"] = dict(ON)
            return result
        return call
    card.ssh_login = now_generated()
    r = client.post("/ssh", data={"action": "generate"})
    assert r.status_code == 400
    assert '<p class="notice' not in page(r) and "<span>SSH password</span>" not in page(r)
    assert buttons(page(r)) == ["Switch SSH off"]


def test_the_words_the_page_knows_the_refusal_by_are_the_helpers():
    from pathlib import Path
    from link705web.app import SSH_GENERATED_ONCE
    helper = (Path(__file__).resolve().parents[2] / "deploy/helpers/ssh-login.sh").read_text()
    assert helper.count(SSH_GENERATED_ONCE) == 1


def test_any_other_failure_of_generate_is_still_said(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(False, "", "ssh-login: a password nobody was shown is set for pi and "
                                       "could not be taken back: do a factory reset")
    text = page(client.post("/ssh", data={"action": "generate"}))
    assert '<p class="notice error">ssh-login: a password nobody was shown is set for pi' in text


def test_a_new_password_is_drawn_even_when_the_state_cannot_be_read_again():
    class Once(FakeCard):
        def state(self, clear_failed=False):
            if self.named("ssh_login"):
                self.calls.append(("state", clear_failed))
                raise CardError("card-state gave no answer in 15 seconds")
            return super().state(clear_failed)
    card = Once()
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")
    from link705web.app import create_app
    r = Client(create_app(card)).post("/ssh", data={"action": "generate"})
    assert r.status_code == 200
    b = box(page(r))
    assert PASSWORD in b
    # SSH is on and the password made: the box says so although the state
    # shown is the one from before.
    assert buttons(b) == ["Switch SSH off"]
    assert "on, for the login pi" in b


def test_switch_ssh_off_and_on(client, card):
    card.state_value["ssh"] = dict(ON)
    r = client.post("/ssh", data={"action": "off"})
    assert r.status_code == 200
    assert card.named("ssh_login") == [("ssh_login", "off")]
    assert '<p class="notice ok">SSH is off. The password is kept.</p>' in page(r)
    assert card.calls[-1][0] == "state"
    card.state_value["ssh"] = dict(OFF)
    r = client.post("/ssh", data={"action": "on"})
    assert r.status_code == 200
    assert card.named("ssh_login") == [("ssh_login", "off"), ("ssh_login", "on")]
    assert '<p class="notice ok">SSH is on.</p>' in page(r)
    assert "SSH password" not in page(r)


def test_on_and_off_are_left_to_the_helper_whatever_the_page_thinks(client, card):
    # A page drawn before SSH was switched elsewhere: the helper decides, and
    # says so when there is no password to switch on with.
    card.state_value["ssh"] = dict(FRESH)
    assert client.post("/ssh", data={"action": "off"}).status_code == 200
    card.results["ssh_login"] = Result(False, "", "ssh-login: no password was generated for pi yet: generate one first")
    assert "generate one first" in page(client.post("/ssh", data={"action": "on"}))
    assert card.named("ssh_login") == [("ssh_login", "off"), ("ssh_login", "on")]


@pytest.mark.parametrize("action", ["generate", "on", "off"])
def test_a_card_whose_login_is_its_owners_is_refused(client, card, action):
    r = client.post("/ssh", data={"action": action})
    assert r.status_code == 400
    assert "This card&#39;s SSH login is its owner&#39;s" in page(r)
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("data", [{}, {"action": ""}, {"action": "reset"}, {"action": "regenerate"},
                                  {"action": "generate "}, {"action": "show"}, {"action": "GENERATE"}])
def test_an_unknown_action_is_refused(client, card, data):
    # "reset" among them: the helper's word for the factory reset is not the page's to send.
    card.state_value["ssh"] = dict(ON)
    r = client.post("/ssh", data=data)
    assert r.status_code == 400
    assert "Unknown action." in page(r)
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("state, action", [(FRESH, "generate"), (ON, "off"), (OFF, "on")])
def test_a_helper_that_fails_is_a_message_and_shows_no_password(client, card, state, action):
    card.state_value["ssh"] = dict(state)
    card.results["ssh_login"] = Result(False, "", "ssh-login: SSH did not start")
    r = client.post("/ssh", data={"action": action})
    assert r.status_code == 200
    assert '<p class="notice error">ssh-login: SSH did not start</p>' in page(r)
    assert "SSH password" not in page(r)


def test_a_helper_that_takes_too_long_says_the_card_is_still_working(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = TIMED_OUT
    text = page(client.post("/ssh", data={"action": "generate"}))
    assert "still working" in text and "SSH password" not in text


def test_generate_that_says_no_password_is_an_error(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(True, "\n", "")
    text = page(client.post("/ssh", data={"action": "generate"}))
    assert "the card did not say the password, and it cannot be generated again: do a factory reset." in text
    assert "SSH password" not in text


def test_ssh_is_post_only_and_guarded(client, card):
    card.state_value["ssh"] = dict(FRESH)
    # A page address typed or reloaded: back to the Main page, nothing done.
    r = client.get("/ssh")
    assert r.status_code == 303 and r.headers["Location"] == "/"
    r = client.post("/ssh", data={"action": "generate"}, headers={"Origin": "http://elsewhere.example"})
    assert r.status_code == 403
    assert card.named("ssh_login") == []


def test_values_from_the_card_are_escaped(client, card):
    card.state_value["ssh"] = {"offered": True, "user": '<b>"x"</b>', "on": False, "generated": False}
    card.results["ssh_login"] = Result(True, "<i>pw</i>\n", "")
    text = page(client.post("/ssh", data={"action": "generate"}))
    assert '<b>"' not in text and "<i>" not in text
    assert "&lt;i&gt;pw&lt;/i&gt;" in text
    assert "ssh &lt;b&gt;&#34;x&#34;&lt;/b&gt;@tx-500mp.local" in text
