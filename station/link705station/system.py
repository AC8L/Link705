"""What the station asks of the computer: its name, its addresses and, on the
Mac, the sound devices, networks and serial ports there are just now.

As a command, for the runner:
  python3 -m link705station.system refresh --home DIR --settings DIR --run DIR
"""
import argparse
import fcntl
import ipaddress
import json
import os
import re
import signal
import socket
import subprocess
import sys

from . import paths as folders
from .log import Log

MAC = sys.platform == "darwin"
SCUTIL = "/usr/sbin/scutil"
IFCONFIG = "/sbin/ifconfig"     # another ifconfig on PATH may write otherwise
IP = "ip"
REFRESH_LIMIT = 5               # seconds for each program


def _run(argv, outcomes=None, tool=None):
    """What the program printed, or None when it failed or took too long.

    It and whatever it started are a process group of their own, which is
    ended if it has not finished: also when this process is being ended.
    outcomes[tool] becomes how it failed, "" if it did not, and the first
    line of what it said on standard error.
    """
    def note(how, said=b""):
        if outcomes is not None:
            line = said.decode("utf-8", "replace").strip().partition("\n")[0]
            outcomes[tool] = (how, "".join(c for c in line if c.isprintable())[:200])

    try:
        child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, start_new_session=True)
    except FileNotFoundError:
        return note("not found")
    except OSError as e:
        return note(f"cannot be run: {e.strerror}")
    done = False
    try:
        out, err = child.communicate(timeout=REFRESH_LIMIT)
        done = True
    except subprocess.TimeoutExpired:
        return note(f"no end within {REFRESH_LIMIT} s")
    finally:
        if not done:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            child.stdout.close()
            child.stderr.close()
            child.wait()
    code = child.returncode
    if code:
        return note(f"exit {code}" if code > 0 else f"signal {-code}", err)
    note("")
    return out


def _text(argv):
    return (_run(argv) or b"").decode("utf-8", "replace")


def host_name():
    """The computer's name, its first label."""
    name = _text([SCUTIL, "--get", "LocalHostName"]).strip() if MAC else ""
    return (name or socket.gethostname()).split(".")[0]


def _interfaces(outcomes=None):
    """ifconfig's interfaces that are up: (flags, [(address, prefix length)])."""
    out, flags = [], set()
    listed = _run([IFCONFIG], outcomes, "ifconfig") or b""
    for line in listed.decode("utf-8", "replace").splitlines():
        head = re.match(r"\S+: flags=[0-9a-f]+<([^>]*)>", line)
        if head:
            flags = set(head.group(1).split(","))
            if "UP" in flags:
                out.append((flags, []))
            continue
        word = line.split()
        if "UP" not in flags or len(word) < 2:
            continue
        address = word[1].split("%")[0]
        try:
            if word[0] == "inet" and "netmask" in word:
                mask = int(word[word.index("netmask") + 1], 16)
                out[-1][1].append((address, bin(mask).count("1")))
            elif word[0] == "inet6" and "prefixlen" in word:
                out[-1][1].append((address, int(word[word.index("prefixlen") + 1])))
        except (ValueError, IndexError):
            pass
    return out


def addresses():
    """The computer's addresses, IPv4 first, without loopback and link-local."""
    if MAC:
        found = [address for _, has in _interfaces() for address, _ in has]
    else:
        found = re.findall(r"\sinet6?\s+([^\s/]+)", _text([IP, "-o", "addr", "show", "up"]))
    out = []
    for text in found:
        try:
            address = ipaddress.ip_address(text)
        except ValueError:
            continue
        if not (address.is_loopback or address.is_link_local) and address not in out:
            out.append(address)
    return [str(a) for a in sorted(out, key=lambda a: a.version)]


def networks():
    """The Mac's local networks, one "192.168.1.0/24" each. Elsewhere none:
    the TCI server reads them from /proc by itself."""
    return _networks()


def _networks(outcomes=None):
    out = []
    for flags, has in _interfaces(outcomes) if MAC else []:
        if flags & {"LOOPBACK", "POINTOPOINT"}:
            continue
        for address, length in has:
            try:
                net = ipaddress.ip_network(f"{address}/{length}", strict=False)
            except ValueError:
                continue
            if (not net.is_link_local and 0 < net.prefixlen < net.max_prefixlen
                    and str(net) not in out):
                out.append(str(net))
    return out


def _report(paths, outcomes):
    """A line in the log for each program that fails in another way than the
    last time, or works again. RUN/inputs.status holds the last time's."""
    status = paths.run / "inputs.status"
    try:
        before = dict(json.loads(status.read_text()))
    except (OSError, ValueError, TypeError):
        before = {}
    log = Log(paths)
    for tool, (how, said) in outcomes.items():
        if how == before.get(tool, ""):
            continue
        if how:
            log.line(f"{tool} failed: {how}" + (f": {said}" if said else ""))
        else:
            log.line(f"{tool} works again")
    now = {tool: how for tool, (how, _) in outcomes.items() if how}
    if now != before:
        folders.write_whole(status, json.dumps(now) + "\n")


def refresh_inputs(paths):
    """On the Mac, RUN/sounds, RUN/networks and RUN/ports/ as things are now.

    One caller at a time does it. One that finds another at it waits for that
    one's end and takes its result.
    """
    if paths.kind != "mac":
        return
    with open(paths.run / "inputs.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            fcntl.flock(lock, fcntl.LOCK_SH)
            return
        tool = str(paths.home / "tools" / "link705-mac")
        outcomes = {}
        sounds = _run([tool, "sounds"], outcomes, "link705-mac sounds") or b""
        folders.write_whole(paths.run / "sounds", sounds.decode("utf-8", "surrogateescape"))
        ports = paths.run / "ports"
        ports.mkdir(mode=0o700, exist_ok=True)
        _run([tool, "ports", str(ports)], outcomes, "link705-mac ports")
        folders.write_whole(paths.run / "networks",
                            "".join(f"{n}\n" for n in _networks(outcomes)))
        _report(paths, outcomes)


def main(argv=None):
    parser = argparse.ArgumentParser(prog="link705station.system")
    parser.add_argument("verb", choices=("refresh",))
    for name in ("--home", "--settings", "--run"):
        parser.add_argument(name, required=True)
    args = parser.parse_args(argv)
    # Ended by a signal, _run still ends the program it is waiting for.
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(number, lambda got, frame: sys.exit(128 + got))
    refresh_inputs(folders.open_paths(args.home, args.settings, args.run))


if __name__ == "__main__":
    main()
