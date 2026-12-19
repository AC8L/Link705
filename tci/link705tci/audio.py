"""The card side of the audio: arecord and aplay at 48 kHz, 16-bit, mono.

Capture runs arecord on the radio's sound device and gives blocks of float
samples (-1.0 .. 1.0); Playback runs aplay and takes them. Both are child
processes, so the sound levels set on the Sound page apply as they are,
and nothing here talks to ALSA itself. Chunker cuts samples into the block
size a client asked for.
"""
import array
import asyncio
import sys

RATE = 48000
_FULL = 32768.0
_READ = 4096  # bytes per read from arecord: 2048 samples, about 43 ms

_LITTLE = sys.byteorder == "little"


def s16_to_floats(raw):
    a = array.array("h")
    a.frombytes(raw[: len(raw) - len(raw) % 2])
    if not _LITTLE:
        a.byteswap()
    return [v / _FULL for v in a]


def floats_to_s16(values):
    a = array.array("h", (32767 if v >= 32767 / _FULL else -32768 if v <= -1.0
                          else int(round(v * _FULL)) for v in values))
    if not _LITTLE:
        a.byteswap()
    return a.tobytes()


class Chunker:
    """Collects samples and gives them back in blocks of `size`."""

    def __init__(self, size):
        self.size = size
        self._buf = []

    def add(self, samples):
        self._buf.extend(samples)
        out = []
        while len(self._buf) >= self.size:
            out.append(self._buf[:self.size])
            del self._buf[:self.size]
        return out


def pick_channel(samples, channel):
    """One channel of interleaved stereo; a trailing unpaired sample is dropped."""
    if channel == "left":
        return samples[0::2][:len(samples) // 2]
    if channel == "right":
        return samples[1::2]
    return samples


def spread(samples, channel):
    """Mono samples onto one side of interleaved stereo, silence on the other."""
    if channel not in ("left", "right"):
        return samples
    out = []
    for s in samples:
        out.extend((s, 0.0) if channel == "left" else (0.0, s))
    return out


def arecord_argv(device, channels=1):
    return ["arecord", "-q", "-D", device, "-t", "raw", "-f", "S16_LE", "-r", str(RATE),
            "-c", str(channels)]


def aplay_argv(device, lead_ms, channels=1):
    """aplay holds twice the lead and starts playing once the lead is in."""
    return ["aplay", "-q", "-D", device, "-t", "raw", "-f", "S16_LE", "-r", str(RATE),
            "-c", str(channels), f"--buffer-time={2 * lead_ms * 1000}", f"--start-delay={lead_ms * 1000}"]


class _Child:
    def __init__(self, argv):
        self.argv = argv
        self.proc = None

    async def stop(self):
        p = self.proc
        if p is None or p.returncode is not None:
            return
        if p.stdin is not None:
            try:
                p.stdin.close()
            except (BrokenPipeError, ConnectionResetError):
                pass
            try:
                await asyncio.wait_for(p.wait(), 1)
                return
            except asyncio.TimeoutError:
                pass
        p.terminate()
        try:
            await asyncio.wait_for(p.wait(), 2)
        except asyncio.TimeoutError:
            p.kill()
            await p.wait()


class Capture(_Child):
    def __init__(self, argv, channel="mono"):
        super().__init__(argv)
        self.channel = channel

    async def start(self):
        self.proc = await asyncio.create_subprocess_exec(
            *self.argv, stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE)

    async def read(self):
        """The next samples, or None once arecord has ended."""
        raw = await self.proc.stdout.read(_READ)
        if not raw:
            return None
        frame = 2 if self.channel == "mono" else 4
        if len(raw) % frame:
            try:
                raw += await self.proc.stdout.readexactly(frame - len(raw) % frame)
            except asyncio.IncompleteReadError as e:
                raw += e.partial
        return pick_channel(s16_to_floats(raw), self.channel)


class Playback(_Child):
    def __init__(self, argv, channel="mono"):
        super().__init__(argv)
        self.channel = channel
        self.failed = False

    async def start(self):
        self.failed = False
        self.proc = await asyncio.create_subprocess_exec(
            *self.argv, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL)

    async def write(self, samples):
        """Sends samples to aplay. A dead aplay sets failed instead of raising."""
        if self.failed or self.proc is None:
            return
        try:
            self.proc.stdin.write(floats_to_s16(spread(samples, self.channel)))
            await self.proc.stdin.drain()
        except (BrokenPipeError, ConnectionResetError):
            self.failed = True
