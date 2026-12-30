"""The station at work: its port, the pages, the remembered service, and the
order in which all of it starts and stops.

The main thread does the start and the stop. One thread waits for what ends
the station, one runs Waitress with its four. The radio comes first: at the
start it is returned to receive before the pages answer, at the stop before
they end.
"""
import contextlib
import errno
import os
import select
import signal
import socket
import threading
import time
import traceback

from flask import jsonify
from link705web.app import create_app, read_card_version
from waitress import create_server

from . import paths as folders
from . import runner, system
from .log import Log
from .station import Station, saved_mode

EDITIONS = {"deb": "linux", "appimage": "linux", "mac": "mac"}
LOCAL = ("localhost", "127.0.0.1")
THREADS = 4                     # as the card's link705-web.service has it
BACKLOG = 128

# Seconds.
STOP_LIMIT = 41.8               # the whole station ends within 42
CONNECT_LIMIT = 2               # for another program on the port to answer


class Taken(Exception):
    """Another program has the port."""


class Stop(threading.Event):
    """Set by SIGTERM, SIGINT, SIGHUP (the terminal closed) or the end of the
    lifeline, or by set(); `at` is when that was. Later signals change
    nothing. Made in the main thread."""

    def __init__(self, lifeline=None):
        super().__init__()
        self.at = None
        self._lifeline = lifeline
        # Python writes a signal's number there whatever the main thread does.
        self._wake, wake_in = os.pipe()
        os.set_blocking(wake_in, False)
        signal.set_wakeup_fd(wake_in, warn_on_full_buffer=False)
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(number, lambda number, frame: None)
        threading.Thread(target=self._watch, name="stop", daemon=True).start()

    def set(self):
        if self.at is None:
            self.at = time.monotonic()
        super().set()

    def _watch(self):
        files = [f for f in (self._wake, self._lifeline) if f is not None]
        while True:
            ready = select.select(files, [], [])[0]
            if self._wake in ready:
                os.read(self._wake, 4096)
                self.set()
            if self._lifeline in ready and not os.read(self._lifeline, 4096):
                files.remove(self._lifeline)
                self.set()


class Desk(Station):
    """The Station, under no name that these pages do not answer to:
    station.conf may say network since they were started without it."""

    def __init__(self, paths, service, network):
        super().__init__(paths, service)
        self._network = network

    def state(self, clear_failed=False):
        state = super().state(clear_failed)
        if not self._network:
            state["hosts"] = [host for host in state["hosts"] if host in LOCAL]
        return state


# --- the port ---------------------------------------------------------------

def on_the_network(paths, log):
    """Whether the pages listen on all addresses, by station.conf."""
    value = folders.in_effect(paths, "station.conf")["PAGES_LISTEN"]
    if value not in ("local", "network"):
        log.line(f"serve: PAGES_LISTEN={value} in station.conf is neither local nor network: "
                 "it counts as local")
    return value == "network"


def _answered(address, port):
    try:
        with socket.create_connection((address, port), CONNECT_LIMIT):
            return True
    except TimeoutError:
        return True             # somebody has it and does not get to it
    except OSError:
        return False


def _listen(family, address, port):
    listener = socket.socket(family, socket.SOCK_STREAM)
    try:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if family == socket.AF_INET6:
            listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
        listener.bind((address, port))
        listener.listen(BACKLOG)
    except OSError as e:
        listener.close()
        if e.errno == errno.EADDRINUSE:
            raise Taken from None
        raise
    return listener


def listeners(port, network):
    """The sockets of the pages. Taken when another program has the port,
    also when only a connection shows it: beside one on all addresses macOS
    still gives 127.0.0.1 away. "localhost" may be ::1 for a browser."""
    if any(_answered(address, port) for address in ("127.0.0.1", "::1")):
        raise Taken
    if not network:
        return [_listen(socket.AF_INET, "127.0.0.1", port)]
    found = [_listen(socket.AF_INET, "0.0.0.0", port)]
    try:
        found.append(_listen(socket.AF_INET6, "::", port))
    except Taken:
        found[0].close()
        raise
    except OSError:
        pass                    # a computer without IPv6
    return found


# --- the pages --------------------------------------------------------------

def pages(station):
    """The app, with the address that tells Link705 from another program."""
    paths = station.paths
    version = str(paths.home / "share" / "version")
    app = create_app(card=station, edition=EDITIONS[paths.kind], version_file=version,
                     models_file=str(paths.home / "share" / "hamlib-models.txt"))

    @app.get("/station")
    def who():
        return jsonify(name="link705", kind=paths.kind, version=read_card_version(version))

    return app


def _run(server, stop, log):
    """Waitress. Without it the station has no use: its end is a stop."""
    try:
        server.run()
    except Exception:
        log.line(traceback.format_exc())
    stop.failed = True
    stop.set()


# --- the start and the stop -------------------------------------------------

def _refresh(paths, log):
    # What the Mac's tools said before is said again after a restart.
    with contextlib.suppress(OSError):
        (paths.run / "inputs.status").unlink()
    try:
        system.refresh_inputs(paths)
    except OSError as e:
        log.line(f"the inputs could not be refreshed: {e}")


def _tidy(paths, stop, log):
    """What a station before left behind ended, and its radio returned to
    receive. Its runner may still be at that; it is waited for."""
    with runner.lock(paths, pause=stop.wait) as mine:
        if mine and not stop.is_set():
            runner.return_to_receive(paths)
        elif not mine and not stop.is_set():
            log.line(f"serve: the runner before has not ended within {runner.LOCK_WAIT} s")


def stopped(paths, station, began):
    """The service stopped and the radio returned to receive, for at most
    STOP_LIMIT seconds from `began`. True when both are done, or no radio was
    on record. False when anything failed, may still run or took too long:
    then the radio may not be in receive."""
    until = began + STOP_LIMIT
    result = []

    def close():
        good = True
        try:
            station.close(until)
        except Exception:
            Log(paths).line(traceback.format_exc())
            good = False
        # For what the runner could not return, also when the close failed.
        try:
            good = runner.return_to_receive(paths, until) and good
        except Exception:
            Log(paths).line(traceback.format_exc())
            good = False
        result.append(good)
    closing = threading.Thread(target=close, name="closing", daemon=True)
    closing.start()
    closing.join(max(0, until - time.monotonic()))
    if closing.is_alive():
        Log(paths).line("serve: the stop took too long and is not finished")
        return False
    return result == [True]


def serve(paths, port, lifeline=None):
    """The station until its end; the exit code."""
    log = Log(paths)
    stop = Stop(lifeline)
    stop.failed = False
    network = on_the_network(paths, log)
    try:
        sockets = listeners(port, network)
    except Taken:
        log.line(f"serve: port {port} is taken by another program")
        return 3
    service = runner.Runner(paths)
    station = Desk(paths, service, network)
    try:
        server = create_server(pages(station), sockets=sockets, threads=THREADS)
        _refresh(paths, log)
        _tidy(paths, stop, log)
        mode = saved_mode(paths)
        if mode != "standby" and not stop.is_set():
            service.start(mode)
        threading.Thread(target=_run, args=(server, stop, log), name="pages",
                         daemon=True).start()
        stop.wait()
    except Exception:
        log.line(traceback.format_exc())
        stop.failed = True
        stop.set()
    clean = stopped(paths, station, stop.at)
    return 0 if clean and not stop.failed else 1
