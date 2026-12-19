"""The SSH page (GET /ssh, its box "SSH login", card-state's ssh) and
POST /ssh: on a card made from the image SSH is off until a password is
generated. The password is drawn once and generated once: these pages ask
nobody who they are, so there is no second Generate; a forgotten password is
replaced only after a factory reset. The page and its tab are there on a
card made from the image and on any card that has joined Tailscale."""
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
    m = re.search(r'<div class="box first" id="ssh">.*?\n</div>', text, re.S)
    return m.group(0) if m else None


SSH_TAB_ON = '<a href="/ssh" class="on" aria-current="page">SSH</a>'


def is_ssh_page(text):
    """The SSH page, with its tab marked, and nothing of the Main page."""
    return SSH_TAB_ON in text and 'action="/mode"' not in text and 'action="/power"' not in text


def tabs(text):
    nav = re.search(r'<nav class="tabs">(.*?)</nav>', text, re.S).group(1)
    return re.findall(r'<a href="([^"]*)"[^>]*>([^<]*)</a>', nav)


def buttons(text):
    return re.findall(r'<button class="btn small plain">([^<]*)</button>', box(text))


def actions(text):
    return re.findall(r'<form method="post" action="/ssh"><input type="hidden" name="action" value="([^"]*)">',
                      box(text))


def test_a_card_set_up_with_the_installer_has_no_ssh_page(client, card):
    # As the Tailscale page while its switch is off: the unknown page's own 404.
    unknown = client.get("/nothing-here")
    r = client.get("/ssh")
    assert r.status_code == 404
    assert page(r) == page(unknown)
    assert "SSH login" not in page(r)
    card.state_value.pop("ssh")  # a state from before the box
    assert client.get("/ssh").status_code == 404
    assert card.named("ssh_login") == []


def test_a_fresh_card_shows_generate_only(client, card):
    card.state_value["ssh"] = dict(FRESH)
    b = box(page(client.get("/ssh")))
    assert "<h2>SSH login</h2>" in b
    assert '<div class="kv"><span>SSH</span><span>off</span></div>' in b
    assert (buttons(b), actions(b)) == (["Generate"], ["generate"])
    assert "the login pi" in b
    assert "It is shown once and can be generated only once: after that, only a factory reset allows a new one." in b


def test_with_a_password_generated_there_is_no_generate(client, card):
    card.state_value["ssh"] = dict(ON)
    b = box(page(client.get("/ssh")))
    assert '<div class="kv"><span>SSH</span><span>on, for the login pi</span></div>' in b
    assert (buttons(b), actions(b)) == (["Switch SSH off"], ["off"])
    assert "Generate" not in b and "Regenerate" not in b
    assert "It cannot be shown or generated again: if it is forgotten, do a factory reset (Main page)" in b


def test_switched_off_with_a_password_offers_on_and_no_generate(client, card):
    card.state_value["ssh"] = dict(OFF)
    b = box(page(client.get("/ssh")))
    assert '<div class="kv"><span>SSH</span><span>off</span></div>' in b
    assert (buttons(b), actions(b)) == (["Switch SSH on"], ["on"])
    assert "Generate" not in b
    assert '"Switch SSH on" keeps the password.' in b


def test_a_card_of_an_older_image_can_generate_once_or_switch_off(client, card):
    card.state_value["ssh"] = dict(OLDER)
    b = box(page(client.get("/ssh")))
    assert (buttons(b), actions(b)) == (["Generate", "Switch SSH off"], ["generate", "off"])


def test_the_page_never_shows_a_password_by_itself(client, card):
    for state in (FRESH, ON, OFF, OLDER):
        card.state_value["ssh"] = dict(state)
        r = client.get("/ssh")
        assert r.status_code == 200 and is_ssh_page(page(r))
        assert "SSH password" not in page(r)
    assert card.named("ssh_login") == []


