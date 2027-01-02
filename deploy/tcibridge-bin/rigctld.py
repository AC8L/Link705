#!/usr/bin/python3 -I
"""The filter between TCIBridge and Hamlib's rigctld (TCIBridge beta).

TCIBridge looks "rigctld" up in PATH and starts it as
    rigctld -m MODEL -t PORT -T 127.0.0.1 [-r DEVICE -s BAUD] [-P TYPE]
tcibridge-run puts this file first in that PATH, under the name rigctld. The
filter starts the real rigctld on a free port of 127.0.0.1, listens on PORT
itself and passes on only whole lines of the forms TCIBridge sends, one
command a line (rigctld itself runs every command of a line, so a line is
judged as a whole and never by its first word):

    f   m   t   F <hertz>   M <mode> <passband>   T <0-3>
    L <level> <value>       (not for the Lab599 radios)
    +w FL;   +W FL<0-3><0-1>; 0     (for the TX-500MP alone, model 2060)

Every other line is answered "RPRT -11" and never reaches the radio: for the
Lab599 radios (Hamlib models 2050 and 2060) that is also a level such as
"L RFPOWER", for which Hamlib probes the radio with PC000; and PC255;.

The two lines for the TX-500MP are its receive filter, which the radio chooses
by number and Hamlib's model does not choose at all: "+w FL;" has rigctld
write FL; and read the radio's answer (FLab;: a the receive filter, b the
transmit filter), "+W FLab; 0" has it write FLab; and read nothing. These two
spellings are the whole of it: no other raw command, and no other text in
these, reaches the radio. And:

- a mode of CW or CWR is answered "RPRT -1", for every radio (as the card's
  own TCI server never selects CW);
- for the Lab599 radios the PTT is always by CAT: a -P from TCIBridge's page
  (RTS, DTR) is not passed on, and RTS and DTR are both held off;
- for every other radio on a serial port, RTS and DTR are held off, except
  the one -P makes the PTT line;
- on a serial port hardware handshake is off, for every radio;
- the radio is put in receive (T 0) once when the filter starts: a filter
  started again after its rigctld died knows nothing of a radio left keyed;
- a radio keyed (T 1, T 2, T 3) for LINK705_MAX_TX seconds is unkeyed (T 0)
  on a connection of the filter's own;
- a connection that closes while it holds the radio keyed, the filter's own
  end (TERM, INT, HUP) and the death of the program that started it unkey too;
- the radio counts as unkeyed only when rigctld answers "RPRT 0" to a T 0,
  the program's or the filter's: an unkey that fails is tried again every
  second;
- the real rigctld ends with the filter, however the filter ends.

TCIBridge asks only f, m, t, F, M, T, levels and the two filter lines, each
answered as its own reader expects (f and t one line, m two, a filter line up
to the line that has RPRT in it, as rigctld ends a raw answer with a NUL and
no line end; anything else up to a RPRT line).

Environment: LINK705_REAL_RIGCTLD (the real program; tcibridge-run names the
one of the card's TCIBridge build, default ../hamlib/bin/rigctld beside this
file's folder), LINK705_MAX_TX (seconds, default 180, kept to 1..600 as the
card's own limit is), LINK705_FILTER_LOG (a file to append to, for tests;
default: the system log).
"""
import asyncio
import ctypes
import os
import re
import signal
import socket
import sys
import time

# TCIBridge starts its children from two threads with pipes that are not
# close-on-exec: this process can inherit the pipe its audio thread is reading
# ("arecord -l"), and that read then never ends, so no audio starts. Close
# everything inherited beyond the three standard files.
os.closerange(3, 1024)

HERE = os.path.dirname(os.path.abspath(sys.argv[0]))
REAL = os.environ.get("LINK705_REAL_RIGCTLD", os.path.join(HERE, "..", "hamlib", "bin", "rigctld"))
LOG = os.environ.get("LINK705_FILTER_LOG", "")


def limit_of(text):
    """The key-down limit in seconds: 1 to 600; 180 for what is no number."""
    try:
        seconds = float(text)
    except ValueError:
        return 180.0
    if seconds != seconds:                      # nan
        return 180.0
    return min(600.0, max(1.0, seconds))


LIMIT = limit_of(os.environ.get("LINK705_MAX_TX", "180"))


def log(text):
    line = f"link705 rigctld filter: {text}"
    if LOG:
        with open(LOG, "a") as f:
            f.write(f"{time.strftime('%H:%M:%S')} {line}\n")
        return
    try:
        import syslog
        syslog.syslog(line)
    except Exception:
        pass


