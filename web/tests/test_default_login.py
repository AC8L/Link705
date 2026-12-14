"""A card from an image up to 1.0-Beta2 whose login still has that image's
public SSH password (card-state's default_login and default_login_user).
The "SSH login" box on the SSH page says it in its note; the Main page keeps
one line of it with a link to the SSH page (test_main.py), so that it is not
hidden behind a tab."""
import re

OLDER = {"offered": True, "user": "pi", "on": True, "generated": False}
SAID = "The login pi still has the public password of the image this card was made from (raspberry). "


def page(r):
    return r.get_data(as_text=True)


def box(text):
    m = re.search(r'<div class="box first" id="ssh">.*?\n</div>', text, re.S)
    return m.group(0) if m else ""


def test_no_notice_at_the_top_of_the_ssh_page(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    card.state_value["ssh"] = dict(OLDER)
    text = page(client.get("/ssh"))
    assert '<p class="notice' not in text
    assert text.count("raspberry") == 1 and "raspberry" in box(text)


def test_the_box_says_it_before_what_generate_does(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    card.state_value["ssh"] = dict(OLDER)
    b = box(page(client.get("/ssh")))
    assert '<p class="note">%s"Generate" makes a password of this card\'s own for the login pi' % SAID in b


def test_not_said_once_the_password_is_another(client, card):
    card.state_value["ssh"] = dict(OLDER)
    for login in ({"default_login": False, "default_login_user": None}, {}):
        card.state_value.update(login)
        assert "raspberry" not in page(client.get("/ssh"))
        assert "raspberry" not in page(client.get("/"))
    # default_login must be true itself: a name alone is not believed.
    card.state_value.update(default_login=False, default_login_user="pi")
    assert "raspberry" not in page(client.get("/ssh"))
    assert "raspberry" not in page(client.get("/"))


def test_not_said_for_another_login_or_without_the_box(client, card):
    card.state_value.update(default_login=True, default_login_user="op")
    card.state_value["ssh"] = dict(OLDER)
    assert "raspberry" not in page(client.get("/ssh"))
    assert "raspberry" not in page(client.get("/"))
    # A card whose login is its owner's has no box, and no notice either.
    card.state_value.update(default_login=True, default_login_user="pi")
    card.state_value["ssh"] = {"offered": False, "user": "", "on": False, "generated": False}
    text = page(client.get("/"))
    assert "raspberry" not in text and '<p class="notice' not in text


def test_only_on_the_main_and_ssh_pages_and_the_wifi_pages_own_notice_is_kept(client, card):
    card.state_value.update(default_login=True, default_login_user="pi")
    card.state_value["ssh"] = dict(OLDER)
    for path in ("/wifi", "/sound", "/qft8"):
        assert "raspberry" not in page(client.get(path)), path
    assert '<p class="warning">This is the password the card was shipped with' in page(client.get("/wifi"))


def test_the_values_are_escaped(client, card):
    card.state_value.update(default_login=True, default_login_user='<b>"x"</b>')
    card.state_value["ssh"] = dict(OLDER, user='<b>"x"</b>')
    for path in ("/", "/ssh"):
        text = page(client.get(path))
        assert '<b>"' not in text, path
        assert "The login &lt;b&gt;&#34;x&#34;&lt;/b&gt; still has the public password" in text, path