def test_generate_switches_ssh_on_and_shows_the_password_once(client, card):
    card.state_value["ssh"] = dict(FRESH)
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")
    r = client.post("/ssh", data={"action": "generate"})
    assert r.status_code == 200
    assert is_ssh_page(page(r))
    assert card.named("ssh_login") == [("ssh_login", "generate")]
    b = box(page(r))
    assert '<div class="kv"><span>SSH password</span><span>%s</span></div>' % PASSWORD in b
    assert "ssh pi@tx-500mp.local" in b
    assert "It is shown only this once, and it cannot be generated again: write it down now." in b
    # The state was read again after the helper.
    assert card.calls[-1] == ("state", False) and card.calls[-2] == ("ssh_login", "generate")
    # Nowhere else, and not on the next page.
    assert page(r).count(PASSWORD) == 1
    assert PASSWORD not in page(client.get("/ssh"))
    assert PASSWORD not in page(client.get("/"))
    assert r.headers["Cache-Control"] == "no-store"
    # Never in an address, a cookie or a redirect: the answer is the page itself.
    assert "Location" not in r.headers and "Set-Cookie" not in r.headers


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
    assert is_ssh_page(page(r))
    assert card.named("ssh_login") == []
    assert PASSWORD not in page(r) and "<span>SSH password</span>" not in page(r)
    # No notice at the top: the box says that it is generated once, and the way out.
    assert '<p class="notice' not in page(r)
    assert "It cannot be shown or generated again: if it is forgotten, do a factory reset (Main page)" in box(page(r))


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
    assert is_ssh_page(page(r))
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
    assert is_ssh_page(page(r))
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
    assert is_ssh_page(page(r))
    assert card.named("ssh_login") == [("ssh_login", "off")]
    assert '<p class="notice ok">SSH is off. The password is kept.</p>' in page(r)
    assert card.calls[-1] == ("state", False)
    card.state_value["ssh"] = dict(OFF)
    r = client.post("/ssh", data={"action": "on"})
    assert r.status_code == 200
    assert is_ssh_page(page(r))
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
    assert '<p class="notice error">This card&#39;s SSH login is its owner&#39;s: it is not managed on this page.</p>' in page(r)
    # The SSH page's answer, without its box (this card has none) and
    # without the tab (this card has no SSH page to go back to).
    assert box(page(r)) is None and 'href="/ssh"' not in page(r)
    assert 'action="/mode"' not in page(r)
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("data", [{}, {"action": ""}, {"action": "reset"}, {"action": "regenerate"},
                                  {"action": "generate "}, {"action": "show"}, {"action": "GENERATE"}])
def test_an_unknown_action_is_refused(client, card, data):
    # "reset" among them: the helper's word for the factory reset is not the page's to send.
    card.state_value["ssh"] = dict(ON)
    r = client.post("/ssh", data=data)
    assert r.status_code == 400
    assert '<p class="notice error">Unknown action.</p>' in page(r)
    assert is_ssh_page(page(r))
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("state, action", [(FRESH, "generate"), (ON, "off"), (OFF, "on")])
def test_a_helper_that_fails_is_a_message_and_shows_no_password(client, card, state, action):
    card.state_value["ssh"] = dict(state)
    card.results["ssh_login"] = Result(False, "", "ssh-login: SSH did not start")
    r = client.post("/ssh", data={"action": action})
    assert r.status_code == 200
    assert is_ssh_page(page(r))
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


def test_the_page_does_nothing_and_its_buttons_are_guarded(client, card):
    card.state_value["ssh"] = dict(FRESH)
    # The page typed or reloaded: drawn, nothing done.
    r = client.get("/ssh")
    assert r.status_code == 200 and is_ssh_page(page(r))
    assert card.named("ssh_login") == []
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


# --- Locked to Tailscale ---

LOCK = ("This card has joined Tailscale: SSH answers only at its Tailscale address, 100.101.102.103, "
        "and only while Tailscale is connected. Only a factory reset changes that.")


@pytest.mark.parametrize("switch", [True, False])
def test_ssh_box_names_the_locked_address(client, card, switch):
    card.state_value["ssh"] = dict(ON)
    card.state_value["tailscale"].update(switch=switch, ssh_only="100.101.102.103")
    b = box(page(client.get("/ssh")))
    assert LOCK in b


def test_the_lock_is_named_on_a_card_whose_ssh_is_its_owners(client, card):
    card.state_value["tailscale"].update(ssh_only="100.101.102.103")
    b = box(page(client.get("/ssh")))
    assert b and LOCK in b and "<h2>SSH login</h2>" in b
    assert "Generate" not in b and "/ssh" not in b            # nothing to press: the login is not managed here