LAB599 = (2050, 2060)      # Hamlib's Lab599 TX-500 and TX-500MP
# The whole lines TCIBridge sends (its src/rig.cpp), words one space apart.
NUMBER = r"\d+(?:\.\d+)?"
FORMS = ("[fmt]", "F " + NUMBER, r"M [A-Za-z][A-Za-z0-9-]* -?\d+", "T [0-3]")
LEVELS = ("L [A-Z][A-Z0-9_]* -?" + NUMBER,)
TX500MP = 2060
# The TX-500MP's receive filter by number: read, and set with no answer read.
FILTER_READ, FILTER_SET = r"\+w FL;", r"\+W FL[0-3][01]; 0"


def refused(words, model):
    """(why, answer) when the line of these words is not passed on, else
    None. An empty line is nothing to refuse for a radio that is not a
    Lab599 one: it is dropped."""
    lab = model in LAB599
    if not words and not lab:
        return None
    text = " ".join(words)
    forms = FORMS if lab else FORMS + LEVELS
    if model == TX500MP:
        forms += (FILTER_READ, FILTER_SET)
    known = any(re.fullmatch(form, text) for form in forms)
    if lab and not known:
        what = "frequency, mode, PTT and the receive filter" if model == TX500MP else "frequency, mode and PTT"
        return f"only {what} are passed on for this radio", b"RPRT -11\n"
    if any(word.upper() in ("CW", "CWR") for word in words):
        return "CW and CW-R are never selected", b"RPRT -1\n"
    if not known:
        return "only the lines TCIBridge sends are passed on, one command a line", b"RPRT -11\n"
    return None


def real_argv(argv, port, model):
    """The real rigctld's arguments: our port, no hardware handshake, the
    lines held off, and for the Lab599 radios no PTT line."""
    out, serial, ptt = [REAL], False, ""
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "-t" and i + 1 < len(argv):
            out += ["-t", str(port)]
            i += 2
            continue
        if a == "-P" and i + 1 < len(argv):
            if model in LAB599:
                i += 2
                continue
            ptt = argv[i + 1].upper()
        if a == "-r":
            serial = True
        out.append(a)
        i += 1
    if serial:
        # Hamlib refuses a line state while the radio's default is hardware
        # handshake, which would also drive RTS: it goes off first.
        conf = ["serial_handshake=None"]
        conf += [c for c, line in (("rts_state=OFF", "RTS"), ("dtr_state=OFF", "DTR")) if ptt != line]
        out.append("--set-conf=" + ",".join(conf))
    return out


def die_with_me():
    """In the real rigctld, before it starts: end when the filter ends, however that comes about (TCIBridge
    kills what it started after 2 s). A rigctld left behind would keep the radio's port."""
    try:
        ctypes.CDLL(None).prctl(1, signal.SIGTERM)      # PR_SET_PDEATHSIG
    except (AttributeError, OSError):                   # not Linux (the tests on a Mac)
        pass


def option(argv, name, default):
    return argv[argv.index(name) + 1] if name in argv and argv.index(name) + 1 < len(argv) else default


