"""The strip at the bottom of every page: the card's version (from the
installed copy of the repository's VERSION file), the owner's callsign and
the year."""
import re
from pathlib import Path

import pytest

from link705web.card import CardError

from conftest import Client, FakeCard

REPO = Path(__file__).resolve().parents[2]
FOOTER = re.compile(r'<footer class="foot">(.*?)</footer>', re.S)


def app_with(card, version_file):
    from link705web.app import create_app
    return Client(create_app(card, version_file=str(version_file)))


def pages(client):
    """Every page that answers a GET, a confirmation page, a message page and a 404."""
    out = {path: client.get(path) for path in ("/", "/wifi", "/sound", "/qft8")}
    out["confirm"] = client.post("/power", data={"action": "reboot"})
    out["message"] = client.post("/power", data={"action": "reboot", "confirm": "yes"})
    out["404"] = client.get("/no-such-page")
    return out


def footer_of(r):
    text = r.get_data(as_text=True)
    found = FOOTER.findall(text)
    assert len(found) == 1, found
    return text, re.sub(r"<[^>]+>", "", found[0])  # the words; the version is a link to /update


def test_every_page_ends_with_the_strip(card, tmp_path):
    f = tmp_path / "version"
    f.write_text("1.0-Beta1\n")
    for name, r in pages(app_with(card, f)).items():
        assert r.status_code in (200, 404), name
        text, said = footer_of(r)
        assert said == "ver 1.0-Beta1 AC8L ©2026", (name, said)
        main = text[text.index('<main class="page">'):text.index("</main>")]
        assert '<footer class="foot">' in main, name
        before = text[:text.index('<footer class="foot">')]
        assert "</header>" in before, name
        assert text.index("</footer>") < text.index("</main>"), name
        assert "style=" not in re.search(r'<footer class="foot">.*?</footer>', text, re.S).group(0)
    assert pages(app_with(card, f))["404"].status_code == 404


@pytest.mark.parametrize("content", [None, "", "\n", "x" * 25 + "\n", "<b>x</b>\n", "1.0 Beta\n", "1.0-Beta1\r\n",
                                     "\xe9t\xe9\n"])
def test_no_version_unless_it_is_one(card, tmp_path, content):
    f = tmp_path / "version"
    if content is not None:
        f.write_bytes(content.encode("latin-1"))
    for name, r in pages(app_with(card, f)).items():
        assert footer_of(r)[1] == "AC8L ©2026", (name, content)
        assert "<b>x" not in r.get_data(as_text=True)


def test_the_first_line_is_the_version(card, tmp_path):
    f = tmp_path / "version"
    f.write_text("x" * 24 + "\nsecond line\n")
    assert footer_of(app_with(card, f).get("/"))[1] == "ver " + "x" * 24 + " AC8L ©2026"
    f.write_text("2.0+rc_1")
    assert footer_of(app_with(card, f).get("/"))[1] == "ver 2.0+rc_1 AC8L ©2026"


def test_the_version_is_read_for_every_page(card, tmp_path):
    # An install by hand (make card-install) changes the file under the
    # running program: the next page shows the new version.
    f = tmp_path / "version"
    f.write_text("1.0-Beta1\n")
    client = app_with(card, f)
    assert footer_of(client.get("/"))[1] == "ver 1.0-Beta1 AC8L ©2026"
    f.write_text("9.9\n")
    assert footer_of(client.get("/"))[1] == "ver 9.9 AC8L ©2026"
    f.unlink()
    assert footer_of(client.get("/"))[1] == "AC8L ©2026"


def test_a_directory_in_place_of_the_file_is_no_version(card, tmp_path):
    assert footer_of(app_with(card, tmp_path).get("/"))[1] == "AC8L ©2026"


