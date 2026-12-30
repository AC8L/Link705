"""The station's command, as the packages start it, with HOME/lib/station on
PYTHONPATH:

  python3 -m link705station serve --home DIR --settings DIR --run DIR [--lifeline FD]
  python3 -m link705station rx    --home DIR --settings DIR --run DIR

serve: the pages and the remembered service, until SIGTERM, SIGINT, SIGHUP or
the end of the lifeline (the read end of a pipe; what comes through it is
ignored).
Exits 0 after a clean stop: the service has ended, and the radio was returned
to receive or none was on record. Exits 1 on failure, also when the stop went
wrong: the radio may not be in receive, or something may still run, and `rx`
is worth another try. Exits 2 when used wrongly, 3 when its port is taken.

rx: the radio last served returned to receive, once. Exits 0 when that is
done or none is on record, 1 when it failed, a service still runs, or
something may still run, 2 when used wrongly.
"""
import argparse
import os
import sys

from . import paths as folders
from . import runner
from .log import Log

PORT = 8705


def _port():
    """The pages' port. LINK705_STATION_PORT is for the tests."""
    port = os.environ.get("LINK705_STATION_PORT") or str(PORT)
    if not (port.isascii() and port.isdigit() and 1 <= int(port) <= 65535):
        raise ValueError(f"LINK705_STATION_PORT is no port: {port!r}")
    return int(port)


def rx(paths):
    with runner.lock(paths) as mine:
        if not mine:
            Log(paths).line("rx: not done, a service is still running")
            return 1
        return 0 if runner.return_to_receive(paths) else 1


def serve(paths, port, lifeline):
    # Flask and Waitress are the system's (deb) or HOME's own.
    for part in ("pylib", "web"):
        folder = paths.home / "lib" / part
        if folder.is_dir():
            sys.path.insert(0, str(folder))
    from . import serve as pages
    return pages.serve(paths, port, lifeline)


def main(argv=None):
    parser = argparse.ArgumentParser(prog="link705station")
    verbs = parser.add_subparsers(dest="verb", required=True)
    for name in ("serve", "rx"):
        verb = verbs.add_parser(name)
        for folder in ("--home", "--settings", "--run"):
            verb.add_argument(folder, required=True, metavar="DIR")
        if name == "serve":
            verb.add_argument("--lifeline", type=int, metavar="FD")
    args = parser.parse_args(argv)
    lifeline = getattr(args, "lifeline", None)
    if lifeline is not None:
        try:
            os.set_inheritable(lifeline, False)
            os.read(lifeline, 0)
        except (OSError, OverflowError, ValueError):
            parser.error(f"--lifeline {lifeline} is not an open file to read")
    try:
        port = _port()
    except ValueError as e:
        parser.error(str(e))
    try:
        paths = folders.open_paths(args.home, args.settings, args.run)
        return rx(paths) if args.verb == "rx" else serve(paths, port, lifeline)
    except (OSError, ValueError, ImportError) as e:
        print(f"{args.verb}: not started: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    code = main()
    sys.stdout.flush()
    # At once: requests that are still being answered are not waited for.
    os._exit(code)
