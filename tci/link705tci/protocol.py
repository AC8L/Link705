"""TCI's text commands (TCI 2.1, section 4), for one client of the card's server.

Protocol does no I/O. handle() takes one text message from the client and
returns a Reply: the lines to send to every client (to_all), the lines for
this client only (to_me), and the radio actions to take (SetFrequency,
SetMode, Key, Unkey, SetFilter, ReadFilter). The server runs the actions; when the radio does
something else, it calls radio_frequency(), radio_mode() or radio_trx() and
sends what they return.

What the card's radios cannot do is answered with the current state, never
acted on: one transceiver with one channel, no split, no second receiver, no
IF offset, no TUNE, no DRIVE. The receive filter (rx_filter_band) is the
radio's to say: a read and a set are actions, and the server words the answer
with filter_is() once the radio has been asked. CW in any form is refused: the TX-500MP
transmits continuously in CW and CW-R (docs/bench-results.md).
"""
from dataclasses import dataclass, field

from . import frames

VERSION = "2.1"


@dataclass(frozen=True)
class SetFrequency:
    hz: int


@dataclass(frozen=True)
class SetMode:
    mode: str


@dataclass(frozen=True)
class Key:
    pass


@dataclass(frozen=True)
class Unkey:
    pass


@dataclass(frozen=True)
class SetFilter:
    low: int
    high: int


@dataclass(frozen=True)
class ReadFilter:
    pass


@dataclass
class Reply:
    to_all: list = field(default_factory=list)
    to_me: list = field(default_factory=list)
    actions: list = field(default_factory=list)
    refused: list = field(default_factory=list)  # why, for the log

    def add(self, other):
        self.to_all += other.to_all
        self.to_me += other.to_me
        self.actions += other.actions
        self.refused += other.refused


@dataclass
class Audio:
    """One client's audio stream settings (TCI's unidirectional commands)."""
    on: bool = False
    rate: int = 48000
    fmt: int = frames.FLOAT32
    channels: int = 2
    samples: int = 2048
    tx_buffering: int = 50


def parse(text):
    """[(name in lower case, [args])] for every command in one message."""
    out = []
    for part in text.split(";"):
        part = part.strip()
        if not part:
            continue
        name, _, rest = part.partition(":")
        args = [a.strip() for a in rest.split(",")] if rest.strip() else []
        out.append((name.strip().lower(), args))
    return out


