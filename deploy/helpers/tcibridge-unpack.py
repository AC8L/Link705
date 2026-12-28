#!/usr/bin/python3 -I
"""tcibridge-unpack ARCHIVE SHA256 TOP DEST: check a TCIBridge release file
and unpack it (TCIBridge beta; run by "tcibridge run-install" as root).

ARCHIVE is link705-tcibridge-<version>-arm64.tar.gz as downloaded. Nothing
in it is trusted before its SHA-256 equals SHA256 (the checksum shipped with
the card's software), and nothing is written before every member has been
looked at:
  - every member is the folder TOP or under it, by a plain relative name (no
    "..", no empty part, not absolute);
  - every member is a plain file or a folder: no link of either kind, no
    device, no FIFO;
  - at most 200 members and 150 MB in all.
Then the members are written under DEST (which must not exist) without the
folder TOP: folders 755, files 755 when the archive marks them executable,
else 644; owner and times are not taken from the archive.

Exit 0 unpacked; 1 refused, with one line on standard error that says why
(DEST is then not there); 2 wrong use.
"""
import hashlib
import os
import shutil
import sys
import tarfile

MAX_MEMBERS = 200
MAX_BYTES = 150 * 1024 * 1024


class Refused(Exception):
    pass


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def inner(name, top):
    """The member's path below TOP as a list of parts ([] for TOP itself)."""
    parts = name.split("/")
    if parts and parts[-1] == "":       # a folder written with a trailing slash
        parts = parts[:-1]
    if not parts or parts[0] != top or any(p in ("", ".", "..") for p in parts) or "\\" in name or "\0" in name:
        raise Refused("a member is not in its folder %s: %.80r" % (top, name))
    return parts[1:]


def unpack(archive, want, top, dest):
    try:
        got = digest(archive)
    except OSError as e:
        raise Refused("it cannot be read (%s)" % e.strerror)
    if got != want:
        raise Refused("its checksum is not the one this card's software names")
    try:
        tar = tarfile.open(archive, "r:gz")
        members = tar.getmembers()
    except (tarfile.TarError, OSError, EOFError):
        raise Refused("it is not a tar file")
    with tar:
        if len(members) > MAX_MEMBERS:
            raise Refused("it has more than %d members" % MAX_MEMBERS)
        plan, total = [], 0
        for m in members:
            parts = inner(m.name, top)
            if not (m.isreg() or m.isdir()):
                raise Refused("a member is neither a plain file nor a folder: %.80r" % m.name)
            total += m.size if m.isreg() else 0
            if total > MAX_BYTES:
                raise Refused("it unpacks to more than %d MB" % (MAX_BYTES >> 20))
            plan.append((m, parts))
        try:
            os.mkdir(dest, 0o755)
        except OSError as e:
            raise Refused("it could not be unpacked (%s)" % e)
        try:
            for m, parts in plan:
                if not parts:
                    continue
                path = os.path.join(dest, *parts)
                os.makedirs(os.path.dirname(path), 0o755, exist_ok=True)
                if m.isdir():
                    os.makedirs(path, 0o755, exist_ok=True)
                    continue
                src = tar.extractfile(m)
                fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
                with os.fdopen(fd, "wb") as out:
                    shutil.copyfileobj(src, out)
                    os.fchmod(out.fileno(), 0o755 if m.mode & 0o111 else 0o644)
        except (OSError, tarfile.TarError, EOFError) as e:
            shutil.rmtree(dest, ignore_errors=True)
            raise Refused("it could not be unpacked (%s)" % e)


def main(argv):
    if len(argv) != 4:
        sys.stderr.write("usage: tcibridge-unpack ARCHIVE SHA256 TOP DEST\n")
        return 2
    archive, want, top, dest = argv
    if os.path.lexists(dest):
        sys.stderr.write("tcibridge-unpack: %s is there already\n" % dest)
        return 2
    try:
        unpack(archive, want, top, dest)
    except Refused as e:
        sys.stderr.write("%s\n" % e)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
