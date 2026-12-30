"""The station's folders, its settings files and a launcher's environment.

The settings files hold what an owner types. They are read as text, never run,
and written whole with mode 0600: they may hold a password.
"""
import os
import re
import sys
import tempfile
from pathlib import Path
from typing import NamedTuple

KINDS = ("deb", "appimage", "mac")

# What a key is when a file, perhaps of an older version, does not have it.
# The files of HOME/share/defaults say the same.
DEFAULTS = {
    "tci.env": {
        "TCI_PORT": "40001",
        "TCI_MAX_TX_SECONDS": "180",
        "TCI_TX_BUFFER_MS": "300",
        "RIGCTLD_PORT": "4532",
    },
    "varanny.env": {
        "VARANNY_CALL": "",
        "VARANNY_PORT": "8273",
        "VARA_PORT": "8300",
        "VARANNY_RIG_PORT": "4532",
        "XARA_UI_PORT": "8085",
        "XARA_HF_BANDWIDTH": "2300",
        "XARA_DRIVE_DB": "",
        "XARA_REGISTERED": "yes",
    },
    "station.conf": {"PAGES_LISTEN": "local"},
}

# All a launcher gets of the environment the station was started in.
KEPT = ("PATH", "HOME", "USER", "LANG", "TMPDIR", "XDG_RUNTIME_DIR")


class Paths(NamedTuple):
    home: Path
    settings: Path
    run: Path
    kind: str       # "deb" | "appimage" | "mac"


def open_paths(home, settings, run):
    """The three folders without any link in their names, ready for use.

    radio-config reads no file behind a linked folder, so a linked ~/.config
    must not be in a path the station gives it.
    """
    home, settings, run = (Path(os.path.realpath(p)) for p in (home, settings, run))
    kind = (home / "share" / "kind").read_text().strip()
    if kind not in KINDS:
        raise ValueError(f"{home}/share/kind names no kind of package: {kind!r}")
    for folder in (settings, run):
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        if folder.stat().st_mode & 0o777 != 0o700:
            folder.chmod(0o700)
    for name in DEFAULTS:
        shipped = home / "share" / "defaults" / name
        if not os.path.lexists(settings / name) and shipped.is_file():
            write_whole(settings / name, _read(shipped))
    if not os.path.lexists(settings / "mode"):
        write_whole(settings / "mode", "standby\n")
    return Paths(home, settings, run, kind)


def _read(path):
    """The file's text, its line ends and any odd bytes kept."""
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()


def write_whole(path, text, mode=0o600):
    """text as the whole file: a reader sees the old one or the new one."""
    path = Path(path)
    fd, new = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with open(fd, "w", encoding="utf-8", errors="surrogateescape", newline="") as f:
            os.fchmod(f.fileno(), mode)
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.replace(new, path)
    except BaseException:
        os.unlink(new)
        raise


# Each settings file is read by the rules of what reads it in a package.
# varanny-run and varanny-precheck read varanny.env themselves, its lines as
# they stand. The keys of tci.env reach a launcher only as the station exports
# them: that file and station.conf are read as systemd reads the card's.
def _raw(path):
    return Path(path).name == "varanny.env"


def _entry(line, raw):
    """(key, value) of a line of a settings file, or None."""
    if raw:
        # As tci_export_lines: nothing is trimmed, and bash's read drops NULs.
        key, sep, value = line.replace("\0", "").partition("=")
        good = sep and re.fullmatch(r"[A-Z][A-Z0-9_]*", key)
        return (key, value) if good else None
    key, sep, value = line.lstrip().partition("=")
    if not sep or "\0" in value or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
        return None
    value = value.strip()
    if len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    return key, value


def read_settings(path):
    """The keys of a settings file and their values, the last line of a key
    counting. {} when there is no file.

    In varanny.env a value is all that follows the = of a line that starts
    with its key. Elsewhere the spaces around a line and a value and one pair
    of quotes are dropped.
    """
    try:
        text = _read(path)
    except FileNotFoundError:
        return {}
    raw = _raw(path)
    return dict(filter(None, (_entry(line, raw) for line in text.split("\n"))))


def _overlay(values, paths, name):
    """The file's values over values. An empty one does not displace a default,
    as the launchers take an empty value for none."""
    for key, value in read_settings(paths.settings / name).items():
        if value or not DEFAULTS[name].get(key):
            values[key] = value


def in_effect(paths, name):
    """The settings of the file as a launcher uses them, the defaults for what
    is missing or empty."""
    values = dict(DEFAULTS[name])
    _overlay(values, paths, name)
    return values


def merge_settings(path, changes):
    """The file with each KEY of changes set, as tci_env_merge does it: a line
    of the key is changed in its place and a second one dropped, a new key is
    added at the end, everything else stays. read_settings gives back each
    value as it was given here."""
    raw = _raw(path)
    lines_of = {}
    for key, value in changes.items():
        written = value
        if not raw and (value != value.strip() or value[:1] == value[-1:] in ('"', "'")):
            written = f'"{value}"'
        lines_of[key] = f"{key}={written}"
        if any(c in value for c in "\r\n\0") or _entry(lines_of[key], raw) != (key, value):
            raise ValueError(f"not a setting of one line: {key!r}")
    try:
        lines = _read(path).split("\n")
    except FileNotFoundError:
        lines = []
    if lines and lines[-1] == "":
        lines.pop()
    out, done = [], set()
    for line in lines:
        key = (_entry(line, raw) or (None,))[0]
        if key in changes:
            if key in done:
                continue
            line = lines_of[key]
            done.add(key)
        out.append(line)
    out += [line for key, line in lines_of.items() if key not in done]
    write_whole(path, "\n".join(out) + "\n")


def launcher_env(paths, service):
    """The whole environment of a launcher of the service "tci" or "varanny"."""
    from . import system        # system writes its files with this module

    env = {name: os.environ[name] for name in KEPT if name in os.environ}
    files = ("tci.env", "varanny.env") if service == "varanny" else ("tci.env",)
    for name in files:
        env.update(DEFAULTS[name])
    for name in files:
        _overlay(env, paths, name)

    home, settings, run = paths.home, paths.settings, paths.run
    lib = home / "lib"
    ours = {
        "LINK705_LIB": lib,
        "LINK705_SHARE": home / "share",
        "LINK705_RADIO_FILE": settings / "radio.json",
        "TCI_RADIOS": home / "share" / "radios",
        "TCI_ENV_FILE": settings / "tci.env",
        "VARANNY_ENV_FILE": settings / "varanny.env",
        "TCI_SERVING": run / "tci" / "serving",
        "VARANNY_RUN_DIR": run / "varanny",
        "TCI_PYTHON": sys.executable,
        "TCI_PYDIR": lib / "tci",
        "TCI_RIGCTLD": lib / "hamlib" / "rigctld",
        "TCI_RIGCTL": lib / "hamlib" / "rigctl",
        "TCI_BENCHPROBE": home / "bin" / "benchprobe",
        "VARANNY_BIN": home / "bin" / "varanny",
        "XARA_BIN": home / "bin" / "xara",
        "VARANNY_KEYING_DIR": settings / "xara" / "keying-hf",
        "LINK705_NAME": system.host_name(),
    }
    if paths.kind == "mac":
        ours.update(XARA_AUDIO="coreaudio", LINK705_SOUNDS=run / "sounds",
                    LINK705_NETWORKS=run / "networks")
    env.update((name, str(value)) for name, value in ours.items())
    first = [str(p) for p in (home / "tools", home / "python" / "bin") if p.is_dir()]
    env["PATH"] = os.pathsep.join(first + [os.environ.get("PATH", os.defpath)])
    return env