def test_ssh_box_unchanged_without_the_lock(client, card):
    card.state_value["ssh"] = dict(ON)
    card.state_value["tailscale"].pop("ssh_only")
    old = box(page(client.get("/ssh")))                 # a state with no lock at all
    assert "Tailscale" not in old
    for fields in (dict(ssh_only=""), dict(switch=True, joined=True, ssh_only="")):
        card.state_value["tailscale"].update(fields)
        assert box(page(client.get("/ssh"))) == old


@pytest.mark.parametrize("bad", ["192.168.1.5", "100.128.0.1", "<b>x</b>", "all"])
def test_a_lock_that_is_not_a_tailscale_address_is_not_drawn(client, card, bad):
    card.state_value["ssh"] = dict(ON)
    card.state_value["tailscale"].update(ssh_only=bad)
    assert "Tailscale" not in box(page(client.get("/ssh")))


def test_the_password_notice_names_the_locked_address(client, card):
    card.state_value["ssh"] = dict(FRESH)
    # Switched on: with Tailscale switched off SSH is stopped (Task 22).
    card.state_value["tailscale"].update(switch=True, ssh_only="100.101.102.103")
    card.results["ssh_login"] = Result(True, PASSWORD + "\n", "")
    text = page(client.post("/ssh", data={"action": "generate"}))
    assert "ssh pi@100.101.102.103" in text


# --- Locked, with Tailscale switched off: SSH is stopped (Task 22) ---

SSH_STOPPED = ('<p class="notice wait">Tailscale is switched off: SSH is stopped. It starts again when '
               'Tailscale is switched on (Main page).</p>')
SSH_REFUSED = "Tailscale is switched off on this card: SSH is stopped. Switch Tailscale on first."
INSTALLER = {"offered": False, "user": "", "on": False, "generated": False}


@pytest.mark.parametrize("ssh", [FRESH, ON, OFF, OLDER, INSTALLER])
def test_a_joined_card_switched_off_says_ssh_is_stopped_and_offers_nothing(client, card, ssh):
    card.state_value["ssh"] = dict(ssh)
    card.state_value["tailscale"].update(switch=False, joined=True, ssh_only="100.101.102.103")
    r = client.get("/ssh")
    assert r.status_code == 200
    b = box(page(r))
    assert LOCK in b and SSH_STOPPED in b
    assert b.index(LOCK) < b.index(SSH_STOPPED)
    assert '<div class="kv">' not in b                       # no row SSH
    assert "<button" not in b and "<form" not in b and 'action="/ssh"' not in b
    assert 'class="note"' not in b and 'class="warning"' not in b
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("ssh", [FRESH, ON, OFF])
@pytest.mark.parametrize("action", ["generate", "on", "off"])
def test_a_joined_card_switched_off_refuses_every_action(client, card, ssh, action):
    card.state_value["ssh"] = dict(ssh)
    card.state_value["tailscale"].update(switch=False, joined=True, ssh_only="100.101.102.103")
    r = client.post("/ssh", data={"action": action})
    assert r.status_code == 400
    text = page(r)
    assert is_ssh_page(text)
    assert '<p class="notice error">%s</p>' % SSH_REFUSED in text
    assert card.named("ssh_login") == []


@pytest.mark.parametrize("ssh", [FRESH, ON, OFF, OLDER])
def test_switched_on_the_locked_page_is_as_before(client, card, ssh):
    card.state_value["ssh"] = dict(ssh)
    card.state_value["tailscale"].update(switch=True, joined=True, ssh_only="100.101.102.103")
    b = box(page(client.get("/ssh")))
    assert LOCK in b and "SSH is stopped" not in b
    assert '<div class="kv"><span>SSH</span>' in b and buttons(b)


def test_switched_on_the_actions_run_the_helper(client, card):
    card.state_value["ssh"] = dict(OFF)
    card.state_value["tailscale"].update(switch=True, joined=True, ssh_only="100.101.102.103")
    card.results["ssh_login"] = Result(True, "", "")
    r = client.post("/ssh", data={"action": "on"})
    assert r.status_code == 200
    assert card.named("ssh_login") == [("ssh_login", "on")]


