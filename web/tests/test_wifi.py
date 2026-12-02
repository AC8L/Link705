"""The Wi-Fi page: join your own network, change the card's own network, forget
a saved network."""
import html
import re

from link705web.card import Result

from conftest import HOME_UUID

OTHER_UUID = "0a1b2c3d-1111-4222-8333-444455556666"


def page(r):
    return r.get_data(as_text=True)


def radios(text):
    """The values of the pick list's radio buttons, in order, each inside its
    label."""
    return [html.unescape(v) for v in re.findall(
        r'<label class="pick"><input type="radio" name="pick" value="([^"]*)">', text)]


def calls_but_state(card):
    return [c for c in card.calls if c[0] != "state"]


def test_page(client, card):
    card.state_value["network"]["nearby"] = ["HomeWiFi", "Neighbour"]
    card.state_value["network"]["saved"].append({"id": OTHER_UUID, "ssid": "", "active": False})
    r = client.get("/wifi")
    assert r.status_code == 200
    text = page(r)
    # nearby names are offered as a list to pick from, and a name can be typed
    assert radios(text) == ["HomeWiFi", "Neighbour"]
    assert re.search(r'<input[^>]*type="text"[^>]*name="name"', text)
    # saved networks by name, each with Forget, posting the UUID
    assert "HomeWiFi" in text and "(no name)" in text
    assert text.count(">Forget<") == 2
    assert 'name="id" value="%s"' % HOME_UUID in text
    assert 'name="id" value="%s"' % OTHER_UUID in text
    # the card's own network
    assert "Link-705" in text and "abcdefgh" in text
    assert "change it" in text
    card.state_value["network"].update(ap_password="something-else", ap_default_password=False)
    assert "change it" not in page(client.get("/wifi"))
    assert 'class="on" aria-current="page">Wi-Fi<' in text


def test_password_fields_have_no_value(client):
    text = page(client.get("/wifi"))
    fields = re.findall(r'<input[^>]*type="password"[^>]*>', text)
    assert len(fields) == 2
    assert not any("value=" in f for f in fields)


def test_save_then_reboot(client, card):
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})
    assert r.status_code == 200
    assert [c for c in card.calls if c[0] != "state"] == [
        ("wifi_save", "HomeWiFi", "correct horse"), ("power", "reboot")]
    text = page(r)
    assert "Link-705" in text
    assert "http://tx-500mp.local" in text
    assert "join" in text.lower()
    assert "comes back as" in text


def test_failed_save_does_not_reboot(client, card):
    card.results["wifi_save"] = Result(False, "", "wifi: the password must be 8 to 63 characters\n")
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "short"})
    assert r.status_code == 200
    assert "the password must be 8 to 63 characters" in page(r)
    assert card.named("power") == []


def test_timed_out_save_does_not_reboot(client, card):
    from link705web.card import TIMED_OUT
    card.results["wifi_save"] = TIMED_OUT
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})
    assert "still working" in page(r)
    assert card.named("power") == []


def test_password_never_shown(client, card):
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})
    assert "correct horse" not in page(r)
    card.results["wifi_save"] = Result(False, "", "wifi: no\n")
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})
    assert "correct horse" not in page(r)
    assert "correct horse" not in page(client.get("/wifi"))
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": "correct horse"})
    assert "correct horse" not in page(r)
    card.results["ap_save"] = Result(False, "", "wifi: no\n")
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": "correct horse"})
    assert "wifi: no" in page(r) and "correct horse" not in page(r)
    card.results["wifi_save"] = Result(True, "", "")
    card.results["power"] = Result(False, "", "power: no\n")
    r = client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})
    assert "did not reboot" in page(r) and "correct horse" not in page(r)


def test_ap_save_then_reboot(client, card):
    r = client.post("/wifi/ap", data={"name": "My-Link", "password": "new-ap-pass"})
    assert r.status_code == 200
    assert [c for c in card.calls if c[0] != "state"] == [
        ("ap_save", "My-Link", "new-ap-pass"), ("power", "reboot")]
    assert "My-Link" in page(r)
    card.calls.clear()
    card.results["ap_save"] = Result(False, "", "wifi: the name must be 1 to 32 bytes\n")
    r = client.post("/wifi/ap", data={"name": "", "password": "new-ap-pass"})
    assert r.status_code == 200
    assert "the name must be 1 to 32 bytes" in page(r)
    assert card.named("power") == []


def test_forget(client, card):
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": False}]
    text = page(client.get("/wifi"))
    assert ">Forget<" in text and "Forget and reboot" not in text
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert r.status_code == 200
    assert card.named("wifi_forget") == [("wifi_forget", OTHER_UUID)]
    assert card.named("power") == []
    # drawn again from a fresh state
    assert card.calls[-1][0] == "state"
    assert 'aria-current="page">Wi-Fi<' in page(r)


