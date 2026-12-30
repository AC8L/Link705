"""The TCI server program: settings from the environment, then serve until stopped.

Run by link705-tci.service as `python3 -m link705tci`, with its settings in
the environment (/etc/link705/tci.env):

  CAT_DRIVER        lab599 (the TX-500MP, built-in driver) or hamlib (rigctld)
  CAT_DEVICE        lab599: the radio's CAT serial port
  CAT_BAUD          lab599: its baud rate (9600)
  RIGCTLD_PORT      hamlib: rigctld's port on 127.0.0.1 (default 4532); the
                    unit starts rigctld with the radio's model, port and baud
  CAT_PTT           how the radio is keyed: RIG (default, a CAT command), RTS,
                    DTR or NONE (hamlib: PTT is then never sent); a Lab599
                    radio is keyed by CAT whatever this says
  TCI_AUDIO_DEVICE  the radio's sound device for arecord and aplay
                    (e.g. plughw:CARD=Device,DEV=0)
  TCI_AUDIO_CHANNEL mono (default), left or right: one side of a stereo card
                    (the Digirig Zero hat: radio A left, radio B right)
  TCI_DEVICE_NAME   the radio's name, for the log (clients are told the
                    card's name instead: card_device below)
  TCI_DEVICE_AS     for trials, not in tci.env: what clients are told as TCI's
                    device in place of the card's name (RadioMail 2.1.0 lists
                    only a server that says OpenX6X00). Given to the unit by
                    hand, in a drop-in; empty or missing: the card's name
  TCI_BIND          the address to listen on; empty: every address (clients
                    from outside the local network are refused in any case)
  TCI_PORT          default 40001
  TCI_MAX_TX_SECONDS  the key-down limit, 1 to 600, default 180
  TCI_TX_BUFFER_MS  transmit audio asked for ahead of time (the lead), 20 to
                    500 ms, default 300; aplay holds twice that
  TCI_RIG_STATUS    the file that says whether the radio answers (rigstatus),
                    set by tci-run, not in tci.env; empty or missing: none
  HAMLIB_DIGU       hamlib: the Hamlib mode for TCI's digu: PKTUSB (default),
  HAMLIB_DIGL       PKTLSB (digl's default), USB or LSB, or none to leave the
                    mode out (the radio profile's; the QMX+ needs
                    HAMLIB_DIGU=PKTLSB and HAMLIB_DIGL=none)

And, for a computer, not set on a card:

  LINK705_NAME      the computer's name, which takes the place of avahi's
                    answer (card_device below)
  LINK705_NETWORKS  a file of the networks clients may come from, in place of
                    /proc/net (server.read_card_networks)

On SIGTERM or SIGINT the server closes: a keyed radio is unkeyed first.
"""
import asyncio
import logging
import os
import re
import signal
import socket
import subprocess
import sys
from dataclasses import dataclass

from . import audio, ptt
from .cat_rigctl import DATA_CHOICES
from .catbase import CatError
from .rigstatus import RigStatus
from .server import Server, Settings


class ConfigError(ValueError):
    pass


@dataclass
class Config:
    driver: str
    cat_device: str
    cat_baud: int
    rigctld_port: int
    audio_device: str
    device_name: str
    device_as: str
    bind: str
    port: int
    max_tx: float
    silence: float
    tx_buffer_ms: int
    # The name in the greeting's protocol line (Sardar, 2026-12-28): esdr, the
    # name ExpertSDR gave there in TCI's first versions and TCIBridge gives, not
    # a name of the card's own. Which card it is, the device line says. JTDX
    # speaks its ExpertSDR3 dialect only to the exact name ExpertSDR3.
    program: str = "esdr"
    vfo_limits: tuple = (100000, 56000000)
    hamlib_digu: object = "PKTUSB"   # a Hamlib mode name, or None: not offered
    hamlib_digl: object = "PKTLSB"
    channel: str = "mono"            # mono, or left or right of a stereo sound card
    ptt: str = "RIG"                 # RIG, RTS, DTR or NONE


def _number(env, key, default, lo, hi):
    raw = env.get(key, "").strip()
    if raw == "":
        return default
    try:
        v = int(raw)
    except ValueError:
        raise ConfigError(f"{key} must be a whole number, not {raw!r}") from None
    if not lo <= v <= hi:
        raise ConfigError(f"{key} must be from {lo} to {hi}, not {v}")
    return v


def _data_mode(env, key, default):
    raw = env.get(key, "").strip().upper() or default
    if raw == "NONE":
        return None
    if raw not in DATA_CHOICES:
        raise ConfigError(f"{key} must be one of {', '.join(DATA_CHOICES)} or none, not {raw!r}")
    return raw


def _ptt(env):
    """CAT_PTT as it holds for the radio of HAMLIB_MODEL."""
    model = env.get("HAMLIB_MODEL", "").strip()
    try:
        return ptt.method(env.get("CAT_PTT", "").strip() or "RIG",
                          int(model) if model.isdecimal() else None)
    except ValueError as e:
        raise ConfigError(f"CAT_PTT: {e}") from None


