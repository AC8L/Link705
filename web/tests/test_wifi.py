"""The Wi-Fi page: the switch between Access Point and Wi-Fi Client, join your
own network, change the card's own network, forget a saved network.

The page shows one side at a time: on Access Point the card's own network, on
Wi-Fi Client the networks to join. /wifi?as=client is the page with the switch
moved to Wi-Fi Client on a card that is still an Access Point."""
import html
import re
from pathlib import Path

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
    r = client.get("/wifi?as=client")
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
    assert 'class="on" aria-current="page">Wi-Fi<' in text
    # the card's own network, on the Access Point side
    text = page(client.get("/wifi"))
    assert "Link-705" in text
    assert "change it" in text
    card.state_value["network"].update(ap_password="something-else", ap_default_password=False)
    assert "change it" not in page(client.get("/wifi"))


def test_password_fields_have_no_value(client):
    for path in ("/wifi", "/wifi?as=client"):
        fields = re.findall(r'<input[^>]*type="password"[^>]*>', page(client.get(path)))
        assert len(fields) == 1, path
        assert not any("value=" in f for f in fields), path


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
    r = client.post("/wifi/ap", data={"name": "x" * 40, "password": "new-ap-pass"})
    assert r.status_code == 200
    assert "the name must be 1 to 32 bytes" in page(r)
    assert card.named("power") == []
    card.calls.clear()
    r = client.post("/wifi/ap", data={"name": "", "password": "new-ap-pass"})
    assert r.status_code == 400
    assert "Type a name for the card" in html.unescape(page(r))
    assert calls_but_state(card) == []


def test_forget(client, card):
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": False}]
    text = page(client.get("/wifi?as=client"))
    assert ">Forget<" in text and "Forget and reboot" not in text
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert r.status_code == 200
    assert card.named("wifi_forget") == [("wifi_forget", OTHER_UUID)]
    assert card.named("power") == []
    # drawn again from a fresh state
    assert card.calls[-1][0] == "state"
    assert 'aria-current="page">Wi-Fi<' in page(r)