def _word(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    return str(v)


def format_command(name, *args):
    name = name.lower()
    return f"{name}:{','.join(_word(a) for a in args)};" if args else f"{name};"


def is_cw(mode):
    return mode.lower().startswith("cw")


def _int(s):
    try:
        return int(s)
    except (TypeError, ValueError):
        return None


def _bool(s):
    return {"true": True, "false": False}.get((s or "").lower())


def _limit(v, lo, hi):
    return max(lo, min(hi, v))


class Protocol:
    def __init__(self, *, program, device, vfo_limits, modes, freq, mode, rx_filter=None):
        self.program = program
        self.device = device
        self.vfo_limits = vfo_limits
        self.modes = tuple(m.lower() for m in modes if not is_cw(m))
        self.freq = freq
        self.mode = mode.lower()
        self.trx = False
        self.rx_filter = rx_filter      # (low, high) in Hz, or None: not known
        self.audio = Audio()

    # What is sent on connect.

    def greeting(self):
        lo, hi = self.vfo_limits
        c = format_command
        filt = self._filter_lines()
        return [
            c("protocol", self.program, VERSION),
            c("device", self.device),
            c("receive_only", False),
            c("trx_count", 1),
            c("channels_count", 1),
            c("vfo_limits", lo, hi),
            c("if_limits", 0, 0),
            c("modulations_list", *self.modes),
            c("dds", 0, self.freq),
            c("if", 0, 0, 0),
            c("vfo", 0, 0, self.freq),
            c("modulation", 0, self.mode),
            *filt,
            c("trx", 0, self.trx),
            c("tune", 0, False),
            c("tx_enable", 0, True),
            c("split_enable", 0, False),
            c("ready"),
            c("start"),
        ]

    # The client's commands.

    def handle(self, text):
        reply = Reply()
        for name, args in parse(text):
            method = getattr(self, "_cmd_" + name, None)
            if method is not None:
                reply.add(method(args))
        return reply

    def _freq_lines(self):
        return [format_command("vfo", 0, 0, self.freq), format_command("dds", 0, self.freq)]

    def _set_freq(self, hz):
        lo, hi = self.vfo_limits
        if hz is None or not lo <= hz <= hi:
            return None
        self.freq = hz
        return Reply(to_all=self._freq_lines(), actions=[SetFrequency(hz)])

    def _cmd_vfo(self, args):
        rx, ch = _int(args[0]) if args else 0, _int(args[1]) if len(args) > 1 else 0
        if rx == 0 and ch == 0 and len(args) >= 3:
            done = self._set_freq(_int(args[2]))
            if done:
                return done
        rx = 0 if rx is None else rx
        ch = 0 if ch is None else ch
        return Reply(to_me=[format_command("vfo", rx, ch, self.freq)])

    def _cmd_dds(self, args):
        if args and _int(args[0]) == 0 and len(args) >= 2:
            done = self._set_freq(_int(args[1]))
            if done:
                return done
        return Reply(to_me=[format_command("dds", 0, self.freq)])

    def _cmd_if(self, args):
        return Reply(to_me=[format_command("if", 0, 0, 0)])

    def _cmd_modulation(self, args):
        same = Reply(to_me=[format_command("modulation", 0, self.mode)])
        if len(args) < 2 or _int(args[0]) != 0:
            return same
        want = args[1].lower()
        if is_cw(want):
            same.refused.append(f"modulation {want}: CW is never selected")
            return same
        if want not in self.modes:
            return same
        self.mode = want
        return Reply(to_all=[format_command("modulation", 0, want)], actions=[SetMode(want)])

    def _cmd_trx(self, args):
        rx = _int(args[0]) if args else 0
        if rx != 0:
            return Reply(to_me=[format_command("trx", 0 if rx is None else rx, False)])
        on = _bool(args[1]) if len(args) > 1 else None
        if on is None:
            return Reply(to_me=[format_command("trx", 0, self.trx)])
        if on and (is_cw(self.mode) or self.mode not in self.modes):
            return Reply(to_me=[format_command("trx", 0, False)],
                         refused=[f"trx true in mode {self.mode}"])
        self.trx = on
        return Reply(to_all=[format_command("trx", 0, on)], actions=[Key() if on else Unkey()])

    def _cmd_rx_filter_band(self, args):
        if (_int(args[0]) if args else 0) != 0:
            return Reply()
        low, high = (_int(args[1]), _int(args[2])) if len(args) >= 3 else (None, None)
        if low is None or high is None or low >= high:
            return Reply(actions=[ReadFilter()])
        return Reply(actions=[SetFilter(low, high)])

    def _cmd_tune(self, args):
        return Reply(to_me=[format_command("tune", 0, False)])

    def _cmd_drive(self, args):
        return Reply(to_me=[format_command("drive", 0, 100)])

    def _cmd_split_enable(self, args):
        return Reply(to_me=[format_command("split_enable", 0, False)])

    def _cmd_rx_enable(self, args):
        rx = _int(args[0]) if args else 0
        rx = 0 if rx is None else rx
        return Reply(to_me=[format_command("rx_enable", rx, rx == 0)])

    def _cmd_start(self, args):
        return Reply(to_me=[format_command("start")])

    def _cmd_stop(self, args):
        reply = Reply(to_me=[format_command("stop")])
        if self.trx:
            self.trx = False
            reply.to_all.append(format_command("trx", 0, False))
            reply.actions.append(Unkey())
        return reply

    # Audio stream settings.

    def _cmd_audio_start(self, args):
        self.audio.on = True
        return Reply(to_me=[format_command("audio_start", 0)])

    def _cmd_audio_stop(self, args):
        self.audio.on = False
        return Reply(to_me=[format_command("audio_stop", 0)])

    def _cmd_audio_samplerate(self, args):
        return Reply(to_me=[format_command("audio_samplerate", self.audio.rate)])

    def _cmd_audio_stream_sample_type(self, args):
        names = {v: k for k, v in frames.FORMAT_NAMES.items()}
        if args and args[0].lower() in frames.FORMAT_NAMES:
            self.audio.fmt = frames.FORMAT_NAMES[args[0].lower()]
        return Reply(to_me=[format_command("audio_stream_sample_type", names[self.audio.fmt])])

    def _limited(self, name, attr, args, lo, hi):
        v = _int(args[0]) if args else None
        if v is not None:
            setattr(self.audio, attr, _limit(v, lo, hi))
        return Reply(to_me=[format_command(name, getattr(self.audio, attr))])

    def _cmd_audio_stream_channels(self, args):
        return self._limited("audio_stream_channels", "channels", args, 1, 2)

    def _cmd_audio_stream_samples(self, args):
        return self._limited("audio_stream_samples", "samples", args, 100, 2048)

    def _cmd_tx_stream_audio_buffering(self, args):
        return self._limited("tx_stream_audio_buffering", "tx_buffering", args, 50, 500)

    # What the radio did, told to every client.

    def radio_frequency(self, hz):
        if hz == self.freq:
            return []
        self.freq = hz
        return self._freq_lines()

    def radio_mode(self, mode):
        mode = mode.lower()
        if mode == self.mode:
            return []
        self.mode = mode
        return [format_command("modulation", 0, mode)]

    def _filter_lines(self):
        return [format_command("rx_filter_band", 0, *self.rx_filter)] if self.rx_filter else []

    def filter_is(self, band):
        """The answer to a read or a set of the receive filter: the band the
        radio has in use, or nothing when it is not known."""
        self.rx_filter = band
        return self._filter_lines()

    def radio_filter(self, band):
        if band == self.rx_filter:
            return []
        return self.filter_is(band)

    def radio_trx(self, on):
        if on == self.trx:
            return []
        self.trx = on
        return [format_command("trx", 0, on)]