class Filter:
    def __init__(self, real_port, model):
        self.real_port = real_port
        self.model = model
        self.keyed_at = None     # when the radio was keyed through the filter
        self.keyed_by = None     # the connection that keyed it
        self.owed = ""           # why an unkey that failed is still owed
        self.try_at = 0.0        # and when it is tried again

    async def send_unkey(self):
        """T 0 on a connection of the filter's own: whether rigctld answered RPRT 0."""
        w = None
        try:
            r, w = await asyncio.wait_for(asyncio.open_connection("127.0.0.1", self.real_port), 2)
            w.write(b"T 0\n")
            await w.drain()
            answer = (await asyncio.wait_for(r.readline(), 3)).decode("latin1").strip()
        except Exception as e:
            log(f"UNKEY FAILED: {e!r}")
            return False
        finally:
            if w is not None:
                w.close()
        if answer != "RPRT 0":
            log(f"UNKEY FAILED: rigctld answered {answer!r}")
            return False
        log("unkeyed: rigctld answered 'RPRT 0'")
        return True

    async def unkey(self, why):
        """Unkey a radio keyed through the filter: whether rigctld confirmed
        it. Until it does the radio stays taken as keyed, and watch() tries
        again every second."""
        log(f"unkeying the radio: {why}")
        self.keyed_by = None
        if await self.send_unkey():
            self.keyed_at, self.owed = None, ""
            return True
        self.owed, self.try_at = why, time.monotonic() + 1
        return False

    async def watch(self, parent):
        while True:
            await asyncio.sleep(0.2)
            now = time.monotonic()
            if self.keyed_at is not None and now >= self.try_at:
                if self.owed:
                    await self.unkey(self.owed)
                elif now - self.keyed_at >= LIMIT:
                    await self.unkey(f"keyed for the limit of {LIMIT:g} s")
            if os.getppid() != parent:
                if self.keyed_at is not None:
                    await self.unkey("the program that started the filter has gone")
                log("the program that started the filter has gone: ending")
                return

    async def answer(self, up_r, cmd):
        """The real rigctld's answer, by TCIBridge's own rules: f and t one
        line, m two lines, a filter line (the extended form) up to the line
        with RPRT in it, anything else up to a RPRT line."""
        lines = []
        while True:
            raw = await asyncio.wait_for(up_r.readline(), 5)
            if not raw:
                raise ConnectionError("rigctld closed")
            lines.append(raw)
            if raw.startswith(b"RPRT ") or (cmd.startswith("+") and b"RPRT " in raw):
                break
            if cmd in ("f", "t") and len(lines) == 1:
                break
            if cmd == "m" and len(lines) == 2:
                break
        return lines

    async def serve(self, reader, writer):
        me = object()
        try:
            up_r, up_w = await asyncio.open_connection("127.0.0.1", self.real_port)
        except OSError:
            writer.close()
            return
        try:
            while True:
                raw = await reader.readline()
                if not raw:
                    break
                parts = raw.decode("latin1").split()
                line = " ".join(parts)
                no = refused(parts, self.model)
                if no:
                    log(f"refused {raw.decode('latin1').strip()!r}: {no[0]}")
                    writer.write(no[1])
                    await writer.drain()
                    continue
                if not parts:
                    continue
                cmd = parts[0]
                if cmd == "T" and parts[1] != "0" and self.keyed_at is None:
                    self.keyed_at, self.keyed_by = time.monotonic(), me
                    log(f"keyed ({line})")
                if re.fullmatch(FILTER_SET, line):
                    log(f"receive filter set ({line})")
                up_w.write(line.encode("latin1") + b"\n")
                await up_w.drain()
                lines = await self.answer(up_r, cmd)
                if cmd == "T" and parts[1] == "0" and self.keyed_at is not None:
                    said = lines[-1].decode("latin1").strip()
                    if said == "RPRT 0":
                        log(f"unkeyed by the program after {time.monotonic() - self.keyed_at:.1f} s")
                        self.keyed_at, self.keyed_by, self.owed = None, None, ""
                    else:
                        log(f"the program's unkey was answered {said!r}: the radio is taken as still keyed")
                writer.write(b"".join(lines))
                await writer.drain()
        except (ConnectionError, OSError, asyncio.TimeoutError) as e:
            log(f"connection ended: {e!r}")
        finally:
            up_w.close()
            writer.close()
            if self.keyed_by is me:
                await self.unkey("the connection that keyed the radio closed")


async def main():
    argv = sys.argv[1:]
    port = int(option(argv, "-t", "4532"))
    host = option(argv, "-T", "127.0.0.1")
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    real_port = s.getsockname()[1]
    s.close()
    model = int(option(argv, "-m", "1"))
    cmd = real_argv(argv, real_port, model)
    log(f"starting {' '.join(cmd)} (the limit is {LIMIT:g} s)")
    real = await asyncio.create_subprocess_exec(*cmd, preexec_fn=die_with_me)
    f = Filter(real_port, model)

    for _ in range(35):                         # TCIBridge waits 4 s for its rigctld
        if real.returncode is not None:
            sys.exit(real.returncode)
        try:
            _, w = await asyncio.open_connection("127.0.0.1", real_port)
            w.close()
            break
        except OSError:
            await asyncio.sleep(0.1)
    else:
        real.terminate()
        sys.exit(1)

    server = await asyncio.start_server(f.serve, host, port, reuse_address=True)
    log("the filter starts: the radio is put in receive")
    first = asyncio.ensure_future(f.send_unkey())    # once; a failure is in the log
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        loop.add_signal_handler(sig, stop.set)
    waits = [asyncio.ensure_future(c) for c in (stop.wait(), real.wait(), f.watch(os.getppid()))]
    await asyncio.wait(waits, return_when=asyncio.FIRST_COMPLETED)
    server.close()
    if real.returncode is None:
        if f.keyed_at is not None and not await f.unkey("the filter is ending"):
            await f.unkey("the filter is ending, again")
        real.terminate()
        try:
            await asyncio.wait_for(real.wait(), 3)
        except asyncio.TimeoutError:
            real.kill()
        sys.exit(0)
    log(f"rigctld ended with {real.returncode}")
    sys.exit(real.returncode)


asyncio.run(main())