def test_forget_the_active_network_reboots(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    card.state_value["network"]["saved"] = [{"id": OTHER_UUID, "ssid": "HomeWiFi", "active": True}]
    assert "Forget and reboot" in page(client.get("/wifi"))
    r = client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert r.status_code == 200
    # its only saved network: the switch goes to Access Point with it
    assert [c for c in card.calls if c[0] not in ("state",)] == [
        ("wifi_forget", OTHER_UUID), ("wifi_mode", "ap"), ("power", "reboot")]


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
    text = page(client.get("/wifi?as=client"))
    assert "<script>" not in text
    # in the pick list's value and its label, in the note on the saved
    # network, and in the saved list
    assert text.count("&lt;script&gt;alert(1)&lt;/script&gt;") == 4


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
    card.state_value["network"].update(on="client", name="OtherNet", mode="client")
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
    text = page(client.get("/wifi?as=client"))
    assert radios(text) == ["Zeta", "Alpha"]
    assert "<datalist" not in text and "list=" not in text
    assert "or type its name" in text
    # the typed name is not required: a name may be picked instead
    field = re.search(r'<input[^>]*type="text"[^>]*name="name"[^>]*>', text).group(0)
    assert "required" not in field
    # the list sits above the typed field, in the "Wi-Fi networks nearby" box
    box = text[text.index("Wi-Fi networks nearby"):text.index("Saved Wi-Fi's")]
    assert box.index('name="pick"') < box.index('name="name"')


def test_a_hostile_name_is_escaped_in_the_pick_list(client, card):
    bad = '"><script>alert(1)</script>'
    card.state_value["network"]["nearby"] = [bad]
    text = page(client.get("/wifi?as=client"))
    assert "<script>" not in text
    assert 'value="&#34;&gt;&lt;script&gt;alert(1)&lt;/script&gt;"' in text
    assert radios(text) == [bad]


def test_no_names_found(client, card):
    card.state_value["network"]["nearby"] = []
    text = page(client.get("/wifi?as=client"))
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
    text = page(client.get("/wifi?as=client"))
    assert re.search(r'<form method="post" action="/wifi/scan">\s*<button[^>]*>Scan again</button>', text)
    assert note in text
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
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
    text = page(client.get("/wifi?as=client"))
    assert radios(text) == ["HomeWiFi", "HomeWiFi ", " Lead"]
    rows = re.findall(r'<label class="pick">.*?</label>', text, re.S)
    assert len(rows) == 3
    note = "(has a space at the start or end)"
    assert note not in rows[0]
    assert note in rows[1] and note in rows[2]
    # the name keeps its spaces when drawn
    css = client.get("/static/style.css").get_data(as_text=True)
    assert re.search(r"\.pick \.ssid \{[^}]*white-space: pre-wrap", css)


# The switch between Access Point and Wi-Fi Client

AP_BOX, JOIN_BOX, SAVED_BOX = "The card's own network", "Wi-Fi networks nearby", "Saved Wi-Fi's"


def switch(text):
    """The switch's form and button, as drawn."""
    return re.search(r'<div class="wifi-modes">.*?</div>', text, re.S).group(0)


SWITCH_TO_CLIENT = (r'<form method="get" action="/wifi"><input type="hidden" name="as" value="client">\s*'
                    r'<button class="switch" aria-label="Show Wi-Fi Client">')
SWITCH_TO_AP = (r'<form method="get" action="/wifi"><input type="hidden" name="as" value="ap">\s*'
                r'<button class="switch on" aria-label="Show Access Point">')


def save_buttons(text):
    """Every "Save and reboot" on the page, as the address its form posts to."""
    return re.findall(r'<form method="post" action="([^"]*)">(?:(?!</form>).)*?Save and reboot</button>',
                      text, re.S)


def test_access_point_shows_only_the_cards_own_network(client, card):
    for path in ("/wifi", "/wifi?as=ap"):
        text = page(client.get(path))
        assert AP_BOX in text
        assert JOIN_BOX not in text and SAVED_BOX not in text
        assert 'name="pick"' not in text and "Scan again" not in text and ">Forget<" not in text
        s = switch(text)
        assert "Access Point" in s and "Wi-Fi Client" in s
        assert s.index("Access Point") < s.index("<button") < s.index("Wi-Fi Client")
        assert '<span class="sel">Access Point</span>' in s
        assert re.search(SWITCH_TO_CLIENT, s)
        # nothing to save: the card is what the page shows
        assert "/wifi/mode" not in text and "Not saved yet" not in text
        assert "The card is an Access Point" in text
        assert save_buttons(text) == ["/wifi/ap"]


def test_the_switch_moved_to_wifi_client_shows_the_networks_to_join(client, card):
    r = client.get("/wifi?as=client")
    text = page(r)
    assert JOIN_BOX in text and SAVED_BOX in text
    assert AP_BOX not in text and "abcdefgh" not in text
    s = switch(text)
    assert '<span class="sel">Wi-Fi Client</span>' in s
    assert re.search(SWITCH_TO_AP, s)
    assert "Not saved yet:" in text and "still an Access Point" in text
    # one Save and reboot, and with a network saved the password is not required
    assert save_buttons(text) == ["/wifi/save"]
    assert 'The card has a network saved ("HomeWiFi")' in html.unescape(text)
    assert "required" not in re.search(r'<input[^>]*type="password"[^>]*>', text).group(0)
    # any other value of as is the side the card is on
    assert AP_BOX in page(client.get("/wifi?as=other"))


def test_no_saved_network_no_saved_box_and_nothing_to_join(client, card):
    card.state_value["network"]["saved"] = []
    text = page(client.get("/wifi?as=client"))
    assert JOIN_BOX in text
    assert SAVED_BOX not in text and "has a network saved" not in text
    assert "when you choose a network below" in text
    # with nothing saved a network and its password are needed
    assert save_buttons(text) == ["/wifi/save"]
    assert "required" in re.search(r'<input[^>]*type="password"[^>]*>', text).group(0)


def test_a_wifi_client_shows_its_side(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    card.state_value["network"]["saved"][0]["active"] = True
    for path in ("/wifi", "/wifi?as=client"):
        text = html.unescape(page(client.get(path)))
        assert JOIN_BOX in text and SAVED_BOX in text and AP_BOX not in text
        s = switch(text)
        assert '<span class="sel">Wi-Fi Client</span>' in s
        assert re.search(SWITCH_TO_AP, s)
        assert 'The card is a Wi-Fi Client, on "HomeWiFi".' in text
        assert "/wifi/mode" not in text and "Not saved yet" not in text


def test_the_switch_moved_to_access_point_on_a_wifi_client(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    text = html.unescape(page(client.get("/wifi?as=ap")))
    assert AP_BOX in text and JOIN_BOX not in text and SAVED_BOX not in text
    s = switch(text)
    assert '<span class="sel">Access Point</span>' in s
    assert re.search(SWITCH_TO_CLIENT, s)
    assert 'Not saved yet: the card is still a Wi-Fi Client, on "HomeWiFi".' in re.sub(r"<[^>]+>", "", text)
    assert "http://10.42.0.1 or http://tx-500mp.local" in text and "saved networks are kept" in text
    # one Save and reboot, and the password may be left empty
    assert save_buttons(text) == ["/wifi/ap"]
    assert "leave empty to keep the one it has" in text
    assert "required" not in re.search(r'<input[^>]*type="password"[^>]*>', text).group(0)


def test_the_switch_never_saves_or_reboots(client, card):
    """Whatever the card is and whichever way the switch is moved, it is a
    plain link to this page: the card is asked for its state and nothing else."""
    for mode in ("ap", "client"):
        card.state_value["network"]["mode"] = mode
        for path in ("/wifi", "/wifi?as=ap", "/wifi?as=client", "/wifi?as=ap&as=client"):
            r = client.get(path)
            assert r.status_code == 200
            s = switch(page(r))
            assert s.count("<form") == 1 and '<form method="get" action="/wifi">' in s, (mode, path)
            assert "post" not in s
    assert calls_but_state(card) == []
    # back and forth, as on the card
    for path in ("/wifi?as=ap", "/wifi?as=client") * 3:
        client.get(path)
    assert calls_but_state(card) == []


def test_a_wifi_client_that_could_not_join_says_so(client, card):
    card.state_value["network"].update(on="ap", name="Link-705", mode="client")
    text = html.unescape(page(client.get("/wifi")))
    assert "could not join a saved network" in text
    assert JOIN_BOX in text and AP_BOX not in text
    assert "/wifi/mode" not in text
    # and it can be made an Access Point from the other side
    text = html.unescape(page(client.get("/wifi?as=ap")))
    assert "still a Wi-Fi Client." in text and save_buttons(text) == ["/wifi/ap"]


def test_an_access_point_still_on_a_joined_network_says_what_the_next_boot_does(client, card):
    # A card updated from a version without the switch, before its next boot.
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="ap")
    text = html.unescape(page(client.get("/wifi")))
    assert 'The card is on "HomeWiFi" until the next boot' in text
    assert AP_BOX in text


def test_a_state_without_a_mode_is_an_access_point(client, card):
    del card.state_value["network"]["mode"]
    text = page(client.get("/wifi"))
    assert AP_BOX in text and JOIN_BOX not in text


# Save and reboot on the Wi-Fi Client side

def test_save_with_nothing_filled_in_joins_a_saved_network(client, card):
    r = client.post("/wifi/save", data={"name": "", "password": ""})
    assert r.status_code == 200
    assert calls_but_state(card) == [("wifi_mode", "client"), ("power", "reboot")]
    text = html.unescape(page(r))
    assert "Saved: the card is restarting" in text
    assert "It joins one of its saved networks" in text
    assert "http://tx-500mp.local" in text and 'comes back as "Link-705"' in text
    card.calls.clear()
    client.post("/wifi/save", data={})
    assert calls_but_state(card) == [("wifi_mode", "client"), ("power", "reboot")]


def test_save_of_a_saved_network_without_a_password_joins_it(client, card):
    for data in ({"pick": "HomeWiFi"}, {"name": "HomeWiFi", "password": ""}):
        card.calls.clear()
        r = client.post("/wifi/save", data=data)
        assert r.status_code == 200
        assert calls_but_state(card) == [("wifi_mode", "client"), ("power", "reboot")]


def test_save_of_a_saved_network_with_a_password_saves_it_anew(client, card):
    client.post("/wifi/save", data={"pick": "HomeWiFi", "password": "new password"})
    assert calls_but_state(card) == [("wifi_save", "HomeWiFi", "new password"), ("power", "reboot")]


def test_save_of_another_network_needs_its_password(client, card):
    r = client.post("/wifi/save", data={"pick": "Neighbour", "password": ""})
    assert r.status_code == 400
    text = page(r)
    assert "Type the password of the network you chose." in text
    assert JOIN_BOX in text
    assert calls_but_state(card) == []


def test_save_with_nothing_filled_in_and_nothing_saved_is_refused(client, card):
    card.state_value["network"]["saved"] = []
    r = client.post("/wifi/save", data={"name": "", "password": ""})
    assert r.status_code == 400
    text = page(r)
    assert "Choose a network from the list or type its name." in text
    assert JOIN_BOX in text
    assert calls_but_state(card) == []


def test_save_on_a_wifi_client_with_nothing_filled_in_changes_nothing(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    r = client.post("/wifi/save", data={})
    assert r.status_code == 200
    assert "Nothing to save" in page(r) and JOIN_BOX in page(r)
    assert calls_but_state(card) == []


def test_a_failed_join_of_a_saved_network_does_not_reboot(client, card):
    card.results["wifi_mode"] = Result(False, "", "wifi: could not write /etc/link705/wifi-mode\n")
    r = client.post("/wifi/save", data={})
    assert r.status_code == 200
    text = page(r)
    assert "could not write" in text and JOIN_BOX in text
    assert card.named("power") == []
    assert card.calls[-1][0] == "state"


def test_a_join_that_does_not_reboot_says_so(client, card):
    card.results["power"] = Result(False, "", "power: systemctl failed\n")
    text = page(client.post("/wifi/save", data={}))
    assert "did not reboot" in text and "power: systemctl failed" in text


# Save and reboot on the Access Point side

def test_save_on_the_access_point_side_makes_a_wifi_client_an_access_point(client, card):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": ""})
    assert r.status_code == 200
    assert calls_but_state(card) == [("wifi_mode", "ap"), ("power", "reboot")]
    text = html.unescape(page(r))
    assert "Saved: the card is restarting" in text
    assert 'comes back as an Access Point: its own network, "Link-705"' in text
    assert "http://10.42.0.1 or http://tx-500mp.local" in text


def test_a_new_name_with_the_password_left_empty_keeps_the_password(client, card):
    card.state_value["network"].update(ap_password="shack-secret-1", ap_default_password=False)
    r = client.post("/wifi/ap", data={"name": "Shack", "password": ""})
    assert r.status_code == 200
    assert calls_but_state(card) == [("ap_save", "Shack", "shack-secret-1"), ("power", "reboot")]
    text = html.unescape(page(r))
    assert 'now called "Shack", with the password it had' in text
    assert "shack-secret-1" not in text


def test_a_new_password_is_saved_with_the_name(client, card):
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": "new-ap-pass"})
    assert calls_but_state(card) == [("ap_save", "Link-705", "new-ap-pass"), ("power", "reboot")]
    assert "with the new password" in page(r)


def test_save_on_an_access_point_with_nothing_changed_changes_nothing(client, card):
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": ""})
    assert r.status_code == 200
    text = page(r)
    assert "Nothing to save" in text and AP_BOX in text
    assert calls_but_state(card) == []


def test_a_new_name_when_the_password_is_not_known_needs_one(client, card):
    card.state_value["network"].update(ap_password="", ap_default_password=False)
    r = client.post("/wifi/ap", data={"name": "Shack", "password": ""})
    assert r.status_code == 400
    assert "Type a password for the card" in html.unescape(page(r))
    assert calls_but_state(card) == []


def test_a_failed_change_to_access_point_does_not_reboot(client, card):
    card.results["wifi_mode"] = Result(False, "", "wifi: could not write /etc/link705/wifi-mode\n")
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    r = client.post("/wifi/ap", data={"name": "Link-705", "password": ""})
    assert r.status_code == 200
    text = page(r)
    assert "could not write" in text and AP_BOX in text
    assert card.named("power") == []
    assert card.calls[-1][0] == "state"


def test_there_is_no_address_that_saves_the_switch_alone(client, card):
    """The switch is saved only with a side's Save and reboot."""
    assert client.post("/wifi/mode", data={"mode": "ap"}).status_code == 404
    assert client.post("/wifi/mode", data={"mode": "client"}).status_code == 404
    assert calls_but_state(card) == []


def test_after_a_scan_a_failed_save_or_a_forget_the_page_stays_on_wifi_client(client, card):
    assert JOIN_BOX in page(client.post("/wifi/scan"))
    assert JOIN_BOX in page(client.post("/wifi/forget", data={"id": HOME_UUID}))
    card.results["wifi_save"] = Result(False, "", "wifi: no\n")
    assert JOIN_BOX in page(client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"}))
    assert JOIN_BOX in page(client.post("/wifi/save", data={"password": "correct horse"}))
    # and a failed change of the card's own network on Access Point
    card.results["ap_save"] = Result(False, "", "wifi: no\n")
    text = page(client.post("/wifi/ap", data={"name": "X", "password": "new-ap-pass"}))
    assert AP_BOX in text and JOIN_BOX not in text
    # also on a card that is a Wi-Fi Client: these forms are on the Access Point side
    card.state_value["network"]["mode"] = "client"
    text = page(client.post("/wifi/ap", data={"name": "X", "password": "new-ap-pass"}))
    assert AP_BOX in text and JOIN_BOX not in text
    text = page(client.post("/wifi/ap/show"))
    assert AP_BOX in text and "<span>abcdefgh</span>" in text
    card.results["wifi_mode"] = Result(False, "", "wifi: no\n")
    assert AP_BOX in page(client.post("/wifi/ap", data={"name": "Link-705", "password": ""}))


# The card's own network: its labels, and the password behind Show

def test_the_cards_own_network_names_its_fields(client):
    text = page(client.get("/wifi"))
    assert '<div class="kv"><span>Wi-Fi SSID</span><span>Link-705</span></div>' in text
    assert "<span>Wi-Fi Password</span>" in text
    assert re.search(r'<label class="field">Wi-Fi SSID Name\s*<input type="text" name="name" value="Link-705"', text)
    for old in ("Name now", "Password now", "New name"):
        assert old not in text


def test_the_cards_own_password_is_hidden_until_show(client, card):
    card.state_value["network"].update(ap_password="shack-secret-1", ap_default_password=False)
    text = page(client.get("/wifi"))
    assert "shack-secret-1" not in text
    assert re.search(r'<form method="post" action="/wifi/ap/show">\u2022{8}\s*<button class="link">Show</button></form>', text)
    r = client.post("/wifi/ap/show")
    assert r.status_code == 200
    text = page(r)
    assert "<span>Wi-Fi Password</span>" in text and "<span>shack-secret-1</span>" in text
    assert "/wifi/ap/show" not in text
    # nothing is run for it, and the next plain load hides it again
    assert calls_but_state(card) == []
    assert "shack-secret-1" not in page(client.get("/wifi"))
    # the new password's field never carries it
    assert not re.search(r'<input[^>]*type="password"[^>]*value=', text)


def test_show_from_another_site_is_refused(client, card):
    r = client.post("/wifi/ap/show", headers={"Origin": "http://evil.example"})
    assert r.status_code == 403
    assert "abcdefgh" not in page(r)


def test_the_show_address_loaded_by_the_browser_goes_back_to_the_page(client):
    r = client.get("/wifi/ap/show")
    assert r.status_code == 303 and r.headers["Location"] == "/wifi"


def test_the_shipped_password_is_shown_after_show(client):
    assert "abcdefgh" not in page(client.get("/wifi"))
    assert "<span>abcdefgh</span>" in page(client.post("/wifi/ap/show"))


# Forgetting the network the card is on

def _on_home(card, others=()):
    card.state_value["network"].update(on="client", name="HomeWiFi", mode="client")
    card.state_value["network"]["saved"] = [{"id": HOME_UUID, "ssid": "HomeWiFi", "active": True}] + [
        {"id": OTHER_UUID, "ssid": n, "active": False} for n in others]


def test_forget_and_reboot_says_the_card_becomes_an_access_point(client, card):
    _on_home(card)
    text = html.unescape(page(client.get("/wifi")))
    assert ('"Forget and reboot" takes the card off "HomeWiFi" and puts it in Access Point mode: it reboots '
            'and comes back as its own network, "Link-705".') in text
    # with another network saved it says that one is joined
    _on_home(card, others=["Cabin"])
    text = html.unescape(page(client.get("/wifi")))
    assert "puts it in Access Point mode" not in text
    assert '"Forget and reboot" takes the card off "HomeWiFi": it reboots and joins another saved network.' in text
    # no such note without a network the card is on
    card.state_value["network"]["saved"][0]["active"] = False
    assert '"Forget and reboot" takes' not in html.unescape(page(client.get("/wifi")))


def test_forgetting_the_last_network_sets_the_switch_to_access_point(client, card):
    _on_home(card)
    r = client.post("/wifi/forget", data={"id": HOME_UUID})
    assert calls_but_state(card) == [("wifi_forget", HOME_UUID), ("wifi_mode", "ap"), ("power", "reboot")]
    text = html.unescape(page(r))
    assert 'After the reboot it is an Access Point: its own network, "Link-705".' in text
    assert "http://10.42.0.1 or http://tx-500mp.local" in text


def test_forgetting_one_of_several_networks_leaves_the_switch(client, card):
    _on_home(card, others=["Cabin"])
    r = client.post("/wifi/forget", data={"id": HOME_UUID})
    assert calls_but_state(card) == [("wifi_forget", HOME_UUID), ("power", "reboot")]
    assert "joins another saved network" in page(r)
    card.calls.clear()
    client.post("/wifi/forget", data={"id": OTHER_UUID})
    assert card.named("wifi_mode") == [] and card.named("power") == []


def test_a_failed_forget_of_the_last_network_leaves_the_switch(client, card):
    _on_home(card)
    card.state_value["network"]["saved"][0]["active"] = False
    card.results["wifi_forget"] = Result(False, "", "wifi: could not remove\n")
    client.post("/wifi/forget", data={"id": HOME_UUID})
    assert card.named("wifi_mode") == []


def test_forgetting_the_last_network_of_an_access_point_runs_no_mode_change(client, card):
    # default card: an Access Point with HomeWiFi saved and not joined
    client.post("/wifi/forget", data={"id": HOME_UUID})
    assert calls_but_state(card) == [("wifi_forget", HOME_UUID)]


# --- the limit of saved networks, and the count under the list ---

def many_saved(card, n):
    card.state_value["network"]["saved"] = [
        {"id": "00000000-0000-4000-8000-%012d" % i, "ssid": "Net%d" % i, "active": False} for i in range(n)]


def test_the_headings_of_the_client_side(client, card):
    text = html.unescape(client.get("/wifi?as=client").get_data(as_text=True))
    assert "<h2>Wi-Fi networks nearby</h2>" in text
    assert "<legend>Wi-Fi SSID's Found Nearby</legend>" in text
    assert "<h2>Saved Wi-Fi's</h2>" in text
    for old in ("Your network", "Found nearby", "Saved networks"):
        assert old not in text, old


def test_the_saved_box_says_how_many_of_fifteen(client, card):
    text = html.unescape(client.get("/wifi?as=client").get_data(as_text=True))
    assert '<p class="note">1 of 15 saved.</p>' in text
    many_saved(card, 15)
    text = html.unescape(client.get("/wifi?as=client").get_data(as_text=True))
    assert '<p class="note">15 of 15 saved. Forget one before you save another.</p>' in text
    assert text.count("Forget</button>") == 15


def test_several_saved_networks_are_named_as_several(client, card):
    many_saved(card, 2)
    text = html.unescape(client.get("/wifi?as=client").get_data(as_text=True))
    assert ('The card has networks saved ("Net0", "Net1"). To join one of them, leave the name and the '
            'password empty.') in text


def test_a_sixteenth_network_is_refused_without_asking_the_card(client, card):
    many_saved(card, 15)
    r = client.post("/wifi/save", data={"name": "Another", "password": "correct horse"})
    assert r.status_code == 400
    assert "The card has 15 Wi-Fi networks saved, the most it keeps. Forget one first." in r.get_data(as_text=True)
    assert card.named("wifi_save") == []
    assert "correct horse" not in r.get_data(as_text=True)


def test_one_of_the_fifteen_can_be_saved_again_and_the_fifteenth_is_saved(client, card):
    many_saved(card, 15)
    client.post("/wifi/save", data={"name": "Net3", "password": "a new password"})
    assert card.named("wifi_save") == [("wifi_save", "Net3", "a new password")]
    many_saved(card, 14)
    client.post("/wifi/save", data={"name": "Another", "password": "correct horse"})
    assert card.named("wifi_save")[-1] == ("wifi_save", "Another", "correct horse")


def test_the_limit_the_page_knows_is_the_helpers():
    from link705web.app import MAX_SAVED_WIFI
    helper = (Path(__file__).resolve().parents[2] / "deploy/helpers/wifi.sh").read_text()
    assert "\nMAX_SAVED=%d\n" % MAX_SAVED_WIFI in helper
