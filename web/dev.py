"""Serve the pages on http://127.0.0.1:8080 with the tests' FakeCard, to look
at them in a browser on this machine. Not installed on the card.

    .venv/bin/python web/dev.py           # an update of qFT8 being downloaded
    .venv/bin/python web/dev.py idle      # nothing in progress
    .venv/bin/python web/dev.py update    # the Update tab: 1.4 available (update-downloading, update-failed)
    .venv/bin/python web/dev.py radio     # the Radio tab: TCI on, a TX-500MP saved (radio-none, radio-problem, radio-varanny, radio-hamlib)

The fake state can be changed in the code below (for example qFT8 not
installed, or the bridge failed), and so can the sound devices the Sound page
shows (the LiNK500MP's sound chip). By default an update to qFT8 3.40 is being
downloaded, 42 of 101 MB, so that the progress bar on the qFT8 page can be
looked at. Buttons are recorded and printed, never run.
"""
import os
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tests"))

from conftest import CAT, GPS, FakeCard, default_sound, default_state  # noqa: E402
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
    which = sys.argv[1] if sys.argv[1:] else ""
    if which != "idle" and not which.startswith(("update", "radio")):
        state["qft8"].update(fetch="downloading", latest="3.40", fetch_bytes=42_500_000,
                             fetch_total=101_000_000)
    # The Update tab: pick its state with an argument, as above for qFT8:
    # update (1.4 available), update-downloading, update-failed, update-restarting.
    # With none of them the card is up to date.
    if which.startswith("update"):
        word = which[len("update-"):]
        state["update"].update(latest="1.4", tag="v1.4-build.7", newer=True,
                               notes="Faster pages.\nThe Update tab.")
        if word == "downloading":
            state["update"].update(fetch="downloading", fetch_bytes=42_500_000, fetch_total=101_000_000)
        elif word == "failed":
            state["update"].update(fetch="failed", fetch_reason="downloading: could not reach github.com")
        elif word == "restarting":
            state["update"].update(fetch="restarting")
    # The Radio tab: radio (TCI on, the TX-500MP saved on the hat), radio-none
    # (nothing saved), radio-problem (saved without a sound card),
    # radio-varanny (Varanny on instead, a USB radio with a long port name) and
    # radio-hamlib (Hamlib Streaming on instead).
    # LINK705_DEV_MODELS: a whole list of Hamlib's models to look at in place
    # of these five.
    models = Path(tempfile.mkdtemp()) / "hamlib-models.txt"
    models.write_text("2050\tLab599 TX-500\n2057\tQRPLabs QMX\n2060\tLab599 TX-500MP\n"
                      "3073\tIcom IC-7300\n3085\tIcom IC-705\n")
    models = Path(os.environ.get("LINK705_DEV_MODELS") or models)
    if which.startswith("radio"):
        word = which[len("radio-"):]
        mode = word if word in ("varanny", "hamlib") else "tci"
        state["modes"][mode] = "active"
        saved = {"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1",
                 "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}
        if word == "varanny":
            saved.update(rig_model=3073, rig_name="Icom IC-7300", serial_port=CAT, baud_rate=19200,
                         audio_device="Device")
        if word == "problem":
            saved["audio_device"] = ""
        if word != "none":
            state["radio_tab"].update(saved=saved, problem="no sound card is set" if word == "problem" else "")
        state["radio_tab"].update(
            ports=[{"value": p, "label": p.replace("/dev/serial/by-id", "/run/link705-tci/ports")} for p in (CAT, GPS)]
            + [{"value": "/dev/ttySC%d" % n, "label": "/run/link705-tci/ports/Digirig_Zero-Radio_%s" % "AB"[n]}
               for n in (0, 1)],
            sounds=[{"value": "Device", "label": "USB Audio Device (plughw:Device,0)"},
                    {"value": "DigirigZero", "label": "DigirigZero (plughw:DigirigZero,0)"}])
        if word in ("", "varanny", "hamlib"):
            served = {"name": saved["rig_name"], "cat_device": saved["serial_port"], "chosen": True,
                      "cat_baud": saved["baud_rate"], "place": "usb" if word == "varanny" else "radio B"}
            if word == "varanny":
                state["varanny"].update(call="AC8L", radio=served)
            elif word == "hamlib":
                state["hamlib"].update(version="5.0", radio=served)
            else:
                state["tci"] = served
            # The status line: the radio answers; Varanny has no client.
            state["rig_status"] = {"text": "", "word": "" if word == "varanny" else "connected",
                                   "name": saved["rig_name"], "service": mode}
    # The version the strip at the bottom shows: the repository's own.
    app = create_app(LoggingCard(state_value=state, sound_value=default_sound()),
                     version_file=str(HERE.parent / "VERSION"), models_file=str(models))
    app.run(host="127.0.0.1", port=int(os.environ.get("LINK705_DEV_PORT", "8080")))


if __name__ == "__main__":
    main()
