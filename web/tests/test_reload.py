"""A button's address loaded again by the browser (a reload, a restored tab, a
bookmark) is a GET. It leads back to the page the button belongs to; it never
ends at Flask's bare "Method Not Allowed"."""
import pytest

CANNOT = "That cannot be done on this address."

ADDRESSES = [
    ("/mode", "/"), ("/bridge-password", "/"), ("/power", "/"),
    ("/wifi/save", "/wifi"), ("/wifi/scan", "/wifi"), ("/wifi/ap", "/wifi"),
    ("/wifi/forget", "/wifi"),
    ("/sound/save", "/sound"), ("/sound/tx-level", "/sound"),
    ("/qft8/fetch", "/qft8"), ("/qft8/check", "/qft8"), ("/qft8/back", "/qft8"),
    ("/initialize/find", "/initialize"), ("/initialize/save", "/initialize"),
]


def only_state_reads(card):
    assert [c[0] for c in card.calls] == ["state"]


@pytest.mark.parametrize("emulator_ready", [False, True])
@pytest.mark.parametrize("method", ["GET", "HEAD"])
@pytest.mark.parametrize("path,page", ADDRESSES)
def test_a_button_address_leads_back_to_its_page(make_client, card, path, page, method, emulator_ready):
    r = make_client(emulator_ready=emulator_ready).open(method, path)
    assert r.status_code == 303
    assert r.headers["Location"] == page
    only_state_reads(card)


def test_nothing_is_carried_over(client, card):
    r = client.get("/wifi/save?name=HomeWiFi&password=correct+horse")
    assert r.status_code == 303 and r.headers["Location"] == "/wifi"


def test_following_the_redirect_ends_at_the_page(client, card):
    r = client.get("/sound/save")
    r = client.get(r.headers["Location"])
    assert r.status_code == 200
    assert b"Sound" in r.data


@pytest.mark.parametrize("method,path", [("PUT", "/"), ("POST", "/wifi"), ("DELETE", "/mode")])
def test_other_methods_get_the_cards_own_message(client, card, method, path):
    r = client.open(method, path)
    assert r.status_code == 405
    text = r.get_data(as_text=True)
    assert CANNOT in text
    assert '<nav class="tabs">' in text
    assert "Method Not Allowed" not in text
    only_state_reads(card)


def test_a_foreign_host_is_refused_not_redirected(client, card):
    for path in ("/mode", "/wifi/save", "/sound/save"):
        r = client.get(path, headers={"Host": "evil.example"})
        assert r.status_code == 403
        assert "Location" not in r.headers
    r = client.open("PUT", "/", headers={"Host": "evil.example"})
    assert r.status_code == 403
