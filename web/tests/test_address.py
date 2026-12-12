"""The card answers at <bridge name>.local: the guard takes the name avahi
answers to from the state, and every text that tells someone where to open
the pages names that address (or 10.42.0.1 on the card's own network), never
an address the card does not answer to."""
import html

import pytest


def page(r):
    return html.unescape(r.get_data(as_text=True))


@pytest.mark.parametrize("host", ["tx-500mp.local", "TX-500MP.local", "Tx-500Mp.LOCAL:80"])
def test_the_mdns_name_passes_the_guard_in_any_case(client, host):
    r = client.get("/", headers={"Host": host, "Origin": "http://%s" % host})
    assert r.status_code == 200
    r = client.post("/mode", data={"mode": "standby"}, headers={"Host": host, "Origin": "http://%s" % host})
    assert r.status_code == 200


@pytest.mark.parametrize("host", ["link705-2.local", "other.local", "tx-500mp.local.evil.example"])
def test_another_local_name_is_refused(client, card, host):
    r = client.get("/", headers={"Host": host})
    assert r.status_code == 403
    assert "tx-500mp.local" in page(r)   # the names to use are listed


def test_the_system_name_is_refused_once_avahi_answers_another(client, card):
    r = client.get("/", headers={"Host": "link705.local", "Origin": "http://link705.local"})
    assert r.status_code == 403
    assert "link705.local" not in page(r)
    assert "tx-500mp.local" in page(r)


def test_the_system_name_is_accepted_while_avahi_gives_none(client, card):
    card.state_value["network"]["mdns"] = None
    card.state_value["hosts"] = ["link705.local", "10.42.0.1"]
    r = client.get("/", headers={"Host": "link705.local", "Origin": "http://link705.local"})
    assert r.status_code == 200


def test_no_page_text_names_link705_local(client, card):
    for path in ("/", "/wifi", "/sound", "/qft8"):
        assert "link705.local" not in page(client.get(path)), path
    r = client.get("/", headers={"Host": "link705.local"})
    assert r.status_code == 403 and "link705.local" not in page(r)
    for path, data in (("/wifi/save", {"name": "HomeWiFi", "password": "correct horse"}),
                       ("/wifi/ap", {"name": "My-Link", "password": "new-ap-pass"})):
        assert "link705.local" not in page(client.post(path, data=data)), path