def test_the_repositorys_version_passes_the_programs_check(card):
    from link705web.app import CARD_VERSION_RE
    first = (REPO / "VERSION").read_bytes().split(b"\n")[0].decode("ascii")
    assert CARD_VERSION_RE.fullmatch(first), first
    assert footer_of(app_with(card, REPO / "VERSION").get("/"))[1] == f"ver {first} AC8L ©2026"


def test_the_callsign_and_year_are_constants_of_the_program():
    from link705web import app
    assert (app.CALLSIGN, app.COPYRIGHT_YEAR) == ("AC8L", "2026")
    base = (REPO / "web/link705web/templates/base.html").read_text()
    assert "AC8L" not in base and "2026" not in base


def test_the_qft8_version_check_is_still_the_qft8_one():
    from link705web.app import VERSION_RE, newer
    assert newer("1.0-Beta1", "3.39") is False
    assert newer("3..4", "3.39") is False
    assert newer("3.40", "3.39") is True
    assert not VERSION_RE.fullmatch("1.0-Beta1")


def strip_only(r, status):
    assert r.status_code == status, r.status_code
    text, said = footer_of(r)
    assert said == "ver 1.0-Beta1 AC8L ©2026"
    assert "Traceback" not in text and "boom-detail" not in text
    return text


def test_every_error_answer_carries_the_strip(card, tmp_path):
    from werkzeug.exceptions import BadRequest
    from link705web.app import create_app
    f = tmp_path / "version"
    f.write_text("1.0-Beta1\n")
    app = create_app(card, version_file=str(f))

    @app.get("/boom")
    def boom():
        raise RuntimeError("boom-detail")

    @app.get("/bad")
    def bad():
        raise BadRequest("boom-detail")
    client = Client(app)
    strip_only(client.get("/boom"), 500)
    strip_only(client.get("/bad"), 400)
    strip_only(client.get("/", headers={"Host": "evil.example"}), 403)
    strip_only(client.open("DELETE", "/mode"), 405)
    # A form field above Flask's MAX_FORM_MEMORY_SIZE (500 000 bytes).
    strip_only(client.post("/bridge-name", data={"name": "x" * 600_000}, content_type="multipart/form-data"), 413)
    strip_only(app_with(card, f).post("/factory-reset"), 200)
    card.results["factory_reset"] = __import__("link705web.card", fromlist=["Result"]).Result(True, "", "")
    strip_only(app_with(card, f).post("/factory-reset", data={"confirm": "yes", "word": "RESET"}), 200)
    broken = FakeCard(state_value=CardError("no answer"))
    strip_only(Client(create_app(broken, version_file=str(f))).get("/"), 503)


def test_the_500_page_reads_no_state(tmp_path):
    from link705web.app import create_app
    f = tmp_path / "version"
    f.write_text("1.0-Beta1\n")
    card = FakeCard()
    app = create_app(card, version_file=str(f))

    @app.get("/boom")
    def boom():
        card.calls.clear()
        raise RuntimeError("boom-detail")
    text = strip_only(Client(app).get("/boom"), 500)
    assert card.named("state") == []
    assert '<p class="sub">' not in text


@pytest.mark.skipif(not hasattr(__import__("os"), "mkfifo"), reason="no mkfifo here")
def test_a_fifo_at_the_version_path_does_not_hold_the_start(card, tmp_path):
    import os
    import threading
    from link705web.app import create_app
    fifo = tmp_path / "version"
    os.mkfifo(fifo)
    made = []
    t = threading.Thread(target=lambda: made.append(create_app(card, version_file=str(fifo))), daemon=True)
    t.start()
    t.join(5)
    if t.is_alive():
        os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)   # let a blocked open go, so the test ends
        pytest.fail("the program hung on a FIFO at the version path")
    assert footer_of(Client(made[0]).get("/"))[1] == "AC8L ©2026"


def test_the_version_file_is_not_kept_in_the_config(card, tmp_path):
    from link705web.app import create_app
    assert "VERSION_FILE" not in create_app(card, version_file=str(tmp_path / "v")).config