def test_forget_the_active_network_reboots(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi")
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": True}]
    assert "Forget and reboot" in page(client.get("/wifi"))
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert r.status_code == 200
    assert [c for c in card.calls if c[0] not in ("state",)] == [
        ("wifi_forget", OTHER_UUID), ("power", "reboot")]


def test_failed_forget_does_not_reboot(client, card):
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": True}]
    card.results["wifi_forget"] = Result(False, "", "wifi: no saved network with that id\n")
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert "no saved network with that id" in page(r)
    assert card.named("power") == []


def test_wifi_changes_are_guarded(client, card):
    for path in ("/wifi/save", "/wifi/ap", "/wifi/forget", "/wifi/scan"):
        assert client.post(path, data={"name": "x", "password": "y" * 8, "id": OTHER_UUID},
                           headers={"Origin": "http://evil.example"}).status_code == 403
        assert client.get(path).status_code == 303  # back to its page, no change
    assert [c for c in card.calls if c[0] != "state"] == []


def test_text_from_the_card_is_escaped(client, card):
    bad = "<script>alert(1)</script>"
    card.state_value["network"]["nearby"] = [bad]
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": bad, "active": False}]
    text = page(client.get("/wifi"))
    assert "<script>" not in text
    # in the pick list's value and its label, and in the saved list
    assert text.count("&lt;script&gt;alert(1)&lt;/script&gt;") == 3


def test_failed_reboot_shows_fresh_state(client, card):
    card.results["power"] = Result(False, "", "power: systemctl failed\n")

    def forget(uuid):
        card.calls.append(("wifi_forget", uuid))
        card.state_value["network"]["saved"] = []
        return Result(True, "", "")
    card.wifi_forget = forget
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "OldNet", "active": True}]
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    text = page(r)
    assert "did not reboot" in text
    assert "power: systemctl failed" in text
    assert "OldNet" not in text
    assert card.calls[-1][0] == "state"


def test_what_happens_next_on_the_cards_own_network(client, card):
    text = html.unescape(page(client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})))
    assert 'Your phone or computer will lose "Link-705"' in text
    assert "http://tx-500mp.local" in text and 'comes back as "Link-705"' in text


def test_what_happens_next_on_a_home_network(client, card):
    card.state_value["network"].update(on="client", name="OtherNet")
    text = html.unescape(page(client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})))
    assert 'the card leaves "OtherNet"' in text
    assert "will lose" not in text
    assert "http://tx-500mp.local" in text and 'comes back as "Link-705"' in text
    text = html.unescape(page(client.get("/wifi")))
    assert 'the card leaves "OtherNet"' in text


def _active_forget_fails(card, err, after):
    """The card is on OTHER_UUID; its forget fails with err, and after() then
    changes what a fresh state reads."""
    card.state_value["network"].update(on="client", name="HomeWiFi")
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": True}]

    def forget(uuid):
        card.calls.append(("wifi_forget", uuid))
        after()
        return Result(False, "", err)
    card.wifi_forget = forget


def test_failed_forget_of_the_active_network_reboots_when_the_state_cannot_be_read(client, card):
    from link705web.card import CardError

    def unreadable():
        card.state_value = CardError("card-state failed")
    _active_forget_fails(card, "wifi: the network's file was removed; could not confirm that "
                         "NetworkManager dropped it\n", unreadable)
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert card.named("power") == [("power", "reboot")]
    text = html.unescape(page(r))
    assert "could not confirm" in text
    assert "restarting" in text


def test_failed_forget_of_the_active_network_reboots_when_the_card_left_it(client, card):
    def left():
        card.state_value["network"]["saved"] = []
        card.state_value["network"].update(on="none", name="")
    _active_forget_fails(card, "wifi: this network is gone for now, but the file that brings it "
                         "back at the next boot was not found in /etc/netplan\n", left)
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert card.named("power") == [("power", "reboot")]
    text = html.unescape(page(r))
    assert "gone for now" in text and "restarting" in text


def test_failed_forget_of_the_active_network_stays_when_the_card_is_still_on_it(client, card):
    _active_forget_fails(card, "wifi: cannot find the file that brings this network back at boot; "
                         "it was not forgotten\n", lambda: None)
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert card.named("power") == []
    assert "it was not forgotten" in html.unescape(page(r))
    assert card.calls[-1][0] == "state"


def test_safety_reboot_that_fails_is_said(client, card):
    def left():
        card.state_value["network"]["saved"] = []
    _active_forget_fails(card, "wifi: could not confirm\n", left)
    card.results["power"] = Result(False, "", "power: systemctl failed\n")
    text = html.unescape(page(client.post("/wifi/forget", data={"id": OTHER_UUID})))
    assert card.named("power") == [("power", "reboot")]
    assert "did not reboot" in text and "power: systemctl failed" in text


def test_forget_that_asks_for_a_reboot_reboots(client, card):
    # The page's state said the network was not the one the card is on; the
    # helper found that it is, and says so with "reboot".
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": False}]
    card.results["wifi_forget"] = Result(True, "reboot\n", "")
    client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert card.named("power") == [("power", "reboot")]