def test_after_a_wifi_save_the_mdns_address_is_named(client, card):
    text = page(client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"}))
    assert 'Join your own network, "HomeWiFi", on your phone or computer and open http://tx-500mp.local.' in text
    text = page(client.get("/wifi?as=client"))
    assert "Join your own network on your phone or computer and open <b>http://tx-500mp.local</b>." in text


def test_after_a_wifi_save_without_an_mdns_name_no_local_address_is_promised(client, card):
    card.state_value["network"]["mdns"] = None
    for text in (page(client.post("/wifi/save", data={"name": "HomeWiFi", "password": "correct horse"})),
                 page(client.get("/wifi?as=client"))):
        assert ".local" not in text
        assert "the card's IP address on that network" in text


def test_after_the_own_network_is_saved_both_addresses_are_named(client, card):
    text = page(client.post("/wifi/ap", data={"name": "My-Link", "password": "new-ap-pass"}))
    assert "Join it on your phone or computer and open http://10.42.0.1 or http://tx-500mp.local." in text
    card.state_value["network"]["mdns"] = None
    text = page(client.post("/wifi/ap", data={"name": "My-Link", "password": "new-ap-pass"}))
    assert "Join it on your phone or computer and open http://10.42.0.1." in text
    assert ".local" not in text


# --- A rename from the old address ---

def renamed(card, name, mdns, hosts):
    """bridge-name answers "changed"; the state read after it holds the new
    name and address."""
    def bridge_name(new):
        card.calls.append(("bridge_name", new))
        card.state_value["bridge"].update(name=name, name_set=True)
        card.state_value["network"]["mdns"] = mdns
        card.state_value["hosts"] = hosts
        from link705web.card import Result
        return Result(True, "changed\n", "")
    card.bridge_name = bridge_name


def test_a_rename_from_the_old_name_lands_on_a_page_with_the_new_addresses(client, card):
    renamed(card, "Shack-2", "shack-2.local", ["shack-2.local", "192.168.1.5"])
    r = client.post("/bridge-name", data={"name": "Shack-2"})
    assert r.status_code == 200 and "Location" not in r.headers
    raw = page(r)
    assert "<h2>The bridge has a new name</h2>" in raw
    assert ("The bridge is now called Shack-2. The card's pages are now at "
            '<a href="http://shack-2.local">http://shack-2.local</a> or '
            '<a href="http://192.168.1.5">http://192.168.1.5</a>') in raw


def test_a_rename_without_an_mdns_name_names_the_ip_alone(client, card):
    renamed(card, "Shack-2", None, ["192.168.1.5"])
    raw = page(client.post("/bridge-name", data={"name": "Shack-2"}))
    assert ("The card's pages are now at "
            '<a href="http://192.168.1.5">http://192.168.1.5</a>') in raw
    assert ".local" not in raw.split("<h2>")[1].split("</div>")[0]


def test_a_rename_from_the_ip_address_is_the_redirect(client, card):
    renamed(card, "Shack-2", "shack-2.local", ["shack-2.local", "10.42.0.1"])
    r = client.post("/bridge-name", data={"name": "Shack-2"},
                    headers={"Host": "10.42.0.1", "Origin": "http://10.42.0.1"})
    assert r.status_code == 303 and r.headers["Location"].endswith("/")


def test_unchanged_is_the_redirect(client, card):
    card.results["bridge_name"] = __import__("link705web.card", fromlist=["Result"]).Result(True, "unchanged\n", "")
    r = client.post("/bridge-name", data={"name": "TX-500MP"})
    assert r.status_code == 303


def test_the_state_read_after_a_rename_does_not_clear_a_failed_mode(client, card):
    renamed(card, "Shack-2", "shack-2.local", ["shack-2.local", "192.168.1.5"])
    client.post("/bridge-name", data={"name": "Shack-2"})
    reads = [c for c in card.calls if c[0] == "state"]
    assert reads and all(c == ("state", False) for c in reads)


def test_a_state_read_that_fails_after_a_rename_is_the_redirect(client, card):
    from link705web.card import CardError, Result

    def bridge_name(new):
        card.calls.append(("bridge_name", new))
        card.state_value = CardError("card-state failed")
        return Result(True, "changed\n", "")
    card.bridge_name = bridge_name
    r = client.post("/bridge-name", data={"name": "Shack-2"})
    assert r.status_code == 303 and r.headers["Location"].endswith("/")


def test_a_rename_with_neither_an_mdns_name_nor_an_ipv4_address_names_the_ip_in_words(client, card):
    renamed(card, "Shack-2", None, ["fe80::1"])
    raw = page(client.post("/bridge-name", data={"name": "Shack-2"}))
    assert "<h2>The bridge has a new name</h2>" in raw
    assert ("The bridge is now called Shack-2. The card's pages are now at the card's IP address "
            "on this network.") in raw


def test_a_state_read_that_fails_after_a_rename_keeps_the_helpers_words(client, card):
    from link705web.card import CardError, Result

    def bridge_name(new):
        card.calls.append(("bridge_name", new))
        card.state_value = CardError("card-state failed")
        return Result(True, "changed\n", MDNS_FAILED)
    card.bridge_name = bridge_name
    r = client.post("/bridge-name", data={"name": "Shack-2"})
    assert r.status_code == 200 and "Location" not in r.headers
    text = page(r)
    assert '<p class="notice error">' in text
    assert "the card's address could not be changed now; it follows at the next start" in text
    assert '<table class="modes">' in text       # the Main page, with the state from before


MDNS_FAILED = ("mdns-name: avahi is not ready (state i 1); the address was not set\n"
               "bridge-name: the name is saved, but the card's address could not be changed now; "
               "it follows at the next start\n")


def renamed_with_words(card, err, mdns, hosts):
    renamed(card, "Shack-2", mdns, hosts)
    inner = card.bridge_name

    def bridge_name(new):
        r = inner(new)
        return r._replace(err=err)
    card.bridge_name = bridge_name


def test_a_rename_whose_address_could_not_change_says_so_on_the_main_page(client, card):
    # Opened by IP: no new-name page, but the words reach the page instead of a redirect.
    renamed_with_words(card, MDNS_FAILED, "tx-500mp.local", ["tx-500mp.local", "10.42.0.1"])
    r = client.post("/bridge-name", data={"name": "Shack-2"},
                    headers={"Host": "10.42.0.1", "Origin": "http://10.42.0.1"})
    assert r.status_code == 200 and "Location" not in r.headers
    text = page(r)
    assert '<p class="notice error">' in r.get_data(as_text=True)
    assert "the card's address could not be changed now; it follows at the next start" in text
    assert '<table class="modes">' in text       # the Main page


def test_a_rename_whose_address_could_not_change_says_so_on_the_new_name_page(client, card):
    renamed_with_words(card, MDNS_FAILED, None, ["192.168.1.5"])
    text = page(client.post("/bridge-name", data={"name": "Shack-2"}))
    assert "<h2>The bridge has a new name</h2>" in text
    assert "the card's address could not be changed now; it follows at the next start" in text
