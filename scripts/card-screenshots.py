#!/usr/bin/env python3
"""card-screenshots.py [--card URL] [--out DIR] [--cover TEXT]... [--only NAME]...

The README's six pictures, taken from a card's pages: Main-Provisioned.png,
Wi-Fi.png, Sound.png, Tailscale.png, qFT8-Installed.png and SSH.png in
docs/screenshots. Run on the Mac, with the card reachable from it: on the
same network, or, for a card that is connected to Tailscale (its pages then
answer through Tailscale only), with --card http://<its Tailscale address>
from a Mac in the same Tailscale network. It only views the pages (GETs): it
presses nothing, so bring the card to the state to be shown first (the
released version installed, qFT8 installed, the bridge on, a USB sound
device plugged in for the Sound page, Tailscale switched on and joined for
the Tailscale page, SSH on). A page the card does not have in its state (no
Tailscale tab while the switch is off) is said and not taken; exit 1.

The pictures are a phone's width (410 CSS pixels at 2x, so 820 wide) and the
page's full height. What is private is covered with a purple bar, in the text
of the page before it is drawn: the name of the network the card is on, every
network name on the Wi-Fi page (found nearby and saved), every IPv4 address
on any of the pages but the card's own 10.42.0.1 (the Tailscale address
among them), the card's full name in Tailscale and its Tailscale network's
name wherever a page says them, and each --cover TEXT given. Look at every
picture before committing it.

Needs Google Chrome and macOS's sips. Headless Chrome makes no window
narrower than 500 pixels, so the page is laid out in a frame of the wanted
width, centred, and the picture is cut to the frame.
"""
import argparse
import html
import pathlib
import re
import struct
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PAGES = [("Main-Provisioned", "/"), ("Wi-Fi", "/wifi"), ("Sound", "/sound"), ("Tailscale", "/tailscale"),
         ("qFT8-Installed", "/qft8"), ("SSH", "/ssh")]
WIDTH, SCALE = 410, 2
OWN_ADDRESS = "10.42.0.1"
COVER_STYLE = ".rdct{background:#8e2f8e;color:transparent;user-select:none}"


def fetch(url):
    return urllib.request.urlopen(url, timeout=20).read().decode("utf-8")


def fetch_or_none(url):
    """The page, or None when the card has no such page in its state (404)."""
    try:
        return fetch(url)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def tailscale_texts(page):
    """The card's full name in Tailscale and its network's name, wherever a
    page says them: the Main page's Address row ("<name> or <address>"), the
    Tailscale page's Name row, the Main page's "in the Tailscale network
    <network>", and any other word that ends in .ts.net."""
    found = set()
    text = re.sub(r"<(script|style)\b.*?</\1>", " ", page, flags=re.S)
    m = re.search(r"<span>Address</span><span>([^<\s]+) or ", text)
    if m and not m.group(1).endswith(".local"):
        found.add(m.group(1))
    m = re.search(r"<span>Name</span><span>([^<\s]+\.[^<\s]+)</span>", text)
    if m and not m.group(1).endswith(".local"):
        found.add(m.group(1))
    found.update(re.findall(r"in the Tailscale network ([^<\s]+)", text))
    found.update(re.findall(r"[A-Za-z0-9.-]+\.ts\.net\b", re.sub(r"<[^>]+>", " ", text)))
    return {html.unescape(t) for t in found}


