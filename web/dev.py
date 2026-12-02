"""Serve the pages on http://127.0.0.1:8080 with the tests' FakeCard, to look
at them in a browser on this machine. Not installed on the card.

    .venv/bin/python web/dev.py           # an update of qFT8 being downloaded
    .venv/bin/python web/dev.py idle      # nothing in progress

The fake state can be changed in the code below (for example qFT8 not
installed, or the bridge failed), and so can the sound devices the Sound page
shows (the LiNK500MP's sound chip). By default an update to qFT8 3.40 is being
downloaded, 42 of 101 MB, so that the progress bar on the qFT8 page can be
looked at. Buttons are recorded and printed, never run.
"""
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tests"))

from conftest import FakeCard, default_sound, default_state  # noqa: E402
from link705web.app import create_app  # noqa: E402


class LoggingCard(FakeCard):
    def _call(self, name, *args):
        shown = args
        if name in ("bridge_password", "wifi_save", "ap_save") and len(args) == 2:
            shown = (args[0], "<password>")
        print("helper:", name, *shown, file=sys.stderr)
        return super()._call(name, *args)


def main():
    state = default_state()
    state["hosts"] = ["127.0.0.1", "localhost"]
    if sys.argv[1:] != ["idle"]:
        state["qft8"].update(fetch="downloading", latest="3.40", fetch_bytes=42_500_000,
                             fetch_total=101_000_000)
    # The version the strip at the bottom shows: the repository's own.
    app = create_app(LoggingCard(state_value=state, sound_value=default_sound()),
                     version_file=str(HERE.parent / "VERSION"))
    app.run(host="127.0.0.1", port=8080)


if __name__ == "__main__":
    main()
