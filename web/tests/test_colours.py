"""The pages take their colours from the icon: a sky header, water blue for the controls."""
import re
from pathlib import Path

from test_logo import BRAND, pages

WEB = Path(__file__).resolve().parent.parent / "link705web"
CSS = (WEB / "static" / "style.css").read_text()


def test_every_kind_of_page_has_the_sky_header(client):
    for kind, r in pages(client).items():
        text = r.get_data(as_text=True)
        assert '<header class="head">' + BRAND in text, kind
        assert '<meta name="theme-color" content="#8fd3ff">' in text, kind
        assert text.index('<header class="head">') < text.index("</header>"), kind


def test_the_header_holds_the_line_under_the_title_and_the_tabs_follow_it(client):
    text = client.get("/").get_data(as_text=True)
    header = text[text.index('<header class="head">'):text.index("</header>")]
    assert '<p class="sub">' in header
    assert '<nav class="tabs">' not in header
    assert text.index("</header>") < text.index('<nav class="tabs">')


def test_a_page_without_a_line_under_the_title_still_has_the_header(client):
    # a foreign host is refused with a message page drawn without state
    r = client.get("/", headers={"Host": "evil.example"})
    assert r.status_code == 403
    text = r.get_data(as_text=True)
    assert '<header class="head">' + BRAND + "</header>" in text
    assert '<p class="sub">' not in text
    assert '<nav class="tabs">' not in text


def test_the_style_sheet_has_the_icons_colours():
    assert "#2a6fb5" in CSS
    assert "linear-gradient(#8fd3ff, #e6f5ff)" in CSS
    for old in ("#1a56a8", "#1c1c1c", "#ededed", "#f4f4f4", "#c9c9c9",
                "#e9e9e9", "#bdbdbd", "#666", "#d5d5d5", "#a9a9a9", "#e4e4e4",
                "#dcdcdc", "#555"):
        assert old not in CSS, old
    for kept in ("#33dd33", "#e02020", "#a01010"):
        assert kept in CSS, kept
    assert "#d9432b" not in CSS.lower()


def test_no_template_holds_an_inline_style_or_a_script():
    """The one script there is is a file of the pages' own, loaded by the
    Radio tab (the filter of its model list and its status line): nothing is
    written into a page, which the pages' rule for a browser does not allow."""
    import re
    for path in (WEB / "templates").glob("*.html"):
        text = path.read_text().lower()
        assert "style=" not in text, path.name
        scripts = re.findall(r"<script.*?</script>", text, re.S)
        assert text.count("<script") == len(scripts), path.name
        assert scripts == (["""<script src="{{ url_for('static', filename='radio.js') }}" defer></script>"""]
                           if path.name == "radio.html" else []), path.name
        assert not re.search(r"\son[a-z]+=", text), path.name


def test_the_strip_takes_the_pages_colours():
    rule = re.search(r'footer\.foot\s*\{([^}]*)\}', CSS)
    assert rule, "no rule for the strip"
    body = rule.group(1)
    colours = re.findall(r'#[0-9a-fA-F]{3,6}\b', body)
    assert sorted(colours) == sorted(["#eef5fb", "#bdd3e6", "#51647a"]), colours
    rest = CSS.replace(rule.group(0), "")
    for c in colours:
        assert c in rest, c
    for want in ("background: #eef5fb", "border-top: 1px solid #bdd3e6", "color: #51647a", "font-size: 12.5px",
                 "padding: 8px 12px", "margin: 18px -14px -24px", "white-space: nowrap"):
        assert want in body, want
    page = re.search(r'\.page\s*\{([^}]*)\}', CSS).group(1)
    assert "padding: 16px 14px 24px" in page   # the strip's margins reach its edges


def test_the_modes_state_colours():
    off = re.search(r'\.modes td\.status\.off\s*\{([^}]*)\}', CSS).group(1)
    assert "#8a9bb0" in off and "lightgrey" not in CSS
    for cls, colour in (("on", "#167a16"), ("off", "#14263a"), ("failed", "#b81414")):
        rule = re.search(r'\.state\.%s\s*\{([^}]*)\}' % cls, CSS)
        assert rule and colour in rule.group(1), cls
    state = re.search(r'(?<![\w.-])\.state\s*\{([^}]*)\}', CSS).group(1)
    assert "font-weight: 700" in state
    more = re.search(r'\.state \.more\s*\{([^}]*)\}', CSS).group(1)
    assert "font-weight: 400" in more


def _luminance(hex_colour):
    c = [int(hex_colour[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    c = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]


def test_the_state_words_are_readable_on_the_rows_ground():
    ground = _luminance("#e6f0f8")
    for colour in ("#167a16", "#14263a", "#b81414"):
        assert (ground + 0.05) / (_luminance(colour) + 0.05) >= 4.5, colour


def test_the_wifi_pages_switch_does_not_style_the_main_pages_table_of_modes():
    """The Wi-Fi page's row of two names had the class of the Main page's
    table (.modes) and drew that table as a centred flex row. Every rule for
    .modes itself must be a table's."""
    plain = re.sub(r'/\*.*?\*/', '', CSS, flags=re.S)
    rules = [(sel, body) for sel, body in re.findall(r'([^{}]+)\{([^}]*)\}', plain)
             if re.search(r'(?<![\w-])\.modes(?![\w-])', sel)]
    assert rules
    for selector, body in rules:
        assert "flex" not in body, selector
    assert re.search(r'\.wifi-modes\s*\{[^}]*display:\s*flex', CSS)
    wifi = (Path(__file__).resolve().parents[1] / "link705web/templates/wifi.html").read_text()
    main = (Path(__file__).resolve().parents[1] / "link705web/templates/main.html").read_text()
    assert 'class="wifi-modes"' in wifi and 'class="modes"' not in wifi
    assert '<table class="modes">' in main


def _rules_with(selector):
    plain = re.sub(r'/\*.*?\*/', '', CSS, flags=re.S)
    return [body for sel, body in re.findall(r'([^{}]+)\{([^}]*)\}', plain)
            if selector in [s.strip() for s in sel.split(",")]]


def test_the_text_lines_of_a_mode_row_may_break_anywhere():
    """A full Tailscale name in the row's hint is one word: unbroken it
    pushed the switch off a 320 px page."""
    for selector in (".hint", ".state"):
        assert any(re.search(r'overflow-wrap:\s*anywhere', b) for b in _rules_with(selector)), selector


def test_a_notice_right_after_a_box_has_the_boxes_gap_above_it():
    box = re.search(r'margin-top:\s*(\d+px)', re.search(r'(?<![\w.-])\.box\s*\{([^}]*)\}', CSS).group(1)).group(1)
    assert any(re.search(r'margin-top:\s*%s' % box, b) for b in _rules_with(".box + .notice"))