def config(env):
    driver = env.get("CAT_DRIVER", "").strip()
    if driver not in ("lab599", "hamlib"):
        raise ConfigError(f"CAT_DRIVER must be lab599 or hamlib, not {driver!r}")
    device = env.get("CAT_DEVICE", "").strip()
    baud = 0
    if driver == "lab599":
        if not device:
            raise ConfigError("CAT_DEVICE is empty: the radio's CAT serial port is needed")
        baud = _number(env, "CAT_BAUD", 9600, 1200, 115200)
    digu = _data_mode(env, "HAMLIB_DIGU", "PKTUSB")
    digl = _data_mode(env, "HAMLIB_DIGL", "PKTLSB")
    if digu and digu == digl:
        raise ConfigError(f"HAMLIB_DIGU and HAMLIB_DIGL are both {digu}: they must differ")
    sound = env.get("TCI_AUDIO_DEVICE", "").strip()
    if not sound:
        raise ConfigError("TCI_AUDIO_DEVICE is empty: the radio's sound device is needed")
    channel = env.get("TCI_AUDIO_CHANNEL", "").strip() or "mono"
    if channel not in ("mono", "left", "right"):
        raise ConfigError(f"TCI_AUDIO_CHANNEL must be mono, left or right, not {channel!r}")
    device_as = env.get("TCI_DEVICE_AS", "").strip()
    if device_as and not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._+-]{0,31}", device_as):
        raise ConfigError("TCI_DEVICE_AS must be 1 to 32 letters, digits, spaces or . _ + -, "
                          f"the first a letter or a digit, not {device_as!r}")
    return Config(
        driver=driver, cat_device=device, cat_baud=baud,
        rigctld_port=_number(env, "RIGCTLD_PORT", 4532, 1, 65535),
        hamlib_digu=digu, hamlib_digl=digl,
        audio_device=sound, channel=channel, ptt=_ptt(env),
        device_name=env.get("TCI_DEVICE_NAME", "").strip() or "radio",
        device_as=device_as,
        bind=env.get("TCI_BIND", "").strip(),
        port=_number(env, "TCI_PORT", 40001, 1, 65535),
        max_tx=float(_number(env, "TCI_MAX_TX_SECONDS", 180, 1, 600)),
        silence=1.0,
        tx_buffer_ms=_number(env, "TCI_TX_BUFFER_MS", 300, 20, 500),
    )


_AVAHI_HOST_NAME = ("busctl", "--system", "call", "org.freedesktop.Avahi", "/",
                    "org.freedesktop.Avahi.Server", "GetHostName")


def ask_avahi():
    """avahi's answer to GetHostName: `s "tx500mp"` for a card at tx500mp.local."""
    return subprocess.run(_AVAHI_HOST_NAME, capture_output=True, text=True, timeout=2,
                          check=True).stdout


def card_device(ask=ask_avahi):
    """The name clients are told, TCI's `device`: link705, or link705-<name>
    for a card that answers at another name than link705.local (Sardar,
    2026-12-23), so that a program that lists the TCI servers it found can
    tell two cards apart. The name is the one avahi answers to at this moment,
    the same that the card's announcement carries ("Link705 on <name>"), in
    lower case. link705 alone when avahi does not answer or gives something
    that is not a host name. When LINK705_NAME is set it is the name, by the
    same rule, and avahi is not asked.
    """
    given = os.environ.get("LINK705_NAME")
    if given is None:
        try:
            m = re.fullmatch(r's "([A-Za-z0-9-]{1,63})"\s*', ask())
        except (OSError, subprocess.SubprocessError):
            m = None
        given = m.group(1) if m else ""
    name = given.lower() if re.fullmatch(r"[A-Za-z0-9-]{1,63}", given) else "link705"
    return "link705" if name == "link705" else f"link705-{name}"


def device_for(c):
    """What the server tells clients: the trial name when one is given, else the card's."""
    return c.device_as or card_device


def make_cat(c):
    if c.driver == "lab599":
        from .cat_lab599 import Lab599
        from .serialport import open_port
        return Lab599(open_port(c.cat_device, c.cat_baud))
    from .cat_rigctl import RigctlLink
    return RigctlLink(lambda: socket.create_connection(("127.0.0.1", c.rigctld_port), timeout=2),
                      digu=c.hamlib_digu, digl=c.hamlib_digl, ptt=c.ptt != "NONE")


async def serve(c, cat, log, rig_status):
    chans = 1 if c.channel == "mono" else 2   # a stereo card serves one side
    server = Server(Settings(host=c.bind or None, port=c.port, program=c.program,
                             device=device_for(c), vfo_limits=c.vfo_limits,
                             silence=c.silence, max_tx=c.max_tx,
                             tx_lead=c.tx_buffer_ms / 1000),
                    cat,
                    capture=lambda: audio.Capture(audio.arecord_argv(c.audio_device, chans),
                                                  c.channel),
                    playback=lambda: audio.Playback(audio.aplay_argv(c.audio_device,
                                                                     c.tx_buffer_ms, chans),
                                                    c.channel),
                    rig_status=rig_status)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop.set)
    await server.start()
    await stop.wait()
    log.info("stopping")
    await server.close()


def main():
    logging.basicConfig(level=logging.INFO, stream=sys.stdout, format="%(message)s")
    log = logging.getLogger("link705-tci")
    try:
        c = config(os.environ)
        cat = make_cat(c)
    except (ConfigError, OSError) as e:
        log.error("link705-tci: %s", e)
        return 1
    if c.driver == "lab599":
        try:
            log.info("radio: %s, ID %s", c.device_name, cat.identify())
            if c.device_as:
                log.info("clients are told device:%s (TCI_DEVICE_AS), not the card's name",
                         c.device_as)
        except CatError as e:
            log.error("link705-tci: %s", e)
            return 1
    rig_status = RigStatus(os.environ.get("TCI_RIG_STATUS"), log)
    try:
        cat.unkey()                     # whatever happened before, start in receive
        rig_status.note(True)
    except CatError as e:
        rig_status.note(False)
        log.warning("could not send the radio to receive at start: %s", e)
    asyncio.run(serve(c, cat, log, rig_status))
    return 0
