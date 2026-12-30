"""The editions of the pages: the card's, and those of the install packages
(linux: the deb and the AppImage; mac: the Mac package), where the same pages
run on a computer without the parts that manage a card.

One row of EDITIONS says what an edition has. The program and the templates
ask the row and never the system's name. The packages' texts are all in
PACKAGE_TEXTS.
"""
from typing import NamedTuple

from flask import Flask


class Edition(NamedTuple):
    # Tabs that may be shown; the card's state still decides when.
    tabs: frozenset
    # Parts of the Main page.
    rows: frozenset
    # What the Main page's switches may ask for.
    modes: tuple
    # The addresses there are, as rules ("/radio/save"); None: every one.
    # Static files and /shown/<token> are in every edition.
    routes: frozenset | None
    # The texts that differ, by key; every edition has every key. They are
    # drawn as they stand: no "<", ">" or "&" in them.
    texts: dict
    # The port the pages are usually on, for the names in a refusal. With one,
    # a change must come from the host and the port it was sent to; None:
    # ports are not compared (the card).
    port: int | None

    def has(self, rule):
        """Whether the edition has this address."""
        return self.routes is None or rule in self.routes


CARD_TEXTS = {
    "state_unread": "The card's state could not be read. Look again in a minute.",
    "other_site": "This change did not come from the card's own pages.",
    "names": "These pages answer only under the card's own names. Open them under one of these:",
    "too_large": "This request is too large for the card.",
    "main_note": ("Only one holds the radio: switching the bridge, TCI, Varanny or Hamlib Streaming on "
                  "switches the others off. All off = standby. The choice is kept across reboots."),
    "sound_default": ("The card's default of 100 % may be too much for a radio other than the TX-500MP: lower it "
                      "with the radio on a dummy load; where qFT8 can set the device's level itself, qFT8's own "
                      "transmit level below is the one to lower."),
    "sound_defaults": ("A USB device whose levels were never saved is set to the card's defaults each time it is "
                       "found: transmit (playback) 100 %, receive (capture) 100 %, Auto Gain Control off. Save "
                       "makes the levels shown the ones kept from then on."),
    "sound_none": "No USB sound device is plugged in, and no Digirig Zero hat is fitted.",
    "radio_off": ("The Radio tab is for the TCI Server, Varanny and Hamlib Streaming: switch one of them on on "
                  "the Main page."),
}

PACKAGE_TEXTS = {
    "state_unread": "Link705's state could not be read. Look again in a minute.",
    "other_site": "This change did not come from Link705's own pages.",
    "names": "Open these pages under one of these names:",
    "too_large": "This request is too large.",
    "main_note": ("Only one holds the radio: switching TCI or Varanny on switches the other off. "
                  "All off = standby. The choice is kept."),
    "sound_default": ("Link705's default of 100 % may be too much for a radio other than the TX-500MP: lower it "
                      "with the radio on a dummy load."),
    "sound_defaults": ("A USB device whose levels were never saved is set to Link705's defaults each time it is "
                       "found: transmit (playback) 100 %, receive (capture) 100 %, Auto Gain Control off. Save "
                       "makes the levels shown the ones kept from then on."),
    "sound_none": "No radio is saved, or its sound device is not plugged in.",
    "radio_off": "The Radio tab is for the TCI Server and Varanny: switch one of them on on the Main page.",
}

PACKAGE_PORT = 8705

MAC = Edition(
    tabs=frozenset({"main", "radio", "tci", "varanny"}),
    rows=frozenset({"tci", "varanny"}),
    modes=("tci", "varanny", "standby"),
    routes=frozenset({"/", "/mode", "/radio", "/radio/status", "/radio/save", "/radio/detect", "/tci", "/varanny",
                      "/varanny/call"}),
    texts=PACKAGE_TEXTS,
    port=PACKAGE_PORT)

EDITIONS = {
    "card": Edition(
        tabs=frozenset({"main", "wifi", "sound", "radio", "tci", "varanny", "hamlib", "initialize", "tailscale",
                        "gps", "qft8", "update", "ssh"}),
        rows=frozenset({"bridge", "tci", "varanny", "emulator", "hamlib", "tailscale", "gps", "timeserver",
                        "updates", "qft8_box", "power"}),
        modes=("bridge", "emulator", "tci", "varanny", "hamlib", "standby"),
        routes=None,
        texts=CARD_TEXTS,
        port=None),
    "linux": MAC._replace(tabs=MAC.tabs | {"sound"}, routes=MAC.routes | {"/sound", "/sound/save"}),
    "mac": MAC,
}

EVERYWHERE = ("/static/<path:filename>", "/shown/<token>")


def edition_named(name):
    """The row of that name; ValueError for a name that is not in the table."""
    if name not in EDITIONS:
        raise ValueError("no such edition of the pages: %r" % (name,))
    return EDITIONS[name]


class EditionFlask(Flask):
    """A Flask program that leaves out the addresses its edition does not
    have, so that they are 404 like any unknown one, whatever the method.
    Once all_added() is called, what others add to the program is added."""

    def __init__(self, import_name, edition):
        self._leaving_out_for = edition  # Flask adds the static files' address itself
        super().__init__(import_name)

    def add_url_rule(self, rule, *args, **options):
        edition = self._leaving_out_for
        if edition is None or rule in EVERYWHERE or edition.has(rule):
            super().add_url_rule(rule, *args, **options)

    def all_added(self):
        self._leaving_out_for = None
