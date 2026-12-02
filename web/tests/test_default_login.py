"""The Main page's warning while the image's public SSH password is still in
use (card-state's default_login and default_login_user)."""
import html
import re

import pytest

WARNING = ("The SSH login {user} still has the image's public password, raspberry. Anyone on the "
           "same network can log in to this card. Change it: log in with ssh {user}@{address}, run "
           "sudo remount, then passwd, then sudo reboot.")


def page(r):
    return r.get_data(as_text=True)


def warning(text):
    return re.findall(r'<p class="notice error">The SSH login.*?</p>', text, re.S)


def test_shown_with_the_user_and_the_address(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    text = page(client.get("/"))
    assert warning(text) == ['<p class="notice error">%s</p>' % WARNING.format(user="pi", address="tx-500mp.local")]
    # At the top of the content, above the modes.
    assert text.index('<p class="notice error">The SSH login') < text.index('<table class="modes">')


@pytest.mark.parametrize("mdns, hosts, address", [
    (None, ["link705.local", "192.168.1.5"], "192.168.1.5"),
    (None, ["link705.local"], "this card's address"),
])
def test_the_address_without_an_mdns_name(client, card, mdns, hosts, address):
    card.state_value.update(default_login=True, default_login_user="pi", hosts=hosts)
    card.state_value["network"]["mdns"] = mdns
    text = page(client.get("/", headers={"Host": "link705.local", "Origin": "http://link705.local"}))
    assert [html.unescape(w) for w in warning(text)] == [
        '<p class="notice error">%s</p>' % WARNING.format(user="pi", address=address)]


def test_hidden_when_false_or_missing(client, card):
    assert warning(page(client.get("/"))) == []
    card.state_value.update(default_login=False, default_login_user=None)
    assert warning(page(client.get("/"))) == []


def test_the_box_is_red_and_the_wifi_pages_own_notice_is_kept(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    assert '<p class="notice error">The SSH login pi' in page(client.get("/"))
    assert '<p class="warning">This is the password the card was shipped with' in page(client.get("/wifi"))


def test_only_on_the_main_page(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    for path in ("/wifi", "/sound", "/qft8"):
        assert "raspberry" not in page(client.get(path)), path


def test_the_values_are_escaped(client, card):
    card.state_value.update(default_login=True, default_login_user='<b>"x"</b>')
    card.state_value["network"]["mdns"] = "<i>.local"
    card.state_value["hosts"].append("<i>.local")
    text = page(client.get("/"))
    assert "<b>" not in text and "<i>" not in text
    assert "ssh &lt;b&gt;&#34;x&#34;&lt;/b&gt;@&lt;i&gt;.local" in text


def test_no_link_no_script_no_style(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    (w,) = warning(page(client.get("/")))
    assert "<a" not in w and "<script" not in w and "style=" not in w
