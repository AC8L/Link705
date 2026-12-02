"""The card's mark: on every page, as the tab icon and as the home-screen icon."""
import re
import struct

import pytest

from conftest import CAT

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

LINKS = [
    '<link rel="icon" type="image/svg+xml" href="/static/logo.svg">',
    '<link rel="icon" type="image/png" sizes="32x32" href="/static/icon-32.png">',
    '<link rel="apple-touch-icon" href="/static/apple-touch-icon.png">',
]
BRAND = '<h1 class="brand"><img src="/static/logo.svg" alt="" width="34" height="34">Link-705</h1>'


def pages(client):
    """One response of each kind of page: Main, Wi-Fi, qFT8, a confirm page,
    a message page (the 404 of /initialize, as the emulator is not ready)."""
    return {
        "main": client.get("/"),
        "wifi": client.get("/wifi"),
        "qft8": client.get("/qft8"),
        "confirm": client.post("/bridge-password", data={"action": "new"}),
        "message": client.get("/initialize"),
    }


def test_every_kind_of_page_carries_the_mark(client):
    for kind, r in pages(client).items():
        text = r.get_data(as_text=True)
        assert r.status_code in (200, 404), kind
        for link in LINKS:
            assert link in text, (kind, link)
        assert BRAND in text, kind
        # after the stylesheet, in this order
        at = [text.index(x) for x in ['href="/static/style.css"'] + LINKS]
        assert at == sorted(at), kind


def test_the_confirm_page_is_really_a_confirm_page(client):
    text = pages(client)["confirm"].get_data(as_text=True)
    assert 'name="confirm"' in text


def test_the_svg_is_served(client):
    r = client.get("/static/logo.svg")
    assert r.status_code == 200
    assert r.mimetype == "image/svg+xml"


@pytest.mark.parametrize("name,size", [("icon-32.png", 32), ("apple-touch-icon.png", 180)])
def test_the_pngs_are_served_with_their_size(client, name, size):
    r = client.get("/static/" + name)
    assert r.status_code == 200
    assert r.mimetype == "image/png"
    data = r.data
    assert data.startswith(PNG_SIGNATURE)
    assert struct.unpack(">II", data[16:24]) == (size, size)


def test_the_svg_is_self_contained(client):
    text = client.get("/static/logo.svg").get_data(as_text=True)
    assert len(text.encode()) < 4096
    assert "<script" not in text.lower()
    assert "<foreignobject" not in text.lower()
    assert not re.search(r'(href|src)\s*=\s*["\']?\s*(https?:)?//', text, re.I)
    assert not re.search(r'(href|src)\s*=\s*["\']?\s*http', text, re.I)


def test_a_foreign_host_gets_a_static_file_and_nothing_of_the_card(client):
    # The static files are the same for everyone and carry no state, so the
    # guard lets them through before it reads the card's state; the pages
    # themselves are still refused (see test_guard).
    h = {"Host": "evil.example", "Origin": "http://evil.example"}
    r = client.get("/static/logo.svg", headers=h)
    assert r.status_code == 200
    assert b"TX-500MP" not in r.data and b"link705.local" not in r.data
    assert client.get("/", headers=h).status_code == 403
