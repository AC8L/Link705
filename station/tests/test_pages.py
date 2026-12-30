"""The pages of a running station, over HTTP."""
import http.client
import re

import pytest
from test_runner import served, shack, until  # noqa: F401 (shack: a fixture)
from test_serve import site  # noqa: F401 (a fixture)

from link705web import editions
from link705web.app import create_app

EDITION = {"deb": "linux", "mac": "mac"}


@pytest.fixture(params=["deb", "mac"])
def pages(request, site):  # noqa: F811
    if request.param == "mac":
        site.shack.mac()
    site.kind = request.param
    return site


def head(page):
    return re.search(r"(TCI|Varanny) (is On|is Off|has failed)", page).group()


def test_switch_tci_on_and_off_through_the_page(pages):
    pages.serve()
    assert head(pages.get("/")[1]) == "TCI is Off"
    status, page, _ = pages.switch("tci")
    assert status == 200 and head(page) == "TCI is On"
    served(pages.shack)
    assert (pages.paths.settings / "mode").read_text() == "tci\n"
    status, page, _ = pages.switch("standby")
    assert status == 200 and head(page) == "TCI is Off"
    assert [line for line in pages.shack.log() if line.startswith("tci-run")] == [
        "tci-run", "tci-run ended", "tci-run rx"]
    assert (pages.paths.settings / "mode").read_text() == "standby\n"


def test_switched_on_without_a_radio_the_pages_say_so(pages):
    """The service is on, no port was asked, and the Radio tab is named."""
    pages.serve()
    for mode, name in (("tci", "TCI"), ("varanny", "Varanny")):
        page = pages.switch(mode)[1]
        assert f"{name} is On." in page
        if mode == "tci":                               # Varanny asks for a callsign first
            assert "TCI is On. No radio set: see the Radio tab." in page
        served(pages.shack, f"{mode}-run")
        page = pages.get(f"/{mode}")[1]
        assert "no radio set" in page and 'href="/radio"' in page
    assert "detect" not in pages.shack.log()


def test_the_pages_have_the_packages_version_and_models(pages):
    pages.serve()
    pages.switch("tci")
    page = pages.get("/radio")[1]
    assert "0.0-test" in page and "QRPLabs QMX" in page


def test_foreign_host_and_origin_are_refused(pages):
    pages.serve()
    for host in ("evil.example", f"evil.example:{pages.port}", ""):
        assert pages.get("/", host=host)[0] in (400, 403), host
    for origin in ("http://evil.example", "http://localhost:3000", "null"):
        assert pages.post("/mode", "mode=tci", origin=origin)[0] == 403, origin
    assert pages.ask("POST", "/mode", "mode=tci")[0] == 403     # none at all
    assert pages.post("/mode", "mode=tci", origin=f"http://evil.example:{pages.port}",
                      host=f"evil.example:{pages.port}")[0] == 403
    assert [line for line in pages.shack.log() if line != "refresh"] == []


def test_every_route_of_the_card_that_is_not_in_the_edition_is_404(pages):
    edition = editions.EDITIONS[EDITION[pages.kind]]
    rules = {rule.rule for rule in create_app(card=object()).url_map.iter_rules()}
    absent = sorted(rule for rule in rules
                    if rule not in editions.EVERYWHERE and not edition.has(rule))
    assert len(absent) > 20 and ("/sound" in absent) == (pages.kind == "mac")
    pages.serve()
    for rule in absent:
        path = re.sub("<[^>]*>", "x", rule)
        assert pages.get(path)[0] == 404, path
        assert pages.post(path)[0] == 404, path


def test_a_browser_that_goes_away_stops_nothing(pages):
    pages.shack.does("tci-precheck", 'while [ ! -e "$top/go" ]; do sleep 0.02; done\n')
    station = pages.serve()
    connection = http.client.HTTPConnection("127.0.0.1", pages.port, timeout=60)
    here = f"localhost:{pages.port}"
    connection.request("POST", "/mode", "mode=tci", {
        "Host": here, "Origin": f"http://{here}",
        "Content-Type": "application/x-www-form-urlencoded"})
    until(lambda: "tci-precheck" in pages.shack.log())
    connection.close()
    (pages.top / "go").write_text("")
    served(pages.shack)
    assert station.poll() is None and head(pages.get("/")[1]) == "TCI is On"


def test_the_cards_own_card_class_is_never_made(pages):
    card = pages.home / "lib" / "web" / "link705web" / "card.py"
    with open(card, "a") as f:
        f.write(f"\n\nclass Card:\n    def __init__(self, *args, **more):\n"
                f"        open({str(pages.top / 'made')!r}, 'w').close()\n"
                f"        raise SystemError('the card itself')\n")
    pages.serve()
    pages.switch("tci")
    for path in ("/", "/radio", "/tci", "/station"):
        assert pages.get(path)[0] == 200, path
    pages.switch("standby")
    assert not (pages.top / "made").exists()