def test_a_card_that_has_not_joined_is_as_before_with_the_switch_off(client, card):
    card.state_value["ssh"] = dict(OFF)
    card.state_value["tailscale"].update(switch=False, joined=False, ssh_only="")
    b = box(page(client.get("/ssh")))
    assert "SSH is stopped" not in b and buttons(b) == ["Switch SSH on"]
    card.results["ssh_login"] = Result(True, "", "")
    assert client.post("/ssh", data={"action": "on"}).status_code == 200
    assert card.named("ssh_login") == [("ssh_login", "on")]


def test_connect_warns_about_ssh_before_it_is_pressed(client, card):
    card.state_value["network"]["on"] = "client"
    card.state_value["tailscale"].update(switch=True, installed=True, state="needs-login")
    text = page(client.get("/tailscale"))
    assert ("Once the card has joined, SSH answers on its Tailscale address only, and only a factory "
            "reset undoes the join.") in text
    assert text.index("Once the card has joined") < text.index('action="/tailscale/connect"')


def test_the_factory_reset_page_names_tailscale(client, card):
    text = page(client.post("/factory-reset"))
    assert "Tailscale is switched off, signed out when the card has internet, and removed, and SSH is no longer tied to it." in text


# --- The tab ---

def every_page(client, card):
    """Each kind of page with the tab row: the tab pages, a message page (the
    unknown address), a confirmation and the factory reset's confirmation."""
    card.state_value["tailscale"]["switch"] = True
    out = {}
    for path in ("/", "/wifi", "/sound", "/qft8", "/tailscale", "/nothing-here"):
        out[path] = page(client.get(path))
    out["confirm"] = page(client.post("/bridge-password", data={"action": "new"}))
    out["factory reset"] = page(client.post("/factory-reset"))
    return out


@pytest.mark.parametrize("ssh, lock", [(FRESH, ""), (ON, ""), (OFF, ""), (OLDER, ""),
                                       (ON, "100.101.102.103"),
                                       ({"offered": False, "user": "", "on": False, "generated": False},
                                        "100.101.102.103")])
def test_the_tab_is_last_on_every_page_where_the_page_exists(client, card, ssh, lock):
    card.state_value["ssh"] = dict(ssh)
    card.state_value["tailscale"]["ssh_only"] = lock
    for name, text in every_page(client, card).items():
        assert tabs(text)[-1] == ("/ssh", "SSH"), name
        assert text.count('href="/ssh"') == 1, name
    assert client.get("/ssh").status_code == 200
    assert card.named("ssh_login") == []


def test_the_tab_follows_the_initialize_tab_too(make_client, card):
    card.state_value["ssh"] = dict(ON)
    card.state_value["modes"]["bridge"] = "active"          # the qFT8 tab is shown while the bridge is on
    text = page(make_client(emulator_ready=True).get("/initialize"))
    assert [label for _, label in tabs(text)] == ["Main", "Wi-Fi", "Sound", "Initialize", "qFT8", "Update", "SSH"]


@pytest.mark.parametrize("lock", ["", "192.168.1.5", "100.128.0.1", "all"])
def test_no_tab_on_any_page_of_a_card_set_up_with_the_installer_that_has_not_joined(client, card, lock):
    card.state_value["tailscale"]["ssh_only"] = lock
    for name, text in every_page(client, card).items():
        assert 'href="/ssh"' not in text and ">SSH<" not in text, name
    assert client.get("/ssh").status_code == 404


def test_the_tab_is_marked_on_its_page_only(client, card):
    card.state_value["ssh"] = dict(ON)
    assert SSH_TAB_ON in page(client.get("/ssh"))
    assert '<a href="/" class="on" aria-current="page">Main</a>' not in page(client.get("/ssh"))
    assert SSH_TAB_ON not in page(client.get("/"))
    assert '<a href="/ssh">SSH</a>' in page(client.get("/"))


@pytest.mark.parametrize("value", [None, "on", ["offered"], 1])
def test_an_ssh_part_that_is_not_a_dict_gives_no_tab_and_every_page_draws(client, card, value):
    card.state_value["ssh"] = value
    for path in ("/", "/wifi", "/sound", "/qft8", "/nothing-here"):
        r = client.get(path)
        assert r.status_code in (200, 404) and 'href="/ssh"' not in page(r), path
    assert client.get("/ssh").status_code == 404