def test_the_pick_list(client, card):
    card.state_value["network"]["nearby"] = ["Zeta", "Alpha"]
    text = page(client.get("/wifi"))
    assert radios(text) == ["Zeta", "Alpha"]
    assert "<datalist" not in text and "list=" not in text
    assert "or type its name" in text
    # the typed name is not required: a name may be picked instead
    field = re.search(r'<input[^>]*type="text"[^>]*name="name"[^>]*>', text).group(0)
    assert "required" not in field
    # the list sits above the typed field, in the "Your network" box
    box = text[text.index("Your network"):text.index("The card's own network")]
    assert box.index('name="pick"') < box.index('name="name"')


def test_a_hostile_name_is_escaped_in_the_pick_list(client, card):
    bad = '"><script>alert(1)</script>'
    card.state_value["network"]["nearby"] = [bad]
    text = page(client.get("/wifi"))
    assert "<script>" not in text
    assert 'value="&#34;&gt;&lt;script&gt;alert(1)&lt;/script&gt;"' in text
    assert radios(text) == [bad]


def test_no_names_found(client, card):
    card.state_value["network"]["nearby"] = []
    text = page(client.get("/wifi"))
    assert "No networks found yet." in text
    assert 'name="pick"' not in text


def test_a_typed_name_wins_over_a_picked_one(client, card):
    client.post("/wifi/save", data={"pick": "Zeta", "name": "Typed", "password": "correct horse"})
    assert calls_but_state(card)[0] == ("wifi_save", "Typed", "correct horse")


def test_a_picked_name_alone_is_used(client, card):
    client.post("/wifi/save", data={"pick": "Zeta", "name": "", "password": "correct horse"})
    assert calls_but_state(card)[0] == ("wifi_save", "Zeta", "correct horse")
    card.calls.clear()
    client.post("/wifi/save", data={"pick": "Zeta", "password": "correct horse"})
    assert calls_but_state(card)[0] == ("wifi_save", "Zeta", "correct horse")


def test_no_name_at_all_is_refused(client, card):
    r = client.post("/wifi/save", data={"name": "", "password": "correct horse"})
    assert r.status_code == 400
    text = page(r)
    assert "Choose a network from the list or type its name." in text
    assert "correct horse" not in text
    assert calls_but_state(card) == []


def test_scan_again(client, card):
    def scan():
        card.calls.append(("wifi_scan",))
        card.state_value["network"]["nearby"] = ["FoundNow"]
        return Result(True, "", "")
    card.wifi_scan = scan
    card.state_value["network"]["nearby"] = ["Before"]
    r = client.post("/wifi/scan")
    assert r.status_code == 200
    assert calls_but_state(card) == [("wifi_scan",)]
    assert card.calls[-1][0] == "state"
    assert radios(page(r)) == ["FoundNow"]
    assert 'aria-current="page">Wi-Fi<' in page(r)


def test_failed_scan(client, card):
    card.results["wifi_scan"] = Result(
        False, "", "wifi: could not look for networks now; the list is from the last time the card looked\n")
    r = client.post("/wifi/scan")
    assert r.status_code == 200
    assert "could not look for networks now" in page(r)


def test_scan_again_form_and_the_note_on_its_own_network(client, card):
    note = "While the card is its own network it may not be able to look for others"
    text = page(client.get("/wifi"))
    assert re.search(r'<form method="post" action="/wifi/scan">\s*<button[^>]*>Scan again</button>', text)
    assert note in text
    card.state_value["network"].update(on="client", name="HomeWiFi")
    text = page(client.get("/wifi"))
    assert "Scan again" in text and note not in text


def test_a_typed_name_of_only_spaces_counts_as_not_given(client, card):
    client.post("/wifi/save", data={"pick": "Zeta", "name": "   ", "password": "correct horse"})
    assert calls_but_state(card)[0] == ("wifi_save", "Zeta", "correct horse")
    card.calls.clear()
    r = client.post("/wifi/save", data={"name": " \t ", "password": "correct horse"})
    assert r.status_code == 400
    assert "Choose a network from the list or type its name." in page(r)
    assert calls_but_state(card) == []


def test_a_typed_name_is_passed_on_exactly_as_typed(client, card):
    client.post("/wifi/save", data={"pick": "Zeta", "name": " My Net ", "password": "correct horse"})
    assert calls_but_state(card)[0] == ("wifi_save", " My Net ", "correct horse")


def test_a_name_with_a_space_at_either_end_is_marked(client, card):
    card.state_value["network"]["nearby"] = ["HomeWiFi", "HomeWiFi ", " Lead"]
    text = page(client.get("/wifi"))
    assert radios(text) == ["HomeWiFi", "HomeWiFi ", " Lead"]
    rows = re.findall(r'<label class="pick">.*?</label>', text, re.S)
    assert len(rows) == 3
    note = "(has a space at the start or end)"
    assert note not in rows[0]
    assert note in rows[1] and note in rows[2]
    # the name keeps its spaces when drawn
    css = client.get("/static/style.css").get_data(as_text=True)
    assert re.search(r"\.pick \.ssid \{[^}]*white-space: pre-wrap", css)