def private_texts(card):
    """What to cover, read from the card's own pages."""
    found = set()
    main, wifi = fetch(card + "/"), fetch(card + "/wifi?as=client")
    pages = [main, wifi] + [p for p in (fetch_or_none(card + path) for _, path in PAGES[2:]) if p is not None]
    m = re.search(r'<p class="sub">on (?:&#34;|")(.*?)(?:&#34;|") ·', main)
    if m and "its own network" not in m.group(0):
        found.add(html.unescape(m.group(1)))
    for page in pages:
        for address in re.findall(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", re.sub(r"<[^>]+>", " ", page)):
            # A version (Tailscale's 1.106.5, qFT8's) has three numbers, not four.
            if address != OWN_ADDRESS:
                found.add(address)
        # Tailscale: the address itself is an IPv4 address, covered above.
        found |= tailscale_texts(page)
    found.update(html.unescape(s) for s in re.findall(r'<span class="ssid">(.*?)</span>', wifi))
    saved = re.search(r"<h2>Saved Wi-Fi(?:&#39;|')s</h2>(.*?)</div>\s*(?:<footer|$)", wifi, re.S)
    if saved:
        found.update(html.unescape(s) for s in re.findall(r'<div class="kv"><span>(.*?)</span>', saved.group(1)))
    return {t for t in found if t.strip()}


def covered(page, card, private):
    """The page with every private text covered, in the text only: never
    inside a tag, where a value="..." would break."""
    parts = re.split(r"(<[^>]+>)", page)
    for i in range(0, len(parts), 2):
        for text in sorted(private, key=len, reverse=True):
            for form in {text, html.escape(text, quote=True), html.escape(text, quote=False),
                         text.replace('"', "&#34;").replace("'", "&#39;")}:
                parts[i] = parts[i].replace(form, '<span class="rdct">%s</span>' % ("x" * len(text)))
    return "".join(parts).replace("<head>", '<head><base href="%s/"><style>%s</style>' % (card, COVER_STYLE), 1)


def chrome(*args):
    return subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars",
                           "--allow-file-access-from-files", "--virtual-time-budget=5000", *args],
                          capture_output=True, text=True, timeout=120)


def shoot(page, out, work):
    inner, wrap, full = work / "page.html", work / "wrap.html", work / "full.png"
    inner.write_text(page)

    def wrapper(height, measure):
        script = ("<script>onload=function(){document.title='H'+document.querySelector('iframe')"
                  ".contentDocument.documentElement.scrollHeight}</script>") if measure else ""
        wrap.write_text('<!doctype html><html><head><title>x</title><style>html,body{margin:0;background:#fff}'
                        'iframe{display:block;border:0;margin:0 auto;width:%dpx;height:%dpx}</style></head>'
                        '<body><iframe src="page.html"></iframe>%s</body></html>' % (WIDTH, height, script))

    # A short frame for the measurement: a page shorter than its frame would
    # report the frame's height.
    wrapper(50, True)
    m = re.search(r"<title>H(\d+)</title>", chrome("--window-size=600,800", "--dump-dom", wrap.as_uri()).stdout)
    if not m:
        sys.exit("could not measure the page for %s" % out.name)
    height = int(m.group(1))
    wrapper(height, False)
    r = chrome("--force-device-scale-factor=%d" % SCALE, "--window-size=600,%d" % height,
               "--screenshot=%s" % full, wrap.as_uri())
    if not full.exists():
        sys.exit("Chrome made no picture for %s: %s" % (out.name, r.stderr[-300:]))
    # sips cuts around the middle: the frame is centred in the window for that.
    subprocess.run(["sips", "-c", str(height * SCALE), str(WIDTH * SCALE), str(full), "--out", str(out)],
                   check=True, capture_output=True)
    full.unlink()
    with open(out, "rb") as f:
        f.read(16)
        return struct.unpack(">II", f.read(8))


def main():
    here = pathlib.Path(__file__).resolve().parents[1]
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[1])
    ap.add_argument("--card", default="http://link705.local", help="the card's address (default %(default)s)")
    ap.add_argument("--out", default=str(here / "docs" / "screenshots"), help="where the pictures go")
    ap.add_argument("--cover", action="append", default=[], metavar="TEXT", help="more text to cover")
    ap.add_argument("--only", action="append", default=[], metavar="NAME",
                    help="only this picture (%s)" % ", ".join(n for n, _ in PAGES))
    args = ap.parse_args()
    card = args.card.rstrip("/")
    out = pathlib.Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    private = private_texts(card) | set(args.cover)
    print("covering %d text%s" % (len(private), "" if len(private) == 1 else "s"))
    foot = re.search(r'<footer class="foot">(.*?)</footer>', fetch(card + "/"))
    print("the card's foot: %s" % (html.unescape(foot.group(1)) if foot else "none"))
    missing = 0
    with tempfile.TemporaryDirectory() as work:
        for name, path in PAGES:
            if args.only and name not in args.only:
                continue
            target = out / (name + ".png")
            page = fetch_or_none(card + path)
            if page is None:
                print("%s: the card has no page %s in its state; not taken" % (name, path), file=sys.stderr)
                missing += 1
                continue
            w, h = shoot(covered(page, card, private), target, pathlib.Path(work))
            print("%s %dx%d" % (target, w, h))
    sys.exit(1 if missing else 0)


if __name__ == "__main__":
    main()
