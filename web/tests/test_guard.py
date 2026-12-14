"""The request guard: the pages answer only under the card's own names, and a
change (a POST) is taken only from the card's own pages."""
from link705web.card import CardError

from conftest import FakeCard, Client


def test_post_from_another_site_is_refused(client, card):
    r = client.post("/mode", data={"mode": "bridge"}, headers={"Origin": "http://evil.example"})
    assert r.status_code == 403
    assert card.named("set_mode") == []


def test_post_without_origin_or_referer_is_refused(client, card):
    r = client.post("/mode", data={"mode": "bridge"}, headers={"Origin": None})
    assert r.status_code == 403
    assert card.named("set_mode") == []


def test_post_with_a_foreign_referer_is_refused(client, card):
    r = client.post("/mode", data={"mode": "bridge"},
                    headers={"Origin": None, "Referer": "http://evil.example/link705.local"})
    assert r.status_code == 403
    assert card.named("set_mode") == []


def test_origin_null_is_refused(client, card):
    r = client.post("/mode", data={"mode": "bridge"}, headers={"Origin": "null"})
    assert r.status_code == 403
    assert card.named("set_mode") == []


def test_post_with_own_referer_is_accepted(client, card):
    r = client.post("/mode", data={"mode": "bridge"},
                    headers={"Origin": None, "Referer": "http://tx-500mp.local/"})
    assert r.status_code == 200
    assert card.named("set_mode") == [("set_mode", "bridge")]


def test_foreign_host_is_refused(client, card):
    h = {"Host": "evil.example", "Origin": "http://evil.example"}
    r = client.get("/", headers=h)
    assert r.status_code == 403
    # nothing from the state reaches a page under a foreign name
    assert b"TX-500MP" not in r.data and b"SD card is read-only" not in r.data
    r = client.post("/mode", data={"mode": "bridge"}, headers=h)
    assert r.status_code == 403
    assert card.named("set_mode") == []


def test_the_refusal_names_the_card(client, card):
    card.state_value["hosts"].append("<b>odd</b>")
    h = {"Host": "evil.example", "Origin": "http://evil.example"}
    for r in (client.get("/", headers=h), client.post("/mode", data={"mode": "bridge"}, headers=h)):
        assert r.status_code == 403
        text = r.get_data(as_text=True)
        for name in ("tx-500mp.local", "10.42.0.1", "&lt;b&gt;odd&lt;/b&gt;"):
            assert "<li>%s</li>" % name in text, name
        assert "<b>odd</b>" not in text
    assert card.named("set_mode") == []


def test_hosts_from_state_are_accepted(client, card):
    h = {"Host": "10.42.0.1", "Origin": "http://10.42.0.1"}
    assert client.get("/", headers=h).status_code == 200
    assert client.post("/mode", data={"mode": "bridge"}, headers=h).status_code == 200
    assert card.named("set_mode") == [("set_mode", "bridge")]


def test_host_is_compared_without_port_or_case(client, card):
    h = {"Host": "TX-500MP.local:80", "Origin": "http://TX-500MP.LOCAL:80"}
    assert client.get("/", headers=h).status_code == 200
    assert client.post("/mode", data={"mode": "bridge"}, headers=h).status_code == 200
    card.state_value["hosts"].append("fe80::1")
    h = {"Host": "[fe80::1]:80", "Origin": "http://[fe80::1]"}
    assert client.post("/mode", data={"mode": "standby"}, headers=h).status_code == 200
    assert card.named("set_mode") == [("set_mode", "bridge"), ("set_mode", "standby")]


def test_changes_are_post_only(client, card):
    # A GET leads back to the page (see test_reload.py) and changes nothing.
    assert client.get("/mode").status_code == 303
    assert client.get("/power?action=reboot").status_code == 303
    assert card.named("set_mode") == [] and card.named("power") == []


def test_unreadable_state_lets_no_post_through():
    card = FakeCard(state_value=CardError("card-state did not print JSON"))
    from link705web.app import create_app
    client = Client(create_app(card))
    r = client.post("/mode", data={"mode": "bridge"})
    assert r.status_code == 503
    assert card.named("set_mode") == []


def test_security_headers(client):
    for r in (client.get("/"), client.get("/static/style.css"),
              client.get("/", headers={"Host": "evil.example"}),
              client.post("/mode", data={"mode": "bridge"}, headers={"Origin": None}),
              client.get("/mode")):
        assert r.headers["Cache-Control"] == "no-store"
        assert r.headers["X-Content-Type-Options"] == "nosniff"
        assert r.headers["X-Frame-Options"] == "DENY"
        assert r.headers["Referrer-Policy"] == "same-origin"
        assert r.headers["Content-Security-Policy"] == "default-src 'self'"


def test_pages_answer_under_the_tailscale_names(client, card):
    card.state_value["hosts"] += ["link705.example.ts.net", "link705"]
    card.state_value["tailscale"].update(switch=True)
    for host in ("link705.example.ts.net", "LINK705.example.ts.net:80", "link705"):
        h = {"Host": host, "Origin": "http://" + host.split(":")[0]}
        assert client.get("/", headers=h).status_code == 200, host
        assert client.get("/tailscale", headers=h).status_code == 200, host
        assert client.post("/tailscale/check", headers=h).status_code == 200, host
    assert client.get("/", headers={"Host": "other.example.ts.net"}).status_code == 403


def test_every_tailscale_post_goes_through_the_guard(client, card):
    card.state_value["tailscale"].update(switch=True, installed=True, state="needs-login")
    for path in ("/tailscale/switch", "/tailscale/check", "/tailscale/install", "/tailscale/connect"):
        for h in ({"Origin": "http://evil.example"}, {"Origin": None}, {"Origin": "null"},
                  {"Host": "evil.example", "Origin": "http://evil.example"}):
            r = client.post(path, data={"to": "off", "confirm": "yes"}, headers=h)
            assert r.status_code == 403, (path, h)
    assert card.named("tailscale") == []
